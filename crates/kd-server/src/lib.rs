//! A single-process discovery, rendezvous, and mixed-transport relay server.
#![forbid(unsafe_code)]

extern crate sqlx_storage as sqlx;

use std::{
    collections::HashMap,
    future::Future,
    net::{IpAddr, SocketAddr},
    path::Path,
    pin::Pin,
    sync::{Arc, atomic::AtomicU64},
    time::Duration,
};

use anyhow::{Context, Result};
use base64::{Engine, prelude::BASE64_STANDARD};
use kd_crypto::{DeviceIdentity, PublicIdentity};
use kd_proto::v1::{AddressCandidate, RendezvousMessage};
use kd_transport::{
    Link,
    quic::{QuicEndpoint, QuicOptions},
};
use serde::Serialize;
use tokio::{
    sync::{Mutex, RwLock, mpsc, watch},
    task::{JoinHandle, JoinSet},
};

mod api;
mod client_address;
pub mod config;
mod control;
mod db;
mod events;
mod platform;
mod relay;
mod retention;
mod routes;
mod tls;
mod wire;

pub use api::auth::{allow_two_step_setup, create_admin, create_admin_login_link};
pub use config::Config;

struct SessionLinks {
    a: Arc<dyn Link>,
    b: Arc<dyn Link>,
    bytes: Arc<AtomicU64>,
    ended: watch::Sender<bool>,
    tenant_termination: bool,
}

#[derive(Clone)]
struct OnlineDevice {
    connection: u64,
    key: PublicIdentity,
    id: String,
    name: String,
    candidates: Vec<AddressCandidate>,
    observed: Option<AddressCandidate>,
    outgoing: mpsc::Sender<RendezvousMessage>,
    link: Arc<dyn Link>,
    controller_only: bool,
    address: client_address::ControlAddress,
    kick: watch::Sender<bool>,
}

impl OnlineDevice {
    fn ip(&self) -> Option<IpAddr> {
        self.address.ip(&*self.link)
    }
}

struct State {
    config: Config,
    identity: DeviceIdentity,
    store: db::Store,
    online: Mutex<HashMap<String, OnlineDevice>>,
    relays: Mutex<relay::Relays>,
    discovery: Discovery,
    self_signed_tls: Option<Arc<tls::self_signed::SelfSigned>>,
    http_addr: SocketAddr,
    quic_addr: SocketAddr,
    shutdown: watch::Sender<bool>,
    next_connection: AtomicU64,
    auth: api::auth::Runtime,
    server_settings: RwLock<api::integrations::ServerSettings>,
    sessions: Mutex<api::activity::LiveSessions>,
    relay_rate: AtomicU64,
    platform: Option<platform::Runtime>,
}

impl State {
    async fn public_origin(&self) -> Result<String> {
        let url = self.server_settings.read().await.public_url.clone();
        let uri: axum::http::Uri = url.parse()?;
        let scheme = uri.scheme_str().context("public URL scheme")?;
        let authority = public_authority(&uri, self.http_addr)?;
        Ok(format!("{scheme}://{authority}"))
    }

    async fn device_online(&self, id: &str, key: &[u8]) -> bool {
        self.online.lock().await.get(id).is_some_and(|device| {
            !device.controller_only && device.key.as_bytes().as_slice() == key
        })
    }
}

#[derive(Clone, Serialize)]
struct Discovery {
    version: u32,
    server_key: String,
    quic: String,
    ws: String,
    api: String,
    relay: RelayAddresses,
    controller_only: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    tls_binding: Option<tls::TlsBinding>,
}

#[derive(Clone, Serialize)]
struct RelayAddresses {
    quic: String,
    ws: String,
}

/// A running server with bound addresses and deterministic local shutdown.
pub struct RunningServer {
    pub http_addr: SocketAddr,
    pub quic_addr: SocketAddr,
    state: Arc<State>,
    tasks: Vec<JoinHandle<Result<()>>>,
}

impl RunningServer {
    /// Returns the same HTTP router used by the listener, for in-process requests.
    pub fn router(&self) -> axum::Router {
        routes::router(self.state.clone())
    }
    /// Returns the persistent server identity.
    pub fn public_key(&self) -> PublicIdentity {
        self.state.identity.public_identity()
    }

    /// Returns the discovery document with startup addresses and the current TLS binding.
    pub fn discovery_document(&self) -> serde_json::Value {
        let mut document = self.state.discovery.clone();
        document.tls_binding = self.state.tls_binding();
        serde_json::to_value(document).expect("serializable discovery fields")
    }

    /// Closes accepted links, stops listeners, and closes SQLite.
    pub async fn shutdown(mut self) -> Result<()> {
        self.state.shutdown.send_replace(true);
        self.state.relays.lock().await.close();
        for task in self.tasks.drain(..) {
            task.await??;
        }
        self.state.store.close().await;
        Ok(())
    }
}

impl Drop for RunningServer {
    fn drop(&mut self) {
        self.state.shutdown.send_replace(true);
    }
}

/// Loads or creates the identity with exclusive file creation and private mode.
pub fn load_identity(data_dir: &Path) -> Result<(DeviceIdentity, bool)> {
    create_data_dir(data_dir)?;
    let path = data_dir.join("identity.key");
    if path.exists() {
        return Ok((DeviceIdentity::read_file(path)?, false));
    }
    let identity = DeviceIdentity::generate()?;
    match identity.write_file(&path) {
        Ok(()) => Ok((identity, true)),
        Err(kd_crypto::Error::Io(error)) if error.kind() == std::io::ErrorKind::AlreadyExists => {
            Ok((DeviceIdentity::read_file(path)?, false))
        }
        Err(error) => Err(error.into()),
    }
}

pub(crate) fn create_data_dir(data_dir: &Path) -> Result<()> {
    let mut builder = std::fs::DirBuilder::new();
    builder.recursive(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::DirBuilderExt;
        builder.mode(0o700);
    }
    builder
        .create(data_dir)
        .context("create private data directory")?;
    Ok(())
}

impl State {
    fn tls_binding(&self) -> Option<tls::TlsBinding> {
        self.self_signed_tls.as_ref().map(|tls| tls.binding())
    }

    async fn current_discovery(&self) -> Result<Discovery> {
        let url = self.server_settings.read().await.public_url.clone();
        let mut document = discovery(
            &url,
            self.http_addr,
            self.quic_addr,
            self.identity.public_identity(),
        )?;
        document.tls_binding = self.tls_binding();
        if let Some(address) = &self.config.public_quic_address {
            document.quic.clone_from(address);
            document.relay.quic.clone_from(address);
        }
        Ok(document)
    }
}

/// Starts HTTP(S), QUIC, and persistent registration on the local machine.
pub async fn start(config: Config) -> Result<RunningServer> {
    let started = tokio::time::Instant::now();
    config.validate()?;
    let (identity, created) = load_identity(&config.data_dir)?;
    if created {
        tracing::info!(fingerprint = %identity.public_identity().fingerprint(), "created server identity");
    }
    let (http_tls, self_signed_tls) = tls::prepare(&config, &identity)?;
    // QUIC defaults to the HTTP port number. With an ephemeral HTTP port the UDP
    // port of the same number can already be taken, so pick another pair.
    let ephemeral = config.http_listen.port() == 0 && config.quic_listen.is_none();
    let mut attempt = 0;
    let (listener, http_addr, endpoint) = loop {
        let listener =
            std::net::TcpListener::bind(config.http_listen).context("bind HTTP listener")?;
        let http_addr = listener.local_addr()?;
        let quic_listen = config
            .quic_listen
            .unwrap_or(SocketAddr::new(http_addr.ip(), http_addr.port()));
        match QuicEndpoint::bind(quic_listen, *identity.to_seed(), QuicOptions::default()) {
            Ok(endpoint) => break (listener, http_addr, endpoint),
            Err(error) if ephemeral && attempt < 16 => {
                attempt += 1;
                tracing::debug!(%error, port = http_addr.port(), "UDP port taken; retrying");
            }
            Err(error) => return Err(error.into()),
        }
    };
    listener.set_nonblocking(true)?;
    let quic_addr = endpoint.local_addr()?;
    let mut discovery = discovery(
        &config.public_url,
        http_addr,
        quic_addr,
        identity.public_identity(),
    )?;
    if let Some(address) = &config.public_quic_address {
        discovery.quic.clone_from(address);
        discovery.relay.quic.clone_from(address);
    }
    let store = db::Store::open(&config.data_dir).await?;
    api::auth::bootstrap(&store).await?;
    let (server_settings, relay_rate) =
        api::integrations::ServerSettings::load(&store, &config).await?;
    let platform = match &config.platform_token_file {
        Some(path) => Some(platform::Runtime::load(path, &store.pool, relay_rate).await?),
        None => None,
    };
    let auth = api::auth::Runtime::new().await?;
    let (sessions, next_connection) =
        api::activity::LiveSessions::restore(&store.pool, started).await?;
    let (shutdown, _) = watch::channel(false);
    let state = Arc::new(State {
        config,
        identity,
        store,
        online: Mutex::new(HashMap::new()),
        relays: Mutex::new(relay::Relays::default()),
        discovery,
        self_signed_tls,
        http_addr,
        quic_addr,
        shutdown,
        next_connection: AtomicU64::new(next_connection),
        auth,
        server_settings: RwLock::new(server_settings),
        sessions: Mutex::new(sessions),
        relay_rate: AtomicU64::new(relay_rate),
        platform,
    });
    let router = routes::router(state.clone()).into_make_service_with_connect_info::<SocketAddr>();
    let http_handle = axum_server::Handle::new();
    let mut tasks = Vec::new();
    let server: Pin<Box<dyn Future<Output = std::io::Result<()>> + Send>> = match http_tls {
        tls::HttpTls::Plain => Box::pin(
            axum_server::from_tcp(listener)?
                .handle(http_handle.clone())
                .serve(router),
        ),
        tls::HttpTls::Rustls(config) => {
            let tls = axum_server::tls_rustls::RustlsConfig::from_config(config);
            let server = axum_server::from_tcp_rustls(listener, tls)?;
            if let Some(certificate) = &state.self_signed_tls {
                tasks.push(tokio::spawn(certificate.clone().renew(state.clone())));
            }
            Box::pin(server.handle(http_handle.clone()).serve(router))
        }
        tls::HttpTls::Acme(acme) => {
            let acceptor = tls::acme::AcmeAcceptor::new(&acme);
            let server = axum_server::from_tcp(listener)?.acceptor(acceptor);
            tasks.push(tokio::spawn(tls::acme::renew(
                *acme,
                state.shutdown.subscribe(),
            )));
            Box::pin(server.handle(http_handle.clone()).serve(router))
        }
    };
    let mut stopped = state.shutdown.subscribe();
    let http_task = tokio::spawn(async move {
        tokio::pin!(server);
        tokio::select! {
            result = &mut server => result?,
            _ = stopped.changed() => { http_handle.shutdown(); server.await?; }
        }
        Ok(())
    });
    tasks.extend([
        http_task,
        tokio::spawn(accept_quic(state.clone(), endpoint)),
        tokio::spawn(maintain(state.clone())),
        tokio::spawn(events::deliver(state.clone())),
    ]);
    tracing::info!(
        http = %http_addr,
        quic = %quic_addr,
        admin_allowlist = ?state.config.admin_allowlist,
        trusted_proxies = ?state.config.trusted_proxies,
        "server listening"
    );
    Ok(RunningServer {
        http_addr,
        quic_addr,
        state,
        tasks,
    })
}

fn discovery(
    public_url: &str,
    http: SocketAddr,
    quic: SocketAddr,
    key: PublicIdentity,
) -> Result<Discovery> {
    let uri: axum::http::Uri = public_url.parse()?;
    let host = uri.host().context("public URL host")?;
    let scheme = uri.scheme_str().context("public URL scheme")?;
    let public_authority = public_authority(&uri, http)?;
    let quic_address = format!("{host}:{}", quic.port());
    let ws_scheme = if scheme == "https" { "wss" } else { "ws" };
    let ws = format!("{ws_scheme}://{public_authority}/kd/ws");
    Ok(Discovery {
        controller_only: true,
        version: kd_proto::PROTOCOL_VERSION,
        server_key: BASE64_STANDARD.encode(key.as_bytes()),
        quic: quic_address.clone(),
        ws: ws.clone(),
        api: format!("{scheme}://{public_authority}/api"),
        relay: RelayAddresses {
            quic: quic_address,
            ws,
        },
        tls_binding: None,
    })
}

fn public_authority(uri: &axum::http::Uri, http: SocketAddr) -> Result<String> {
    let authority = uri.authority().context("public URL authority")?;
    if authority.port_u16() == Some(0) {
        Ok(format!("{}:{}", authority.host(), http.port()))
    } else {
        Ok(authority.to_string())
    }
}

async fn accept_quic(state: Arc<State>, endpoint: QuicEndpoint) -> Result<()> {
    let mut shutdown = state.shutdown.subscribe();
    if *shutdown.borrow() {
        return Ok(());
    }
    let mut connections = JoinSet::new();
    loop {
        tokio::select! {
            _ = shutdown.changed() => break,
            accepted = endpoint.accept() => match accepted {
                Ok(link) => {
                    match PublicIdentity::from_bytes(link.peer_public_key()) {
                        Ok(peer) => { connections.spawn(control::serve(state.clone(), Arc::new(link), Some(peer), client_address::ControlAddress::Quic)); }
                        Err(_) => link.close("invalid client identity"),
                    }
                }
                Err(error) => tracing::debug!(%error, "QUIC accept failed"),
            },
            _ = connections.join_next(), if !connections.is_empty() => {},
        }
    }
    while connections.join_next().await.is_some() {}
    Ok(())
}

async fn maintain(state: Arc<State>) -> Result<()> {
    const PRUNE_INTERVAL: Duration = Duration::from_secs(60);

    let mut shutdown = state.shutdown.subscribe();
    if *shutdown.borrow() {
        return Ok(());
    }
    let mut interval = tokio::time::interval(Duration::from_secs(1));
    let mut traffic_prune_at = tokio::time::Instant::now();
    let mut history_prune_at = traffic_prune_at;
    loop {
        tokio::select! {
            _ = shutdown.changed() => return Ok(()),
            _ = interval.tick() => {
                let now = tokio::time::Instant::now();
                state.relays.lock().await.expire(now);
                api::activity::expire_sessions(&state, now).await?;
                sqlx::query("DELETE FROM refresh_tokens WHERE expires_at <= ?").bind(api::now()).execute(&state.store.pool).await?;
                sqlx::query("DELETE FROM connection_codes WHERE expires_at <= ?").bind(api::now()).execute(&state.store.pool).await?;
                sqlx::query("DELETE FROM qr_logins WHERE expires_at <= ?").bind(api::now()).execute(&state.store.pool).await?;
                api::auth::expire_login_state(&state.store.pool).await?;
                if now >= traffic_prune_at {
                    traffic_prune_at = now + PRUNE_INTERVAL;
                    if let Some(runtime) = &state.platform {
                        runtime.traffic().prune();
                    }
                }
                if now >= history_prune_at {
                    let at = api::now();
                    let platform_more = platform::prune(&state.store.pool, at).await.unwrap_or_else(|error| {
                        tracing::error!(%error, "platform event retention cleanup failed");
                        false
                    });
                    let records_more = retention::prune(&state.store.pool, state.config.retention_days, at).await.unwrap_or_else(|error| {
                        tracing::error!(%error, "record retention cleanup failed");
                        false
                    });
                    history_prune_at = if platform_more || records_more { now } else { now + PRUNE_INTERVAL };
                }
            },
        }
    }
}
