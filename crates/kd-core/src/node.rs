use std::{
    collections::HashMap,
    net::SocketAddr,
    sync::{
        Arc, Mutex, Weak,
        atomic::{AtomicBool, Ordering},
    },
    time::{Duration, Instant},
};

use base64::{
    Engine,
    prelude::{BASE64_STANDARD, BASE64_URL_SAFE_NO_PAD},
};
use kd_crypto::{DeviceIdentity, PublicIdentity};
use kd_overlay::InterfaceAddress;
use kd_proto::v1::{AddressCandidate, Platform};
use kd_rendezvous::{
    ConnectionFailures, ControlConnection, ReconnectTrigger, ServerPin, Transports,
    clear_websocket_preferences, discover_for_control, discover_with_proxy,
};
use kd_session::core::{AuthPolicy, SharedAuthPolicy};
use kd_transport::{
    Link, TransportKind,
    quic::{QuicEndpoint, QuicLink},
};
use tokio::{
    io::{AsyncReadExt, AsyncWriteExt},
    sync::{Notify, mpsc, watch},
    task::{JoinHandle, JoinSet},
};
use zeroize::Zeroizing;

use crate::{
    ApprovalMode, BuildConfig, Error, HostServerStatus, NodeConfig, Result, ServerTransport,
    ServerTrust, build_config, default_data_dir,
    paths::ServerSessionId,
    state::{PeerStore, Peers, SharedState, State},
};

pub(crate) const KVM_TOKEN: [u8; 16] = *b"KvmDirectSession";
pub(crate) const OFFLINE_TOKEN: [u8; 16] = [0; 16];
const ROUTE_MAGIC: &[u8; 4] = b"KDN1";

#[cfg(test)]
mod tests;

pub(crate) struct Route {
    pub key: PublicIdentity,
    pub sender: mpsc::Sender<QuicLink>,
}

#[derive(Default)]
pub(crate) struct Routes {
    pub map: Mutex<HashMap<[u8; 16], Route>>,
    pub changed: Notify,
    pub kvm: Mutex<Option<mpsc::Sender<QuicLink>>>,
}

pub(crate) struct RouteGuard {
    pub routes: Arc<Routes>,
    pub token: [u8; 16],
}
impl Drop for RouteGuard {
    fn drop(&mut self) {
        self.routes
            .map
            .lock()
            .expect("routes poisoned")
            .remove(&self.token);
    }
}

/// The first and the current server record of each hosted session.
type HostedSessionIds = Arc<Mutex<Vec<(Option<String>, ServerSessionId)>>>;

pub(crate) struct HostedSession {
    pub(crate) first_id: Option<String>,
    pub(crate) server_id: ServerSessionId,
    ids: HostedSessionIds,
}

impl Drop for HostedSession {
    fn drop(&mut self) {
        self.ids
            .lock()
            .expect("hosted session IDs poisoned")
            .retain(|(_, id)| !Arc::ptr_eq(id, &self.server_id));
    }
}

/// A persistent device identity with a shared UDP endpoint when direct traffic is enabled.
/// Host tasks run on the LocalSet that calls `host`, preserving platform thread affinity.
pub struct Node {
    pub(crate) own: Weak<Self>,
    pub(crate) cast: crate::cast::Receiver,
    pub(crate) second_screen: crate::second_screen::Registry,
    pub(crate) near: crate::near::State,
    pub(crate) cast_policy: watch::Sender<crate::policy::EffectivePolicy>,
    #[cfg(feature = "assist")]
    pub(crate) lan: Mutex<crate::host::LanAdvertisement>,
    #[cfg(feature = "assist")]
    pub(crate) kvm: crate::kvm::Slot,
    update_gate: Mutex<Option<Arc<crate::UpdateGate>>>,
    pub(crate) settings_lock: Mutex<crate::host_security::SettingsLock>,
    pub(crate) identity: Arc<DeviceIdentity>,
    pub(crate) endpoint: Option<QuicEndpoint>,
    pub(crate) state: Arc<SharedState>,
    pub(crate) peers: Arc<PeerStore>,
    pub(crate) policy: SharedAuthPolicy,
    pub(crate) routes: Arc<Routes>,
    pub(crate) recoveries: Arc<Mutex<HashMap<[u8; 32], crate::paths::RecoveryRegistration>>>,
    pub(crate) resumable: Arc<crate::resume::Registry>,
    hosted_session_ids: HostedSessionIds,
    pub(crate) direct: tokio::sync::Mutex<mpsc::Receiver<QuicLink>>,
    pub(crate) hosting: Arc<AtomicBool>,
    pub(crate) control: tokio::sync::Mutex<Option<Arc<ControlConnection>>>,
    pub(crate) reconnect: ReconnectTrigger,
    checks: watch::Sender<()>,
    pub(crate) connection_failures: Arc<ConnectionFailures>,
    registration_retry_reason: Mutex<Option<&'static str>>,
    registration: tokio::sync::Mutex<()>,
    controller_only: AtomicBool,
    config: NodeConfig,
    pub(crate) server: Option<String>,
    endpoint_task: Option<JoinHandle<()>>,
}

pub(crate) struct ClearRetryReason<'a>(pub(crate) &'a Node);

impl Drop for ClearRetryReason<'_> {
    fn drop(&mut self) {
        self.0.set_registration_retry_reason(None);
    }
}

impl Node {
    /// Configured discovery address without performing network I/O.
    pub fn server_address(&self) -> Option<&str> {
        self.server.as_deref()
    }
    /// Proxy used for server connections and HTTP requests.
    pub fn proxy(&self) -> Option<&crate::ProxyConfig> {
        self.config.proxy.as_ref()
    }
    /// Opens local state and, when direct traffic is enabled, binds the reusable endpoint.
    pub fn new(config: NodeConfig) -> Result<Arc<Self>> {
        let started = Instant::now();
        let dir = config
            .data_dir
            .clone()
            .map(Ok)
            .unwrap_or_else(|| default_data_dir(config.service))?;
        let (mut state, identity, peers) = State::open(dir, config.service)?;
        let state_ms = started.elapsed().as_millis() as u64;
        if let Some(name) = &config.device_name {
            state.settings.device_name = crate::device_name::validate(name)?.into();
            state.settings.device_name_custom = Some(true);
            state.save()?;
        } else {
            let custom = state.settings.device_name_custom.unwrap_or_else(|| {
                !state.settings.device_name.is_empty()
                    && state.settings.device_name != build_config().product_name
            });
            let name = if custom {
                state.settings.device_name.clone()
            } else {
                crate::default_device_name()
            };
            if state.settings.device_name != name
                || state.settings.device_name_custom != Some(custom)
            {
                state.settings.device_name = name;
                state.settings.device_name_custom = Some(custom);
                state.save()?;
            }
        }

        let policy = AuthPolicy {
            fixed_password: state
                .settings
                .fixed_password
                .as_ref()
                .map(|record| record.verifier())
                .transpose()?,
            fixed_password_set_at: state
                .settings
                .fixed_password
                .as_ref()
                .and_then(|record| record.set_at),
            ..Default::default()
        };
        let bind_started = Instant::now();
        let endpoint = if config.proxy.is_none() {
            Some(Transports::bind_recovering_endpoint(
                config.listen,
                &identity,
            )?)
        } else {
            None
        };
        let listen_ms = bind_started.elapsed().as_millis() as u64;
        let routes = Arc::new(Routes::default());
        let hosting = Arc::new(AtomicBool::new(false));
        let (direct_tx, direct) = mpsc::channel(8);
        let server = config
            .server
            .as_deref()
            .or(state.settings.last_server.as_deref())
            .or_else(|| {
                (!build_config().default_server.is_empty()).then_some(build_config().default_server)
            })
            .filter(|server| !server.is_empty())
            .map(|server| server.trim_end_matches('/').to_ascii_lowercase());
        tracing::info!(
            stage = "node_local",
            state_ms,
            listen_ms,
            elapsed_ms = started.elapsed().as_millis() as u64,
            "local node initialized"
        );
        Ok(Arc::new_cyclic(|node| {
            let endpoint_task = endpoint.as_ref().map(|endpoint| {
                let accept =
                    accept_loop(endpoint.clone(), routes.clone(), hosting.clone(), direct_tx);
                let refresh = refresh_registration(
                    node.clone(),
                    endpoint.clone(),
                    endpoint.recovery_generation(),
                );
                tokio::spawn(async move {
                    tokio::join!(accept, refresh);
                })
            });
            Self {
                own: node.clone(),
                cast: crate::cast::Receiver::default(),
                second_screen: Default::default(),
                near: Default::default(),
                cast_policy: watch::Sender::new(crate::policy::EffectivePolicy::local(
                    &crate::HostPolicy::default(),
                )),
                #[cfg(feature = "assist")]
                lan: Mutex::new(crate::host::LanAdvertisement::default()),
                #[cfg(feature = "assist")]
                kvm: crate::kvm::Slot::new(node.clone()),
                update_gate: Mutex::new(None),
                settings_lock: Mutex::new(Default::default()),
                identity: Arc::new(identity),
                endpoint,
                state: Arc::new(SharedState::new(state)),
                peers: Arc::new(PeerStore::new(peers)),
                policy: Arc::new(Mutex::new(policy)),
                routes,
                recoveries: Arc::new(Mutex::new(HashMap::new())),
                resumable: Arc::default(),
                hosted_session_ids: HostedSessionIds::default(),
                direct: tokio::sync::Mutex::new(direct),
                hosting,
                control: tokio::sync::Mutex::new(None),
                reconnect: ReconnectTrigger::default(),
                checks: watch::channel(()).0,
                connection_failures: Arc::default(),
                registration_retry_reason: Mutex::new(None),
                registration: tokio::sync::Mutex::new(()),
                controller_only: AtomicBool::new(false),
                config,
                server,
                endpoint_task,
            }
        }))
    }

    /// Installs an application-wide update admission gate before starting hosts.
    pub fn set_update_gate(&self, gate: Arc<crate::UpdateGate>) {
        *self.update_gate.lock().expect("update gate slot poisoned") = Some(gate);
    }

    pub(crate) fn session_lease(&self) -> Result<Option<crate::SessionLease>> {
        self.update_gate
            .lock()
            .expect("update gate slot poisoned")
            .as_ref()
            .map(|gate| gate.enter())
            .transpose()
    }

    /// Device Ed25519 public key.
    pub fn public_key(&self) -> [u8; 32] {
        self.identity.public_identity().to_bytes()
    }
    /// Device fingerprint.
    pub fn fingerprint(&self) -> String {
        self.identity.public_identity().fingerprint()
    }
    /// Whether a persisted fixed-password verifier is configured for this device.
    pub fn has_fixed_password(&self) -> bool {
        self.policy
            .lock()
            .expect("auth policy poisoned")
            .fixed_password
            .is_some()
    }
    /// Connects and registers using this node's identity, state and single endpoint.
    /// An offline node returns its stable local ID without contacting a server.
    pub async fn initialize(&self) -> Result<crate::Registration> {
        if self.server.is_none() {
            return Ok(crate::Registration {
                device_id: self.session_id(),
                server_fingerprint: None,
                server_first_use: false,
            });
        }
        let first_use = self.server_public_key()?.is_none();
        let id = self.register_host(None).await?;
        Ok(crate::Registration {
            device_id: id,
            server_fingerprint: self
                .server_public_key()?
                .map(PublicIdentity::from_bytes)
                .transpose()?
                .map(|key| key.fingerprint()),
            server_first_use: first_use,
        })
    }
    /// Data directory containing the private identity and local trust state.
    pub fn data_dir(&self) -> std::path::PathBuf {
        self.state.lock().expect("state poisoned").dir.clone()
    }
    /// Current UDP address, also used for fixed-port direct hosting.
    pub fn local_addr(&self) -> Result<SocketAddr> {
        Ok(self.direct_endpoint()?.local_addr()?)
    }

    pub(crate) fn direct_endpoint(&self) -> Result<&QuicEndpoint> {
        self.endpoint.as_ref().ok_or_else(|| {
            Error::Configuration(
                "direct connections are disabled when a proxy is configured".into(),
            )
        })
    }

    /// Current local candidates, including read-only mesh provider discovery.
    pub fn local_candidates(&self) -> Result<Vec<AddressCandidate>> {
        self.candidates_from_interfaces(&self.interface_snapshot())
    }

    pub(crate) fn interface_snapshot(&self) -> Vec<InterfaceAddress> {
        if self.endpoint.is_none() {
            return Vec::new();
        }
        read_interfaces()
    }

    pub(crate) async fn read_interface_snapshot(&self) -> Vec<InterfaceAddress> {
        if self.endpoint.is_none() {
            return Vec::new();
        }
        tokio::task::spawn_blocking(read_interfaces)
            .await
            .unwrap_or_default()
    }

    pub(crate) fn candidates_from_interfaces(
        &self,
        interfaces: &[InterfaceAddress],
    ) -> Result<Vec<AddressCandidate>> {
        let Some(endpoint) = &self.endpoint else {
            return Ok(Vec::new());
        };
        Ok(kd_overlay::candidates(
            interfaces,
            endpoint.local_addr()?.port(),
            &[
                &kd_overlay::TailscaleProvider,
                &kd_overlay::ZeroTierProvider,
            ],
        )
        .into_iter()
        .map(|candidate| AddressCandidate {
            address: candidate.address.ip().to_string(),
            port: u32::from(candidate.address.port()),
        })
        .collect())
    }
    /// Last registered ID for the configured server, if present.
    pub fn registered_id(&self) -> Option<String> {
        let state = self.state.lock().expect("state poisoned");
        self.server
            .as_ref()
            .and_then(|server| state.settings.registrations.get(server))
            .cloned()
    }

    /// Attempts to publish a fresh ownership proof for the active host registration.
    /// Submit the returned secret to the same server for the authoritative result.
    pub async fn publish_device_claim_code(&self, device_id: &str) -> Result<Zeroizing<String>> {
        let _registration = self.registration.lock().await;
        if self.controller_only.load(Ordering::Acquire) {
            return Err(Error::Settings {
                code: "unsupported",
                message: "The outgoing controller cannot be claimed".into(),
            });
        }
        let control = self
            .control
            .lock()
            .await
            .clone()
            .filter(|control| control.transport_kind().is_some())
            .ok_or(kd_rendezvous::Error::Disconnected)?;
        let registration = control
            .registration()
            .ok_or(kd_rendezvous::Error::Disconnected)?;
        if registration.controller_only || registration.id != device_id {
            return Err(Error::Settings {
                code: "device_changed",
                message: "The active host registration changed".into(),
            });
        }
        let mut secret = Zeroizing::new([0; 32]);
        getrandom::getrandom(secret.as_mut()).map_err(|_| kd_crypto::Error::RandomUnavailable)?;
        let code = Zeroizing::new(BASE64_URL_SAFE_NO_PAD.encode(secret.as_ref()));
        match control.publish_claim_code(code.to_string()).await {
            // When the acknowledgement is lost, HTTP can still confirm receipt
            // of the proof or return a conflict for an owned device.
            Ok(()) | Err(kd_rendezvous::Error::Disconnected) => Ok(code),
            Err(error) => Err(error.into()),
        }
    }
    /// Public key selected for the current server address, without network access.
    pub fn server_public_key(&self) -> Result<Option<[u8; 32]>> {
        Ok(match self.server_pin(build_config())? {
            ServerPin::BuiltIn(key) | ServerPin::Manual(key) => Some(key.to_bytes()),
            ServerPin::Tofu(key) => key.map(|key| key.to_bytes()),
        })
    }

    fn server_pin(&self, embedded: &BuildConfig) -> Result<ServerPin> {
        let stored_key = self.server.as_ref().and_then(|server| {
            self.state
                .lock()
                .expect("state poisoned")
                .settings
                .server_pins
                .get(server)
                .copied()
        });
        select_server_pin(
            self.server.as_deref(),
            self.config.server_key,
            stored_key,
            embedded,
        )
    }

    /// Persisted device label, initialized from the system computer name.
    pub fn name(&self) -> String {
        self.state
            .lock()
            .expect("state poisoned")
            .settings
            .device_name
            .clone()
    }

    /// Stores an authorized device name and refreshes the authenticated registration.
    pub async fn set_device_name(&self, name: &str) -> Result<String> {
        self.require_settings_unlocked()?;
        let name = crate::device_name::validate(name)?;
        let _registration = self.registration.lock().await;
        self.require_settings_unlocked()?;
        let new_name = name.to_owned();
        let state = self.state.clone();
        tokio::task::spawn_blocking(move || {
            state.update(|settings| {
                settings.device_name = new_name;
                settings.device_name_custom = Some(true);
            })
        })
        .await
        .map_err(std::io::Error::other)??;
        if self.server.is_some() {
            let control = self.server_control().await?;
            self.register_on(&control, None, None).await?;
        }
        Ok(name.into())
    }

    /// Returns the persisted approval mode, using the caller's preference for older state.
    pub fn approval_mode(&self, default: ApprovalMode) -> ApprovalMode {
        self.state
            .lock()
            .expect("state poisoned")
            .settings
            .approval_mode
            .unwrap_or(default)
    }

    /// Saves an authorized incoming connection preference.
    pub fn set_approval_mode(&self, mode: ApprovalMode) -> Result<()> {
        self.require_settings_unlocked()?;
        self.state
            .update(|settings| settings.approval_mode = Some(mode))
    }

    /// Keeps outgoing connections available while another process hosts this device.
    pub async fn set_controller_only(&self, enabled: bool) -> Result<()> {
        let _registration = self.registration.lock().await;
        self.controller_only.store(enabled, Ordering::Release);
        if enabled {
            let control = self.control.lock().await.clone();
            if let Some(control) = control
                && control
                    .registration()
                    .is_some_and(|registration| !registration.controller_only)
                && let Err(error) = self.register_on(&control, None, None).await
            {
                control.disconnect();
                self.control.lock().await.take();
                return Err(error);
            }
        }
        Ok(())
    }

    pub(crate) async fn register_host(&self, id: Option<String>) -> Result<String> {
        let _registration = self.registration.lock().await;
        let control = self.server_control().await?;
        self.register_on(&control, id, None).await
    }

    pub(crate) async fn register_control(
        &self,
        id: Option<String>,
        fresh_discovery: bool,
    ) -> Result<(
        Arc<ControlConnection>,
        tokio::sync::broadcast::Receiver<kd_rendezvous::Event>,
        String,
    )> {
        let _registration = self.registration.lock().await;
        let control = self.connect_server(build_config(), fresh_discovery).await?;
        let invitations = control.events();
        match self.register_on(&control, id, None).await {
            Ok(id) => Ok((control, invitations, id)),
            Err(error) => {
                if control.registration().is_none() {
                    self.disconnect_server().await;
                }
                Err(error)
            }
        }
    }

    /// Starts and maintains a controller-only server registration without accepting sessions.
    /// The caller owns the future and keeps it running while using this node as a controller.
    pub async fn maintain_controller_registration(
        &self,
        status: watch::Sender<HostServerStatus>,
    ) -> Result<()> {
        self.set_controller_only(true).await?;
        let _clear_reason = ClearRetryReason(self);
        if self.server.is_none() {
            self.publish_registration_status(&status, HostServerStatus::Offline, None);
            return Ok(());
        }
        self.publish_registration_status(
            &status,
            HostServerStatus::Connecting { retry_at: None },
            None,
        );
        let (control, _, _) = match self.register_control(None, false).await {
            Ok(registered) => registered,
            Err(error) => {
                crate::host::retry_registration(self, error, &status, async || {
                    self.register_control(None, true).await
                })
                .await
            }
        };
        let mut changes = control.status_with_retry_reason();
        self.connection_failures.clear();
        loop {
            let (update, reason) = changes.borrow_and_update().clone();
            self.publish_registration_status(&status, update.into(), reason);
            if changes.changed().await.is_err() {
                self.publish_registration_status(&status, HostServerStatus::Offline, None);
                return Ok(());
            }
        }
    }

    /// Interrupts outstanding retry waits and has the links in use checked at once: a link that
    /// does not answer within seconds is replaced. An active dial is left alone. Call this when
    /// the user asks for it and when the application returns to the foreground, where links can
    /// have died unnoticed while the process was suspended.
    pub fn reconnect_server(&self) {
        self.checks.send_replace(());
        self.reconnect.reconnect_now();
        if let Ok(control) = self.control.try_lock()
            && let Some(control) = control.as_ref()
        {
            control.reconnect_now();
        }
    }

    /// Observes the calls to `reconnect_server`.
    pub fn connection_checks(&self) -> watch::Receiver<()> {
        self.checks.subscribe()
    }

    /// The last policy refusal during automatic registration, including while redialing.
    pub fn registration_retry_reason(&self) -> Option<&'static str> {
        *self
            .registration_retry_reason
            .lock()
            .expect("registration retry reason poisoned")
    }

    fn set_registration_retry_reason(&self, reason: Option<&'static str>) {
        *self
            .registration_retry_reason
            .lock()
            .expect("registration retry reason poisoned") = reason;
    }

    pub(crate) fn publish_registration_status(
        &self,
        updates: &watch::Sender<HostServerStatus>,
        status: HostServerStatus,
        reason: Option<&'static str>,
    ) {
        updates.send_modify(|current| {
            self.set_registration_retry_reason(reason);
            *current = status;
        });
    }

    /// Wakes the first server retry when local interface addresses change.
    pub fn network_changed(&self) {
        self.reconnect.network_changed();
        if let Ok(control) = self.control.try_lock()
            && let Some(control) = control.as_ref()
        {
            control.network_changed();
        }
    }

    async fn on_quic_recovery(&self) -> Result<()> {
        clear_websocket_preferences();
        let _registration = self.registration.lock().await;
        let control = self.control.lock().await.clone();
        // A lost QUIC control connection restores its own registration. Refresh
        // a surviving WebSocket registration on that same connection.
        if let Some(control) = control
            && control.transport_kind() == Some(TransportKind::WebSocket)
            && control.registration().is_some()
        {
            self.register_on(&control, None, None).await?;
        }
        Ok(())
    }

    pub(crate) async fn register_viewer(
        &self,
        control: &ControlConnection,
        candidates: &[AddressCandidate],
    ) -> Result<()> {
        let _registration = self.registration.lock().await;
        if control.registration().is_none_or(|registration| {
            registration.controller_only != self.controller_only.load(Ordering::Acquire)
        }) {
            self.register_on(control, None, Some(candidates)).await?;
        }
        Ok(())
    }

    async fn register_on(
        &self,
        control: &ControlConnection,
        id: Option<String>,
        candidates: Option<&[AddressCandidate]>,
    ) -> Result<String> {
        let started = Instant::now();
        let previous_id = self.registered_id();
        let id = id.or_else(|| previous_id.clone());
        let name = self.name();
        let candidates = match candidates {
            Some(candidates) => candidates.to_vec(),
            None => self
                .candidates_from_interfaces(&self.read_interface_snapshot().await)
                .inspect_err(|error| {
                    self.connection_failures.report("registration", error);
                })?,
        };
        let candidates_ms = started.elapsed().as_millis() as u64;
        let controller_only = self.controller_only.load(Ordering::Acquire);
        let id = if controller_only {
            control
                .register_controller(id, name, platform(), candidates)
                .await
        } else {
            control.register(id, name, platform(), candidates).await
        }
        .inspect_err(|error| self.connection_failures.report("registration", error))?;
        self.save_registration(id.clone())
            .await
            .inspect_err(|error| self.connection_failures.report("registration", error))?;
        if (self.cast_receiving() || self.near_service())
            && previous_id.as_deref() != Some(id.as_str())
        {
            self.cast.codes.notify();
            #[cfg(feature = "assist")]
            if let Some(node) = self.own.upgrade() {
                tokio::task::spawn_blocking(move || {
                    if let Err(error) = node.refresh_cast_discovery() {
                        tracing::debug!(%error, "cast discovery refresh failed");
                    }
                });
            }
        }
        tracing::info!(
            stage = "server_registered",
            transport = ?control.transport_kind(),
            controller_only,
            candidates_ms,
            elapsed_ms = started.elapsed().as_millis() as u64,
            "server registration completed"
        );
        Ok(id)
    }

    pub(crate) fn session_id(&self) -> String {
        self.registered_id().unwrap_or_else(|| {
            format!(
                "d{}",
                self.fingerprint().replace('-', "").to_ascii_lowercase()
            )
        })
    }
    pub(crate) fn peer_store(&self, scope: &str) -> Peers {
        Peers {
            store: self.peers.clone(),
            scope: scope.into(),
        }
    }

    pub(crate) async fn server_control(&self) -> Result<Arc<ControlConnection>> {
        self.server_control_with_config(build_config()).await
    }

    pub(crate) fn track_hosted_session(&self, id: Option<String>) -> HostedSession {
        let server_id = Arc::new(Mutex::new(id.clone()));
        self.hosted_session_ids
            .lock()
            .expect("hosted session IDs poisoned")
            .push((id.clone(), server_id.clone()));
        HostedSession {
            first_id: id,
            server_id,
            ids: self.hosted_session_ids.clone(),
        }
    }

    /// Closes the current server control connection and drops its registration.
    pub async fn disconnect_server(&self) {
        if let Some(control) = self.control.lock().await.take() {
            control.disconnect();
        }
    }

    async fn server_control_with_config(
        &self,
        embedded: &BuildConfig,
    ) -> Result<Arc<ControlConnection>> {
        self.connect_server(embedded, false).await
    }

    async fn connect_server(
        &self,
        embedded: &BuildConfig,
        mut fresh_discovery: bool,
    ) -> Result<Arc<ControlConnection>> {
        let mut cached = self.control.lock().await;
        if let Some(control) = cached.as_ref() {
            return Ok(control.clone());
        }
        let address = self
            .server
            .as_ref()
            .ok_or_else(|| Error::Configuration("a server address is required".into()))?;
        let (control, pin, status, self_signed_tls) = loop {
            let mut pin = self
                .server_pin(embedded)
                .inspect_err(|error| self.connection_failures.report("discovery", error))?;
            let discovery_started = Instant::now();
            let mut info = if fresh_discovery {
                discover_with_proxy(address, self.proxy())
                    .await
                    .map(|(info, _)| info)
            } else {
                discover_for_control(address, self.proxy()).await
            }
            .inspect_err(|error| self.connection_failures.discovery(error))?;
            let status = match pin.verify(&mut info) {
                Err(kd_rendezvous::Error::ServerKeyMismatch) if !fresh_discovery => {
                    fresh_discovery = true;
                    continue;
                }
                result => result.inspect_err(|error| self.connection_failures.discovery(error))?,
            };
            tracing::debug!(
                stage = "server_discovery",
                elapsed_ms = discovery_started.elapsed().as_millis() as u64,
                "server discovery ready"
            );
            let self_signed_tls = info.self_signed_tls();
            let mut transports = Transports::websocket_only();
            if self.proxy().is_none()
                && matches!(self.config.server_transport, ServerTransport::Auto)
            {
                transports.quic = self.endpoint.clone();
            }
            // Keep control connection setup out of the host and viewer startup futures.
            let connection = Box::pin(ControlConnection::connect_using(
                info,
                self.identity.clone(),
                transports,
                self.proxy().cloned(),
                self.connection_failures.clone(),
            ))
            .await;
            match connection {
                Err(error) if !fresh_discovery && error.can_retry() => fresh_discovery = true,
                result => break (Arc::new(result?), pin, status, self_signed_tls),
            }
        };
        let hosted_session_ids = self.hosted_session_ids.clone();
        control.set_active_session_ids_source(move || {
            hosted_session_ids
                .lock()
                .expect("hosted session IDs poisoned")
                .iter()
                .flat_map(|(first, id)| {
                    let id = id.lock().expect("server session ID poisoned").clone();
                    let first = first.clone().filter(|first| id.as_ref() != Some(first));
                    first.into_iter().chain(id)
                })
                .collect()
        });
        // Report and save trust only after the control connection authenticates the server.
        if status.first_use {
            let notice = ServerTrust {
                address: address.clone(),
                fingerprint: status.fingerprint,
                self_signed_tls,
            };
            if let Some(callback) = &self.config.on_server_trust {
                callback(notice);
            } else {
                tracing::warn!(server = %notice.address, fingerprint = %notice.fingerprint, self_signed_tls = notice.self_signed_tls, "First-use server key: verify this fingerprint through a trusted channel; intercepted discovery can substitute it");
            }
        }
        let key = match pin {
            ServerPin::Manual(key) if self.config.server_key.is_none() => Some(key),
            ServerPin::Tofu(key) if status.first_use => key,
            _ => None,
        };
        if let Some(key) = key {
            let state = self.state.clone();
            let address = address.clone();
            tokio::task::spawn_blocking(move || {
                state.update(|settings| {
                    settings.server_pins.insert(address, key.to_bytes());
                })
            })
            .await
            .map_err(std::io::Error::other)?
            .inspect_err(|error| self.connection_failures.report("discovery", error))?;
        }
        *cached = Some(control.clone());
        Ok(control)
    }

    async fn save_registration(&self, id: String) -> Result<()> {
        let Some(server) = self.server.clone() else {
            return Ok(());
        };
        let state = self.state.clone();
        tokio::task::spawn_blocking(move || {
            state.update(|settings| {
                settings.last_server = Some(server.clone());
                settings.registrations.insert(server, id);
            })
        })
        .await
        .map_err(std::io::Error::other)?
    }

    pub(crate) fn route(
        &self,
        token: [u8; 16],
        key: PublicIdentity,
    ) -> Result<(RouteGuard, mpsc::Receiver<QuicLink>)> {
        let (sender, receiver) = mpsc::channel(16);
        let mut map = self.routes.map.lock().expect("routes poisoned");
        if map.len() >= 32 || map.contains_key(&token) {
            return Err(Error::Connection(
                "duplicate or excessive connection attempts".into(),
            ));
        }
        map.insert(token, Route { key, sender });
        drop(map);
        self.routes.changed.notify_waiters();
        Ok((
            RouteGuard {
                routes: self.routes.clone(),
                token,
            },
            receiver,
        ))
    }
}

impl Drop for Node {
    fn drop(&mut self) {
        if let Some(task) = &self.endpoint_task {
            task.abort();
        }
    }
}

fn read_interfaces() -> Vec<InterfaceAddress> {
    kd_overlay::interfaces().unwrap_or_else(|error| {
        tracing::debug!(%error, "could not read local network interfaces");
        Vec::new()
    })
}

async fn refresh_registration(node: Weak<Node>, endpoint: QuicEndpoint, mut generation: u64) {
    while let Some(recovered) = endpoint.wait_for_recovery(generation).await {
        generation = recovered;
        let Some(node) = node.upgrade() else { return };
        if let Err(error) = node.on_quic_recovery().await {
            tracing::warn!(%error, "registration refresh after QUIC recovery failed");
        }
    }
}

fn select_server_pin(
    server: Option<&str>,
    explicit_key: Option<[u8; 32]>,
    stored_key: Option<[u8; 32]>,
    embedded: &BuildConfig,
) -> Result<ServerPin> {
    if let Some(key) = explicit_key {
        return Ok(ServerPin::Manual(PublicIdentity::from_bytes(key)?));
    }
    if !embedded.server_public_key.is_empty()
        && server.is_some_and(|server| {
            server
                .trim_end_matches('/')
                .eq_ignore_ascii_case(embedded.default_server.trim_end_matches('/'))
        })
    {
        return Ok(ServerPin::Manual(decode_key(embedded.server_public_key)?));
    }
    Ok(ServerPin::Tofu(
        stored_key.map(PublicIdentity::from_bytes).transpose()?,
    ))
}

pub(crate) fn decode_key(value: &str) -> Result<PublicIdentity> {
    let bytes = BASE64_STANDARD
        .decode(value)
        .map_err(|_| Error::Configuration("server key must be base64".into()))?;
    let bytes = bytes
        .try_into()
        .map_err(|_| Error::Configuration("server key must have 32 bytes".into()))?;
    Ok(PublicIdentity::from_bytes(bytes)?)
}

pub(crate) fn platform() -> Platform {
    if cfg!(target_os = "macos") {
        Platform::Macos
    } else if cfg!(target_os = "windows") {
        Platform::Windows
    } else if cfg!(target_os = "android") {
        Platform::Android
    } else if cfg!(target_os = "ios") {
        Platform::Ios
    } else {
        Platform::Linux
    }
}

pub(crate) async fn direct_prelude(link: &QuicLink, token: [u8; 16]) -> Result<()> {
    tokio::time::timeout(Duration::from_secs(5), async {
        let (mut send, mut recv) = link.open_stream().await?;
        send.write_all(ROUTE_MAGIC).await?;
        send.write_all(&token).await?;
        send.shutdown().await?;
        if recv.read_u8().await? != 1 {
            return Err(Error::Connection("invalid route acknowledgement".into()));
        }
        let mut end = [0];
        if recv.read(&mut end).await? != 0 {
            return Err(Error::Connection("unexpected route data".into()));
        }
        Ok(())
    })
    .await
    .map_err(|_| Error::Connection("direct prelude timed out".into()))?
}

async fn accept_loop(
    endpoint: QuicEndpoint,
    routes: Arc<Routes>,
    hosting: Arc<AtomicBool>,
    direct: mpsc::Sender<QuicLink>,
) {
    let mut workers = JoinSet::new();
    loop {
        tokio::select! {
            accepted = endpoint.accept(), if workers.len() < 64 => {
                let link = match accepted {
                    Ok(link) => link,
                    Err(kd_transport::Error::Closed(_)) => break,
                    Err(error) => {
                        tracing::debug!(%error, "UDP accept failed");
                        tokio::task::yield_now().await;
                        continue;
                    }
                };
                let routes = routes.clone(); let hosting = hosting.clone(); let direct = direct.clone();
                workers.spawn(async move {
                    let result = tokio::time::timeout(Duration::from_secs(5), route_incoming(&link, &routes, &hosting, direct)).await;
                    match result {
                        Ok(Ok(sender)) => { if let Err(error) = sender.try_send(link) { error.into_inner().close("connection queue full"); } }
                        _ => link.close("unrecognized direct connection"),
                    }
                });
            }
            Some(_) = workers.join_next(), if !workers.is_empty() => {},
        }
    }
}

async fn route_incoming(
    link: &QuicLink,
    routes: &Routes,
    hosting: &AtomicBool,
    direct: mpsc::Sender<QuicLink>,
) -> Result<mpsc::Sender<QuicLink>> {
    let (mut send, mut recv) = link.accept_stream().await?;
    let mut magic = [0; 4];
    recv.read_exact(&mut magic).await?;
    if &magic != ROUTE_MAGIC {
        return Err(Error::Connection("unknown connection prelude".into()));
    }
    let mut token = [0; 16];
    recv.read_exact(&mut token).await?;
    let mut end = [0];
    if recv.read(&mut end).await? != 0 {
        return Err(Error::Connection("excess route data".into()));
    }
    let sender = if token == OFFLINE_TOKEN {
        if !hosting.load(Ordering::SeqCst) {
            return Err(Error::Closed);
        }
        direct
    } else if token == KVM_TOKEN {
        routes
            .kvm
            .lock()
            .expect("KVM route poisoned")
            .clone()
            .or_else(|| hosting.load(Ordering::Acquire).then_some(direct))
            .ok_or(Error::Closed)?
    } else {
        loop {
            let changed = routes.changed.notified();
            tokio::pin!(changed);
            changed.as_mut().enable();
            if let Some(route) = routes.map.lock().expect("routes poisoned").get(&token) {
                if route.key.to_bytes() != link.peer_public_key() {
                    return Err(Error::Connection("direct TLS identity mismatch".into()));
                }
                break route.sender.clone();
            }
            changed.await;
        }
    };
    send.write_u8(1).await?;
    send.shutdown().await?;
    Ok(sender)
}
