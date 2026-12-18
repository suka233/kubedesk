//! An installed service delegates near sessions to its authenticated console application.

use std::{
    collections::{HashMap, HashSet},
    net::{IpAddr, Ipv4Addr, SocketAddr},
    sync::{
        Arc, Mutex,
        atomic::{AtomicBool, AtomicU64, Ordering},
    },
    time::Duration,
};

use kd_crypto::{DeviceIdentity, MemoryKnownPeers, PublicIdentity, TofuResult};
use kd_proto::v1::{self as wire, session_message::Payload};
use kd_session::{
    Role, SecureSession,
    core::PeerLabel,
    runtime::{ExpectedPeer, MigrationStatus, NearChannels, SessionIdentity, SessionInfo},
};
use kd_transport::{BoxRecvStream, BoxSendStream, Link, TransportKind, quic::QuicEndpoint};
use serde::{Deserialize, Serialize};
use tokio::{
    io::{AsyncReadExt, AsyncWriteExt},
    sync::{mpsc, oneshot, watch},
    time::Instant,
};
use zeroize::Zeroizing;

use crate::{ConnectionPath, Error, Node, Result, SessionPath, race::Candidate};

const ATTACH_TIMEOUT: Duration = Duration::from_secs(5);

/// Network identity and local address advertised by the service.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Identity {
    /// Registered or offline device label proved by the service.
    pub id: String,
    /// Public identity of the service.
    pub key: [u8; 32],
    /// A LAN endpoint for QR invitations.
    pub address: Option<SocketAddr>,
    server: Option<String>,
    server_key: Option<[u8; 32]>,
}

#[derive(Clone, Copy, Serialize, Deserialize)]
enum Kind {
    Cast,
    ExtendedDisplay,
    Kvm,
}

impl Kind {
    fn of(hello: &wire::Hello) -> Self {
        if hello.kvm {
            Self::Kvm
        } else if hello.second_screen {
            Self::ExtendedDisplay
        } else {
            Self::Cast
        }
    }

    fn channels(self) -> NearChannels {
        match self {
            Self::Kvm => NearChannels::Kvm,
            _ => NearChannels::Cast,
        }
    }
}

/// A one-use invitation delivered only on the authenticated panel connection.
#[derive(Clone, Serialize, Deserialize)]
pub struct Offer {
    endpoint: SocketAddr,
    key: [u8; 32],
    ticket: [u8; 32],
    local: [u8; 32],
    remote: [u8; 32],
    remote_id: String,
    remote_name: String,
    hash: [u8; 32],
    sas: String,
    path: SessionPath,
    source: Option<IpAddr>,
    registered: bool,
    session_id: String,
    kind: Kind,
    dial_id: Option<u64>,
    remote_address: Option<SocketAddr>,
    physical: Option<Physical>,
}

#[derive(Clone, Serialize, Deserialize)]
struct Physical {
    id: u32,
    width: u32,
    height: u32,
    scale: f64,
    hz: f64,
    platform: i32,
    touch: bool,
}

impl From<crate::second_screen::PhysicalScreen> for Physical {
    fn from(physical: crate::second_screen::PhysicalScreen) -> Self {
        let screen = physical.screen;
        Self {
            id: physical.id,
            width: screen.pixel_width,
            height: screen.pixel_height,
            scale: screen.scale,
            hz: screen.refresh_hz,
            platform: screen.platform,
            touch: screen.touch,
        }
    }
}

impl From<Physical> for crate::second_screen::PhysicalScreen {
    fn from(physical: Physical) -> Self {
        Self {
            id: physical.id,
            screen: wire::CastScreen {
                pixel_width: physical.width,
                pixel_height: physical.height,
                scale: physical.scale,
                refresh_hz: physical.hz,
                platform: physical.platform,
                touch: physical.touch,
            },
        }
    }
}

impl std::fmt::Debug for Offer {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter
            .debug_struct("Offer")
            .field("session_id", &self.session_id)
            .finish_non_exhaustive()
    }
}

struct Ticket {
    secret: Zeroizing<[u8; 32]>,
    expires: Instant,
    desktop: [u8; 32],
    claimed: bool,
}

impl Ticket {
    fn new(desktop: [u8; 32]) -> Result<Self> {
        let mut secret = Zeroizing::new([0; 32]);
        getrandom::getrandom(secret.as_mut()).map_err(|_| kd_crypto::Error::RandomUnavailable)?;
        Ok(Self {
            secret,
            expires: Instant::now() + ATTACH_TIMEOUT,
            desktop,
            claimed: false,
        })
    }

    fn claim(&mut self, desktop: [u8; 32], secret: &[u8; 32]) -> bool {
        if self.claimed
            || Instant::now() >= self.expires
            || desktop != self.desktop
            || secret != self.secret.as_ref()
        {
            return false;
        }
        self.claimed = true;
        true
    }
}

/// The current console's near channel, owned by the authenticated panel connection.
pub struct Attachment {
    state: Arc<Attached>,
    owner: std::sync::Weak<Node>,
    offers: mpsc::Receiver<Offer>,
}

struct Attached {
    desktop: [u8; 32],
    offers: mpsc::Sender<Offer>,
    retired: watch::Sender<bool>,
    cast_ready: AtomicBool,
    kvm_ready: AtomicBool,
    companions: Mutex<HashSet<String>>,
}

impl Attachment {
    /// Reports whether this connection owns the given companion playback window.
    pub fn owns_companion(&self, id: &str) -> bool {
        self.state
            .companions
            .lock()
            .expect("near companions poisoned")
            .contains(id)
    }
    /// Receives one service-authenticated near session.
    pub async fn next(&mut self) -> Option<Offer> {
        self.offers.recv().await
    }

    /// Publishes whether the interactive desktop is accepting casts or KVM invitations.
    pub fn discovery(&self, cast: bool, kvm: bool) {
        let cast_changed = self.state.cast_ready.swap(cast, Ordering::AcqRel) != cast;
        if let Some(node) = self.owner.upgrade() {
            let kvm = kvm && !node.service_owns_kvm();
            let kvm_changed = self.state.kvm_ready.swap(kvm, Ordering::AcqRel) != kvm;
            if cast_changed || kvm_changed {
                refresh_discovery(&node);
            }
        }
    }

    /// Dials a near feature with the service's registered identity and offers the link back.
    pub fn dial(
        &self,
        request: DialRequest,
    ) -> futures::future::LocalBoxFuture<'static, Result<()>> {
        let attached = self.state.clone();
        let owner = self.owner.clone();
        Box::pin(async move {
            let node = owner.upgrade().ok_or(Error::Closed)?;
            serve_dial(&node, attached, request).await
        })
    }
}

impl Drop for Attachment {
    fn drop(&mut self) {
        self.state.retired.send_replace(true);
        if let Some(node) = self.owner.upgrade() {
            let mut attached = node.near.attached.lock().expect("near attachment poisoned");
            if attached
                .as_ref()
                .is_some_and(|current| Arc::ptr_eq(current, &self.state))
            {
                attached.take();
                drop(attached);
                refresh_discovery(&node);
            }
        }
    }
}

fn refresh_discovery(_node: &Node) {
    #[cfg(feature = "assist")]
    if let Err(error) = _node.refresh_cast_discovery() {
        tracing::debug!(%error, "could not update service discovery");
    }
}

#[derive(Default)]
pub(crate) struct State {
    service: AtomicBool,
    pub(crate) kvm_service: AtomicBool,
    #[cfg(feature = "assist")]
    kvm_ready: AtomicBool,
    attached: Mutex<Option<Arc<Attached>>>,
    desktop_managed: AtomicBool,
    service_device_id: Mutex<Option<String>>,
    identity: Mutex<Option<Identity>>,
    pub(crate) incoming: Mutex<Option<mpsc::Sender<Incoming>>>,
    dialer: Mutex<Option<Arc<DialState>>>,
    #[cfg(feature = "assist")]
    pub(crate) browser: Mutex<Option<crate::ServiceLanBrowser>>,
}

/// Destination supplied by the authenticated desktop for a specific near feature.
#[derive(Serialize, Deserialize)]
pub enum Dial {
    /// A screen cast or an extended-display stream.
    Cast {
        /// Destination selected by the desktop.
        route: crate::cast::Route,
        /// Whether the session extends the desktop.
        extended: bool,
    },
    /// A direct keyboard and mouse sharing connection.
    #[cfg(feature = "assist")]
    Kvm(crate::kvm::Target),
}

/// Correlates the requested outbound route with the single returned offer.
#[derive(Serialize, Deserialize)]
pub struct DialRequest {
    /// Request correlation scoped to the authenticated panel.
    pub id: u64,
    /// Near feature and network destination.
    pub destination: Dial,
}

type DialResult = Result<(Candidate, String)>;
static NEXT_DIAL: AtomicU64 = AtomicU64::new(1);

struct DialState {
    requests: mpsc::Sender<DialRequest>,
    pending: Mutex<HashMap<u64, oneshot::Sender<DialResult>>>,
}

/// Outbound requests from cast and keyboard-sharing actors on this desktop.
pub struct Dialer {
    state: Arc<DialState>,
    requests: mpsc::Receiver<DialRequest>,
}

impl Dialer {
    /// Reads the next request for the authenticated service.
    pub async fn next(&mut self) -> Option<DialRequest> {
        self.requests.recv().await
    }
}

impl Drop for Dialer {
    fn drop(&mut self) {
        self.state
            .pending
            .lock()
            .expect("near dial registry poisoned")
            .clear();
    }
}

pub(crate) struct Incoming {
    pub(crate) candidate: Candidate,
    pub(crate) registered: bool,
    pub(crate) session_id: String,
}

impl Node {
    /// Marks this host as an installation whose interactive features live in the console app.
    pub fn route_near_to_desktop(&self) {
        self.near.service.store(true, Ordering::Release);
    }

    pub(crate) fn near_service(&self) -> bool {
        self.near.service.load(Ordering::Acquire)
    }

    /// Whether the installed service handles keyboard and mouse sharing itself.
    pub fn service_owns_kvm(&self) -> bool {
        self.near.kvm_service.load(Ordering::Acquire)
    }

    /// Captures the console attachment. Dropping it retires pending and live transfers.
    pub fn attach_near_desktop(&self, desktop: [u8; 32]) -> Result<Attachment> {
        PublicIdentity::from_bytes(desktop)?;
        let (offers, receiver) = mpsc::channel(16);
        let state = Arc::new(Attached {
            desktop,
            offers,
            retired: watch::channel(false).0,
            cast_ready: AtomicBool::new(false),
            kvm_ready: AtomicBool::new(false),
            companions: Mutex::default(),
        });
        let previous = self
            .near
            .attached
            .lock()
            .expect("near attachment poisoned")
            .replace(state.clone());
        if let Some(previous) = previous {
            previous.retired.send_replace(true);
        }
        Ok(Attachment {
            state,
            owner: self.own.clone(),
            offers: receiver,
        })
    }

    /// Supplies the public endpoint information to the authenticated console.
    pub fn near_service_identity(&self) -> Identity {
        Identity {
            id: self.session_id(),
            key: self.public_key(),
            address: self.cast_invite_address(),
            server: self.server_address().map(str::to_owned),
            server_key: self.server_public_key().ok().flatten(),
        }
    }

    /// Gives the installed service ownership of this controller's near presence.
    pub fn mark_near_service_managed(&self) {
        if !self.near.desktop_managed.swap(true, Ordering::AcqRel) {
            refresh_discovery(self);
        }
    }

    /// Whether this controller's near presence belongs to the installed service.
    pub fn near_service_managed(&self) -> bool {
        self.near.desktop_managed.load(Ordering::Acquire)
    }

    #[cfg(feature = "assist")]
    pub(crate) fn near_uses_service(&self) -> bool {
        self.near_service_managed()
            || self
                .near
                .identity
                .lock()
                .expect("near identity poisoned")
                .is_some()
    }

    /// Records the local service's device ID from the host status.
    pub fn set_near_service_device_id(&self, id: Option<String>) {
        *self
            .near
            .service_device_id
            .lock()
            .expect("near device ID poisoned") = id;
    }

    /// Matches this node or its local service in a list of near candidates.
    pub fn is_own_near_id(&self, id: &str) -> bool {
        self.session_id() == id
            || self
                .near
                .service_device_id
                .lock()
                .expect("near device ID poisoned")
                .as_deref()
                == Some(id)
            || self
                .near
                .identity
                .lock()
                .expect("near identity poisoned")
                .as_ref()
                .is_some_and(|identity| identity.id == id)
    }

    /// Sets the console's canonical discovery identity while the panel is attached.
    pub fn set_near_service_identity(&self, identity: Option<Identity>) {
        *self.near.identity.lock().expect("near identity poisoned") = identity;
        refresh_discovery(self);
        self.cast.codes.notify();
    }

    /// Returns the authenticated service identity of this application's installation.
    pub fn near_desktop_identity(&self) -> Option<Identity> {
        self.near
            .identity
            .lock()
            .expect("near identity poisoned")
            .clone()
    }

    pub(crate) fn near_server_matches(&self) -> bool {
        let Some(identity) = self.near_desktop_identity() else {
            return false;
        };
        identity.server.as_deref() == self.server_address()
            && match identity.server {
                Some(_) => {
                    identity.server_key.is_some()
                        && identity.server_key == self.server_public_key().ok().flatten()
                }
                None => true,
            }
    }

    /// Connects the desktop's near route requests to its local panel client.
    pub fn near_dialer(&self) -> Dialer {
        let (requests, receiver) = mpsc::channel(16);
        let state = Arc::new(DialState {
            requests,
            pending: Default::default(),
        });
        *self.near.dialer.lock().expect("near dialer poisoned") = Some(state.clone());
        Dialer {
            state,
            requests: receiver,
        }
    }

    /// Fails one pending request if the local pipe or the service's network dial failed.
    pub fn near_dial_failed(&self, id: u64, status: wire::CastStatus) {
        let _ = self.complete_near_dial(id, Err(crate::cast::failure(status)));
    }

    fn complete_near_dial(&self, id: u64, result: DialResult) -> Result<()> {
        self.near
            .dialer
            .lock()
            .expect("near dialer poisoned")
            .as_ref()
            .and_then(|dialer| {
                dialer
                    .pending
                    .lock()
                    .expect("near dial registry poisoned")
                    .remove(&id)
            })
            .ok_or(Error::Closed)?
            .send(result)
            .map_err(|_| Error::Closed)
    }

    pub(crate) async fn dial_near(&self, destination: Dial) -> DialResult {
        let dialer = self
            .near
            .dialer
            .lock()
            .expect("near dialer poisoned")
            .clone()
            .ok_or(Error::Closed)?;
        let id = NEXT_DIAL.fetch_add(1, Ordering::Relaxed);
        let (reply, result) = oneshot::channel();
        dialer
            .pending
            .lock()
            .expect("near dial registry poisoned")
            .insert(id, reply);
        struct Pending(Arc<DialState>, u64);
        impl Drop for Pending {
            fn drop(&mut self) {
                self.0
                    .pending
                    .lock()
                    .expect("near dial registry poisoned")
                    .remove(&self.1);
            }
        }
        let _pending = Pending(dialer.clone(), id);
        dialer
            .requests
            .try_send(DialRequest { id, destination })
            .map_err(|_| Error::Closed)?;
        result.await.map_err(|_| Error::Closed)?
    }

    #[cfg(feature = "assist")]
    pub(crate) fn near_cast_ready(&self) -> bool {
        self.near
            .attached
            .lock()
            .expect("near attachment poisoned")
            .as_ref()
            .is_some_and(|attachment| attachment.cast_ready.load(Ordering::Acquire))
    }

    pub(crate) fn near_desktop_lifetime(&self) -> Option<watch::Receiver<bool>> {
        self.near
            .attached
            .lock()
            .expect("near attachment poisoned")
            .as_ref()
            .map(|attached| attached.retired.subscribe())
    }

    #[cfg(feature = "assist")]
    pub(crate) fn near_kvm_ready(&self) -> bool {
        if self.service_owns_kvm() {
            return self.near.kvm_ready.load(Ordering::Acquire);
        }
        self.near
            .attached
            .lock()
            .expect("near attachment poisoned")
            .as_ref()
            .is_some_and(|attachment| attachment.kvm_ready.load(Ordering::Acquire))
    }

    #[cfg(feature = "assist")]
    pub(crate) fn set_service_kvm_ready(&self, ready: bool) {
        if self.service_owns_kvm() && self.near.kvm_ready.swap(ready, Ordering::AcqRel) != ready {
            refresh_discovery(self);
        }
    }

    pub(crate) async fn open_desktop_near(
        &self,
        candidate: &Candidate,
        hello: &wire::Hello,
        session_id: &str,
        registered: bool,
        physical: Option<crate::second_screen::PhysicalScreen>,
    ) -> Result<DesktopCarrier> {
        let attached = self
            .near
            .attached
            .lock()
            .expect("near attachment poisoned")
            .clone()
            .ok_or(Error::Closed)?;
        open_desktop(
            attached,
            candidate,
            Kind::of(hello),
            session_id,
            registered,
            None,
            physical,
        )
        .await
    }
}

pub(crate) struct DesktopCarrier {
    pub(crate) session: SecureSession,
    pub(crate) retired: watch::Receiver<bool>,
    _endpoint: Endpoint,
    _companion: Option<CompanionGuard>,
    path_task: Option<tokio::task::JoinHandle<()>>,
}

impl Drop for DesktopCarrier {
    fn drop(&mut self) {
        if let Some(task) = self.path_task.take() {
            task.abort();
        }
    }
}

struct CompanionGuard(Arc<Attached>, String);

impl Drop for CompanionGuard {
    fn drop(&mut self) {
        self.0
            .companions
            .lock()
            .expect("near companions poisoned")
            .remove(&self.1);
    }
}

async fn open_desktop(
    attached: Arc<Attached>,
    candidate: &Candidate,
    kind: Kind,
    session_id: &str,
    registered: bool,
    dial_id: Option<u64>,
    physical: Option<crate::second_screen::PhysicalScreen>,
) -> Result<DesktopCarrier> {
    let endpoint = Endpoint::new()?;
    let mut ticket = Ticket::new(attached.desktop)?;
    let info = candidate.session.info();
    let retired = attached.retired.subscribe();
    if *retired.borrow() {
        return Err(Error::Closed);
    }
    let companion = physical.as_ref().map(|_| {
        let id = crate::race::local_session_id(&candidate.session);
        attached
            .companions
            .lock()
            .expect("near companions poisoned")
            .insert(id.clone());
        CompanionGuard(attached.clone(), id)
    });
    attached
        .offers
        .try_send(Offer {
            endpoint: endpoint.endpoint.local_addr()?,
            key: endpoint.key(),
            ticket: *ticket.secret,
            local: info.local_identity.to_bytes(),
            remote: info.peer_identity.to_bytes(),
            remote_id: info.peer.id.clone(),
            remote_name: info.peer.name.clone(),
            hash: info.handshake_hash,
            sas: info.sas.clone(),
            path: candidate.path,
            source: candidate.source_ip,
            registered,
            session_id: session_id.into(),
            kind,
            dial_id,
            remote_address: candidate.session.metrics().peer_addr,
            physical: physical.map(Into::into),
        })
        .map_err(|_| Error::Closed)?;
    let mut cancelled = retired.clone();
    let (local, status_stream) = tokio::select! {
        result = tokio::time::timeout_at(ticket.expires, endpoint.accept(&mut ticket, opposite(info.role))) =>
            result.map_err(|_| kd_session::Error::Timeout)??,
        _ = cancelled.wait_for(|retired| *retired) => return Err(Error::Closed),
        _ = candidate.session.physical_link_closed() => return Err(Error::Closed),
    };
    let path_task = candidate
        .session
        .migration_status()
        .filter(|_| !matches!(kind, Kind::Kvm))
        .map(move |status| tokio::spawn(send_path_status(status_stream, status)));
    Ok(DesktopCarrier {
        session: local,
        retired,
        _endpoint: endpoint,
        _companion: companion,
        path_task,
    })
}

async fn send_path_status(
    mut stream: BoxSendStream,
    mut updates: watch::Receiver<MigrationStatus>,
) {
    loop {
        let status = updates.borrow_and_update().clone();
        let path = match SessionPath::from_preference(status.preference, status.metrics.kind) {
            SessionPath::Direct(crate::DirectRoute::Lan) => 0,
            SessionPath::Direct(crate::DirectRoute::Overlay) => 1,
            SessionPath::Direct(crate::DirectRoute::Internet) => 2,
            SessionPath::RelayQuic => 3,
            SessionPath::RelayWs => 4,
        };
        let sent = async {
            stream.write_u64(status.generation).await?;
            stream.write_u32(status.attempt).await?;
            stream
                .write_u8(path | if status.connected { 0x80 } else { 0 })
                .await?;
            stream.flush().await
        }
        .await;
        if sent.is_err() || updates.changed().await.is_err() {
            return;
        }
    }
}

async fn receive_path_status(mut stream: BoxRecvStream, updates: watch::Sender<MigrationStatus>) {
    loop {
        let received = async {
            let generation = stream.read_u64().await?;
            let attempt = stream.read_u32().await?;
            let status = stream.read_u8().await?;
            Ok::<_, std::io::Error>((generation, attempt, status))
        };
        let (generation, attempt, status) = tokio::select! {
            result = received => match result { Ok(status) => status, Err(_) => return },
            _ = updates.closed() => return,
        };
        let path = match status & 0x7f {
            0 => SessionPath::Direct(crate::DirectRoute::Lan),
            1 => SessionPath::Direct(crate::DirectRoute::Overlay),
            2 => SessionPath::Direct(crate::DirectRoute::Internet),
            3 => SessionPath::RelayQuic,
            4 => SessionPath::RelayWs,
            _ => return,
        };
        updates.send_modify(|current| {
            current.generation = generation;
            current.attempt = attempt;
            current.connected = status & 0x80 != 0;
            current.preference = path.preference();
            current.metrics.kind = transport_kind(path);
        });
    }
}

fn transport_kind(path: SessionPath) -> TransportKind {
    if path == SessionPath::RelayWs {
        TransportKind::WebSocket
    } else {
        TransportKind::Quic
    }
}

pub(crate) async fn forward(
    node: &Arc<Node>,
    candidate: &mut Candidate,
    desktop: &SecureSession,
    start: Option<(wire::Hello, Option<wire::CastRequest>)>,
    channels: NearChannels,
    registered_id: Option<&str>,
    stop: impl std::future::Future<Output = wire::CloseReason>,
) -> Result<()> {
    let (ready, authenticated) = oneshot::channel();
    let relay = kd_session::runtime::forward_near_session(
        &candidate.session,
        desktop,
        start,
        channels,
        ready,
        stop,
    );
    tokio::pin!(relay);
    tokio::select! {
        result = &mut relay => return Ok(result?),
        Ok(()) = authenticated, if matches!(channels, NearChannels::Cast) => {}
    }
    let session_id = registered_id.map_or_else(
        || crate::race::local_session_id(&candidate.session),
        str::to_owned,
    );
    let _paths = tokio::select! {
        result = &mut relay => return Ok(result?),
        result = crate::paths::start(node, &candidate.session, std::mem::take(&mut candidate.probes), candidate.mode,
            &session_id, Arc::new(Mutex::new(registered_id.map(str::to_owned)))) => result?,
    };
    Ok(relay.await?)
}

fn opposite(role: Role) -> Role {
    match role {
        Role::Controller => Role::Device,
        Role::Device => Role::Controller,
    }
}

async fn serve_dial(node: &Arc<Node>, attached: Arc<Attached>, request: DialRequest) -> Result<()> {
    use kd_proto::v1::CloseReason;
    let _activity = node.session_lease()?;
    let mut retired = attached.retired.subscribe();
    let dial = async {
        Ok::<_, Error>(match request.destination {
            Dial::Cast { route, extended } => {
                let policy = node.cast_policy();
                if !policy.cast_send || (extended && !policy.second_screen) {
                    return Err(crate::cast::failure(wire::CastStatus::PolicyDenied));
                }
                let (candidate, id, _) = crate::cast::Sender::new(node)?.candidate(route).await?;
                let kind = if extended {
                    Kind::ExtendedDisplay
                } else {
                    Kind::Cast
                };
                (candidate, id, kind)
            }
            #[cfg(feature = "assist")]
            Dial::Kvm(target) => {
                if node.service_owns_kvm() {
                    return Err(crate::cast::failure(wire::CastStatus::Unsupported));
                }
                let policy = node.cast_policy();
                if !policy.kvm || !policy.permissions.contains(&crate::Permission::Input) {
                    return Err(crate::cast::failure(wire::CastStatus::PolicyDenied));
                }
                (
                    target
                        .dial(node)
                        .await
                        .map_err(|error| Error::Connection(error.to_string()))?,
                    String::new(),
                    Kind::Kvm,
                )
            }
        })
    };
    let (mut candidate, id, kind) = tokio::select! {
        biased;
        _ = retired.wait_for(|retired| *retired) => return Err(Error::Closed),
        result = dial => result?,
    };
    if !verified(&candidate.session) {
        return Err(crate::cast::failure(wire::CastStatus::PolicyDenied));
    }
    let registered = !id.is_empty();
    let mut desktop = open_desktop(
        attached,
        &candidate,
        kind,
        &id,
        registered,
        Some(request.id),
        None,
    )
    .await?;
    let allowed = |policy: &crate::EffectiveHostPolicy| match kind {
        Kind::Kvm => policy.kvm && policy.permissions.contains(&crate::Permission::Input),
        Kind::Cast => policy.cast_send,
        Kind::ExtendedDisplay => policy.cast_send && policy.second_screen,
    };
    let mut policy = node.cast_policy.subscribe();
    let stop = async {
        tokio::select! {
            _ = desktop.retired.wait_for(|closed| *closed) => CloseReason::HostShutdown,
            _ = policy.wait_for(|policy| !allowed(policy)) => CloseReason::EndedByPolicy,
        }
    };
    forward(
        node,
        &mut candidate,
        &desktop.session,
        None,
        kind.channels(),
        registered.then_some(id.as_str()),
        stop,
    )
    .await
}

/// An ephemeral loopback endpoint specific to one console attachment.
pub struct Endpoint {
    endpoint: QuicEndpoint,
    identity: DeviceIdentity,
}

impl Endpoint {
    /// Opens a loopback-only listener with a fresh identity.
    pub fn new() -> Result<Self> {
        let identity = DeviceIdentity::generate()?;
        let endpoint = QuicEndpoint::bind(
            SocketAddr::from((Ipv4Addr::LOCALHOST, 0)),
            *identity.to_seed(),
            Default::default(),
        )?;
        Ok(Self { endpoint, identity })
    }

    /// Supplies the public key over the authenticated panel connection.
    pub fn key(&self) -> [u8; 32] {
        self.endpoint.public_key()
    }

    async fn accept(
        &self,
        ticket: &mut Ticket,
        role: Role,
    ) -> Result<(SecureSession, BoxSendStream)> {
        loop {
            let link = self.endpoint.accept().await?;
            let peer = link.peer_public_key();
            if peer != ticket.desktop {
                link.close("unrecognized desktop");
                continue;
            }
            let (mut send, mut recv) = link.accept_stream().await?;
            let mut secret = Zeroizing::new([0; 32]);
            recv.read_exact(secret.as_mut()).await?;
            if !ticket.claim(peer, &secret) {
                link.close("invalid desktop invitation");
                return Err(Error::Closed);
            }
            send.write_u8(1).await?;
            send.flush().await?;
            return Ok((self.establish(Box::new(link), role, peer).await?, send));
        }
    }

    /// Accepts a service offer over mutually pinned loopback and dispatches it to this app.
    pub async fn adopt(&self, node: &Node, offer: Offer) -> Result<()> {
        let session = tokio::time::timeout(ATTACH_TIMEOUT, self.receive(node, &offer))
            .await
            .map_err(|_| kd_session::Error::Timeout)??;
        if let Some(id) = offer.dial_id {
            return node.complete_near_dial(
                id,
                Ok((
                    Candidate {
                        session,
                        source_ip: offer.source,
                        path: offer.path,
                        probes: Vec::new(),
                        mode: ConnectionPath::DirectOnly,
                        kvm: matches!(offer.kind, Kind::Kvm),
                        desktop_handoff: true,
                        companion_display: None,
                    },
                    offer.session_id,
                )),
            );
        }
        let registered = offer.registered && node.near_server_matches();
        match offer.kind {
            #[cfg(feature = "assist")]
            Kind::Kvm => node.kvm.accept(session, registered).await,
            #[cfg(not(feature = "assist"))]
            Kind::Kvm => Err(kd_session::Error::Unsupported("keyboard and mouse sharing").into()),
            Kind::Cast | Kind::ExtendedDisplay => {
                let session_id = crate::race::local_session_id(&session);
                let incoming = node
                    .near
                    .incoming
                    .lock()
                    .expect("near host queue poisoned")
                    .clone()
                    .ok_or(Error::Closed)?;
                incoming
                    .try_send(Incoming {
                        candidate: Candidate {
                            session,
                            source_ip: offer.source,
                            path: offer.path,
                            probes: Vec::new(),
                            mode: ConnectionPath::DirectOnly,
                            kvm: false,
                            desktop_handoff: true,
                            companion_display: offer.physical.map(Into::into),
                        },
                        registered,
                        session_id,
                    })
                    .map_err(|_| Error::Closed)
            }
        }
    }

    async fn receive(&self, node: &Node, offer: &Offer) -> Result<SecureSession> {
        if !offer.endpoint.ip().is_loopback() || offer.endpoint.port() == 0 {
            return Err(Error::Closed);
        }
        let link = self.endpoint.connect(offer.endpoint, offer.key).await?;
        let (mut send, mut receive) = link.open_stream().await?;
        send.write_all(&offer.ticket).await?;
        send.shutdown().await?;
        if receive.read_u8().await? != 1 {
            return Err(Error::Closed);
        }
        let role = if offer.dial_id.is_some() {
            Role::Controller
        } else {
            Role::Device
        };
        let mut session = self.establish(Box::new(link), role, offer.key).await?;
        let scope = if offer.registered && node.near_server_matches() {
            node.server_address().unwrap_or_default()
        } else if offer.dial_id.is_some() {
            "cast-lan"
        } else {
            "direct-host"
        };
        let peer = PublicIdentity::from_bytes(offer.remote)?;
        let mut peers = node.peer_store(scope);
        let tofu = kd_crypto::check_tofu(&mut peers, &offer.remote_id, peer)?;
        session.adopt_near_identity(SessionInfo {
            role,
            local_identity: PublicIdentity::from_bytes(offer.local)?,
            peer_identity: peer,
            peer: PeerLabel {
                id: offer.remote_id.clone(),
                name: offer.remote_name.clone(),
            },
            sas: offer.sas.clone(),
            tofu,
            handshake_hash: offer.hash,
        })?;
        session.set_near_peer_address(offer.remote_address);
        if !matches!(offer.kind, Kind::Kvm) {
            let (status, updates) = watch::channel(MigrationStatus {
                generation: 0,
                attempt: 0,
                connected: true,
                preference: offer.path.preference(),
                metrics: kd_transport::LinkMetrics {
                    kind: transport_kind(offer.path),
                    peer_addr: offer.remote_address,
                    local_addr: None,
                    rtt: None,
                    loss_rate: None,
                    estimated_bandwidth: None,
                },
            });
            session.set_near_path(updates);
            tokio::spawn(receive_path_status(receive, status));
        }
        Ok(session)
    }

    async fn establish(
        &self,
        link: Box<dyn Link>,
        role: Role,
        peer: [u8; 32],
    ) -> Result<SecureSession> {
        Ok(SecureSession::establish(
            link,
            role,
            SessionIdentity {
                key: &self.identity,
                id: "desktop",
                name: "Desktop",
            },
            ExpectedPeer {
                id: "desktop",
                public_key: Some(PublicIdentity::from_bytes(peer)?),
            },
            &mut MemoryKnownPeers::new(),
        )
        .await?)
    }
}

pub(crate) fn channels(hello: &wire::Hello) -> NearChannels {
    Kind::of(hello).channels()
}

pub(crate) async fn reject(session: &SecureSession, status: wire::NearStatus) -> Result<()> {
    send_hello(session, false, status).await?;
    let _ = session.close(wire::CloseReason::PermissionDenied).await;
    Ok(())
}

pub(crate) async fn send_hello(
    session: &SecureSession,
    cast: bool,
    status: wire::NearStatus,
) -> Result<()> {
    session
        .control_sender()
        .send_wait(crate::race::message(Payload::Hello(wire::Hello {
            protocol_version: kd_proto::PROTOCOL_VERSION,
            near: (status != wire::NearStatus::Unspecified).then(|| {
                Box::new(wire::NearHello {
                    status: status as i32,
                    ..Default::default()
                })
            }),
            cast,
            second_screen: cast,
            capabilities: Some(wire::Capabilities {
                channels: vec![wire::ChannelKind::Control as i32],
                ..Default::default()
            }),
            ..Default::default()
        })))
        .await?;
    Ok(())
}

pub(crate) fn verified(session: &SecureSession) -> bool {
    !matches!(session.info().tofu, TofuResult::Changed { .. })
}

pub(crate) async fn desktop_ended(retired: Option<watch::Receiver<bool>>) {
    if let Some(mut retired) = retired {
        let _ = retired.wait_for(|closed| *closed).await;
    } else {
        std::future::pending::<()>().await;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test(start_paused = true)]
    async fn ticket_is_bound_to_the_desktop_and_consumed_once_before_expiry() {
        let desktop = [1; 32];
        let mut ticket = Ticket::new(desktop).unwrap();
        let secret = *ticket.secret;
        assert!(!ticket.claim([2; 32], &secret));
        assert!(!ticket.claim(desktop, &[3; 32]));
        assert!(ticket.claim(desktop, &secret));
        assert!(!ticket.claim(desktop, &secret));

        let mut ticket = Ticket::new(desktop).unwrap();
        let secret = *ticket.secret;
        tokio::time::advance(ATTACH_TIMEOUT).await;
        assert!(!ticket.claim(desktop, &secret));
    }
}
