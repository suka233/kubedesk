use std::{
    collections::{HashMap, hash_map::RandomState},
    hash::{BuildHasher, Hasher},
    io,
    net::SocketAddr,
    sync::{Arc, LazyLock, Mutex},
    time::Duration,
};

use futures::StreamExt;
use kd_crypto::{DeviceIdentity, PublicIdentity};
use kd_proto::v1::{
    AddressCandidate, ConnectErrorCode, ConnectPlan, ConnectRequest, DeviceClaim, Heartbeat,
    IncomingConnection, PeerRole, Platform, PolicyUpdate, Register, RegisterStatus,
    RegistrationSessions, RelayBind, SessionReport, TerminateSession, rendezvous_message::Payload,
};
use kd_transport::{
    Link, TransportKind,
    proxy::ProxyConfig,
    quic::{QuicEndpoint, QuicOptions},
    websocket::WebSocketConnector,
};
use tokio::{
    io::AsyncWriteExt,
    runtime::{Builder, Handle, Id, RuntimeFlavor},
    sync::{Notify, broadcast, mpsc, oneshot, watch},
    task::JoinHandle,
    time::{Instant, MissedTickBehavior},
};
use tokio_util::{
    sync::CancellationToken,
    task::{AbortOnDropHandle, TaskTracker},
};
use tracing::instrument::WithSubscriber;

use crate::{ConnectionFailures, Error, Result, ServerInfo, local_candidates, wire::Channel};

const QUIC_LEAD: Duration = Duration::from_millis(300);
const WEBSOCKET_PREFERENCE_TTL: Duration = Duration::from_secs(10 * 60);
const INITIAL_RECONNECT_DELAY: Duration = Duration::from_secs(1);
const MAX_RECONNECT_DELAY: Duration = Duration::from_secs(30);
const HEARTBEAT_INTERVAL: Duration = Duration::from_secs(5);
const HEARTBEAT_TIMEOUT: Duration = Duration::from_secs(45);
// How long the server may take to answer when the caller doubts that the link still works.
const CHECK_TIMEOUT: Duration = Duration::from_secs(2);
const CONTROL_REQUEST_TIMEOUT: Duration = Duration::from_secs(30);
// Leave time for the application to finish exiting after the network wait.
const CONTROL_CLOSE_TIMEOUT: Duration = Duration::from_millis(450);
type QuicDestination = (String, [u8; 32]);

#[derive(Default)]
struct ControlTasks {
    stop: CancellationToken,
    active: TaskTracker,
}

static CONTROL_TASKS: LazyLock<Mutex<HashMap<Id, ControlTasks>>> = LazyLock::new(Mutex::default);

struct ControlTaskScope(Id);

impl Drop for ControlTaskScope {
    fn drop(&mut self) {
        CONTROL_TASKS
            .lock()
            .expect("control tasks poisoned")
            .remove(&self.0);
    }
}

fn with_control_tasks<T>(owner: &Handle, operation: impl FnOnce(&ControlTasks) -> T) -> T {
    let id = owner.id();
    let mut scopes = CONTROL_TASKS.lock().expect("control tasks poisoned");
    let mut new_scope = false;
    let tasks = scopes.entry(id).or_insert_with(|| {
        new_scope = true;
        ControlTasks::default()
    });
    let result = operation(tasks);
    drop(scopes);
    if new_scope {
        let scope = ControlTaskScope(id);
        owner.spawn(async move {
            // Keep the shutdown state until the owning runtime stops.
            let _scope = scope;
            std::future::pending::<()>().await;
        });
    }
    result
}

fn control_runtime() -> io::Result<&'static Handle> {
    static RUNTIME: LazyLock<io::Result<Handle>> = LazyLock::new(|| {
        let runtime = Builder::new_current_thread().enable_all().build()?;
        let handle = runtime.handle().clone();
        std::thread::Builder::new()
            .name("server-control".into())
            .spawn(move || runtime.block_on(std::future::pending::<()>()))?;
        Ok(handle)
    });
    RUNTIME
        .as_ref()
        .map_err(|error| io::Error::new(error.kind(), error.to_string()))
}

/// Closes the given runtime's server control connections within one shared 450 ms budget.
/// Call from the application's shutdown path while the owning runtime is alive.
pub fn shutdown_control_connections(owner: &Handle) {
    let deadline = std::time::Instant::now() + CONTROL_CLOSE_TIMEOUT;
    let tasks = with_control_tasks(owner, |controls| {
        controls.stop.cancel();
        controls.active.close();
        controls.active.clone()
    });
    if tasks.is_empty() {
        return;
    }
    let (done, finished) = std::sync::mpsc::channel();
    // Tracked tasks already have a running control runtime.
    if let Ok(runtime) = control_runtime() {
        runtime.spawn(async move {
            tasks.wait().await;
            let _ = done.send(());
        });
        let _ =
            finished.recv_timeout(deadline.saturating_duration_since(std::time::Instant::now()));
    }
}

/// Exponential reconnect delay with independent jitter on each wait.
pub struct ReconnectBackoff(Duration);

impl Default for ReconnectBackoff {
    fn default() -> Self {
        Self(INITIAL_RECONNECT_DELAY)
    }
}

impl ReconnectBackoff {
    /// Schedules the next wait. A policy wait starts at the capped interval.
    pub fn next_attempt(&mut self, waiting_for_policy: bool) -> Instant {
        let base = if waiting_for_policy {
            MAX_RECONNECT_DELAY
        } else {
            self.0
        };
        self.0 = (base * 2).min(MAX_RECONNECT_DELAY);
        // Use process-randomized hash seeds for scheduling jitter.
        let sample = RandomState::new().build_hasher().finish() as f64 / u64::MAX as f64;
        let minimum = base.mul_f64(0.8);
        let maximum = base.mul_f64(1.2).min(MAX_RECONNECT_DELAY);
        Instant::now() + minimum + (maximum - minimum).mul_f64(sample)
    }
}

/// Wakes a waiting reconnect attempt, or has a connected link checked. Never queues work for later.
#[derive(Default)]
pub struct ReconnectTrigger {
    manual: Notify,
    network: Notify,
}

impl ReconnectTrigger {
    /// Requests an attempt during backoff or after automatic retries have stopped. A connected
    /// link has to answer within seconds or is replaced.
    pub fn reconnect_now(&self) {
        self.manual.notify_waiters();
    }

    /// Shortens the first retry's wait after a change of local addresses.
    pub fn network_changed(&self) {
        self.network.notify_waiters();
    }

    /// Arms the wakeups before publishing the deadline, or waits for an explicit retry.
    pub async fn wait(
        &self,
        backoff: &mut ReconnectBackoff,
        retry: bool,
        waiting_for_policy: bool,
        publish: impl FnOnce(Option<Instant>),
    ) {
        // A change of route can help immediately. Once a retry has failed, the
        // remaining waits must elapse even if interface addresses keep changing.
        let first_retry = backoff.0 == INITIAL_RECONNECT_DELAY;
        let retry_at = retry.then(|| backoff.next_attempt(waiting_for_policy));
        let manual = self.manual.notified();
        let network = self.network.notified();
        publish(retry_at);
        if let Some(retry_at) = retry_at {
            tokio::select! {
                _ = tokio::time::sleep_until(retry_at) => {},
                _ = manual => tracing::debug!("server retry requested"),
                _ = network, if first_retry => tracing::debug!("server retry accelerated by an address change"),
            }
        } else {
            manual.await;
        }
    }
}

#[derive(Default)]
struct WebSocketPreferences {
    expires_at: HashMap<QuicDestination, Instant>,
    generation: u64,
}

static WEBSOCKET_PREFERENCES: LazyLock<Mutex<WebSocketPreferences>> = LazyLock::new(Mutex::default);

/// Clears the cached WebSocket preferences for future control and relay dials.
pub fn clear_websocket_preferences() {
    let mut preferences = WEBSOCKET_PREFERENCES
        .lock()
        .expect("transport preference poisoned");
    preferences.expires_at.clear();
    preferences.generation += 1;
}

/// Reusable UDP endpoint and WebSocket fallback policy.
#[derive(Clone)]
pub struct Transports {
    pub quic: Option<QuicEndpoint>,
    pub websocket: bool,
    pub quic_timeout: Duration,
    pub websocket_timeout: Duration,
}

impl Transports {
    /// Creates one dual-stack endpoint for control, relay, and later direct links.
    pub fn new(identity: &DeviceIdentity) -> Result<Self> {
        let _entered = control_runtime()?.enter();
        let endpoint = QuicEndpoint::bind(
            "[::]:0".parse().expect("literal socket address"),
            *identity.to_seed(),
            QuicOptions::default(),
        )?;
        Ok(Self {
            quic: Some(endpoint),
            websocket: true,
            quic_timeout: Duration::from_secs(3),
            websocket_timeout: Duration::from_secs(10),
        })
    }

    /// Binds the node's shared endpoint with an I/O driver independent of its LocalSet.
    pub fn bind_recovering_endpoint(
        listen: SocketAddr,
        identity: &DeviceIdentity,
    ) -> kd_transport::Result<QuicEndpoint> {
        // The normal multi-thread executor already drives UDP on its workers.
        // With an embedded current-thread executor, the control thread drives UDP too.
        let _entered = match Handle::try_current() {
            Ok(handle) if handle.runtime_flavor() == RuntimeFlavor::MultiThread => None,
            _ => Some(control_runtime()?.enter()),
        };
        QuicEndpoint::bind_recovering(listen, *identity.to_seed(), QuicOptions::default())
    }

    /// Uses only a system-trusted WebSocket connection.
    pub fn websocket_only() -> Self {
        Self {
            quic: None,
            websocket: true,
            quic_timeout: Duration::from_secs(3),
            websocket_timeout: Duration::from_secs(10),
        }
    }

    async fn candidates(&self) -> Result<Vec<AddressCandidate>> {
        let Some(endpoint) = self.quic.clone() else {
            return Ok(Vec::new());
        };
        tokio::task::spawn_blocking(move || local_candidates(&endpoint))
            .await
            .map_err(io::Error::other)?
    }
}

/// The latest successful registration, retained across reconnects.
#[derive(Clone, Debug)]
pub struct Registration {
    pub id: String,
    pub observed_candidate: Option<AddressCandidate>,
    /// Registered as an outgoing controller only.
    pub controller_only: bool,
}

/// Asynchronous control events. Subscribe before registering to receive invitations.
#[derive(Clone, Debug)]
pub enum Event {
    IncomingConnection(IncomingConnection),
    PolicyUpdate(PolicyUpdate),
    TerminateSession(TerminateSession),
    Disconnected,
    Reconnected,
}

/// Current availability of the authenticated control channel.
#[derive(Clone, Debug)]
pub enum ControlStatus {
    Connected(TransportKind),
    Connecting { retry_at: Option<Instant> },
    Error(Arc<Error>),
}

enum Response {
    Registered(String),
    Plan(ConnectPlan),
    Acknowledged,
}

struct Command {
    payload: Payload,
    active_sessions: Option<Vec<String>>,
    reply: oneshot::Sender<Result<Response>>,
}

struct Pending {
    command: Command,
    deadline: Instant,
}

type ActiveSessionIds = Mutex<Option<Box<dyn Fn() -> Vec<String> + Send + Sync>>>;

/// An encrypted control connection with heartbeats and exponential reconnects.
pub struct ControlConnection {
    policy: watch::Sender<Option<PolicyUpdate>>,
    policy_task: JoinHandle<()>,
    commands: mpsc::Sender<Command>,
    events: broadcast::Sender<Event>,
    registration: watch::Receiver<Option<Registration>>,
    status: watch::Receiver<ControlStatus>,
    retry_status: watch::Receiver<(ControlStatus, Option<&'static str>)>,
    reconnect: Arc<ReconnectTrigger>,
    active_session_ids: Arc<ActiveSessionIds>,
    stop: CancellationToken,
    info: watch::Receiver<ServerInfo>,
    identity: Arc<DeviceIdentity>,
    transports: Transports,
    proxy: Option<ProxyConfig>,
}

impl ControlConnection {
    /// Connects using a verified discovery key, trying QUIC before WebSocket.
    pub async fn connect(
        info: ServerInfo,
        identity: Arc<DeviceIdentity>,
        transports: Transports,
    ) -> Result<Self> {
        Self::connect_using(info, identity, transports, None, Arc::default()).await
    }

    /// Connects and reconnects exclusively over WebSocket through the configured proxy.
    pub async fn connect_with_proxy(
        info: ServerInfo,
        identity: Arc<DeviceIdentity>,
        proxy: ProxyConfig,
    ) -> Result<Self> {
        Self::connect_using(
            info,
            identity,
            Transports::websocket_only(),
            Some(proxy),
            Arc::default(),
        )
        .await
    }

    /// Connects with shared failure logging across discovery, transport and registration.
    pub async fn connect_using(
        info: ServerInfo,
        identity: Arc<DeviceIdentity>,
        transports: Transports,
        proxy: Option<ProxyConfig>,
        failures: Arc<ConnectionFailures>,
    ) -> Result<Self> {
        // Establish on the same runtime that will own the socket, timers and reconnects.
        // Dropping the startup future cancels the in-progress dial.
        let runtime = control_runtime()?;
        let owner = Handle::try_current().unwrap_or_else(|_| runtime.clone());
        let dial = with_control_tasks(&owner, |controls| {
            if controls.stop.is_cancelled() {
                return Err(Error::Disconnected);
            }
            Ok(AbortOnDropHandle::new(
                controls.active.spawn_on(
                    Self::connect_on_control_thread(
                        info,
                        identity,
                        transports,
                        proxy,
                        failures,
                        controls.stop.child_token(),
                        controls.active.clone(),
                    )
                    .with_current_subscriber(),
                    runtime,
                ),
            ))
        })?;
        dial.await.map_err(io::Error::other)?
    }

    async fn connect_on_control_thread(
        info: ServerInfo,
        identity: Arc<DeviceIdentity>,
        transports: Transports,
        proxy: Option<ProxyConfig>,
        failures: Arc<ConnectionFailures>,
        stop: CancellationToken,
        tasks: TaskTracker,
    ) -> Result<Self> {
        let mut channel = tokio::select! {
            biased;
            _ = stop.cancelled() => return Err(Error::Disconnected),
            channel = establish(&info, &identity, &transports, proxy.as_ref(), false, Some(&failures)) => channel?,
        };
        let (commands, receiver) = mpsc::channel(32);
        let (events, mut observed) = broadcast::channel(64);
        let policy = watch::channel(None).0;
        let updates = policy.clone();
        let policy_task = tokio::spawn(async move {
            loop {
                match observed.recv().await {
                    Ok(Event::PolicyUpdate(value)) => {
                        updates.send_replace(Some(value));
                    }
                    Ok(Event::Disconnected) | Err(broadcast::error::RecvError::Lagged(_)) => {
                        updates.send_replace(None);
                    }
                    Err(broadcast::error::RecvError::Closed) => break,
                    _ => {}
                }
            }
        });
        let (registration_tx, registration) = watch::channel(None);
        let initial_status = ControlStatus::Connected(channel.link.metrics().kind);
        let (status_tx, status) = watch::channel(initial_status.clone());
        let (retry_status_tx, retry_status) = watch::channel((initial_status, None));
        let publish_status = move |status: ControlStatus, reason| {
            status_tx.send_replace(status.clone());
            retry_status_tx.send_replace((status, reason));
        };
        let (info_tx, info) = watch::channel(info);
        let reconnect = Arc::new(ReconnectTrigger::default());
        let active_session_ids = Arc::new(ActiveSessionIds::default());
        let close = stop.clone();
        let control_identity = identity.clone();
        let control_transports = transports.clone();
        let control_proxy = proxy.clone();
        let control_events = events.clone();
        let control_reconnect = reconnect.clone();
        let control_sessions = active_session_ids.clone();
        tasks.spawn(
            async move {
                tokio::select! {
                    biased;
                    _ = close.cancelled() => {},
                    () = actor(
                        &mut channel, info_tx, control_identity, control_transports,
                        control_proxy, receiver, control_events, registration_tx,
                        publish_status, control_reconnect, control_sessions, failures,
                    ) => {},
                }
                close_control(&mut channel).await;
            }
            .with_current_subscriber(),
        );
        Ok(Self {
            policy,
            policy_task,
            commands,
            events,
            registration,
            status,
            retry_status,
            reconnect,
            active_session_ids,
            stop,
            info,
            identity,
            transports,
            proxy,
        })
    }

    /// Subscribes to invitations and connection lifetime events.
    pub fn events(&self) -> broadcast::Receiver<Event> {
        self.events.subscribe()
    }
    /// Waits for the current registration's policy, including updates received before a
    /// subscriber attached. Hosting must resolve it before authorizing media.
    pub async fn policy(&self) -> Result<PolicyUpdate> {
        let mut updates = self.policy.subscribe();
        tokio::time::timeout(Duration::from_secs(5), async {
            loop {
                if let Some(policy) = updates.borrow_and_update().clone() {
                    return Ok(policy);
                }
                updates.changed().await.map_err(|_| Error::Disconnected)?;
            }
        })
        .await
        .map_err(|_| Error::Timeout)?
    }

    /// Returns the latest normalized ID and observed UDP candidate.
    pub fn registration(&self) -> Option<Registration> {
        self.registration.borrow().clone()
    }

    /// Returns the active transport, or `None` during reconnection.
    pub fn transport_kind(&self) -> Option<TransportKind> {
        match *self.status.borrow() {
            ControlStatus::Connected(kind) => Some(kind),
            _ => None,
        }
    }

    /// Watches reconnect deadlines, attempts, and permanent failures.
    pub fn status(&self) -> watch::Receiver<ControlStatus> {
        self.status.clone()
    }

    /// Watches control status together with the latest refusal during registration recovery.
    pub fn status_with_retry_reason(
        &self,
    ) -> watch::Receiver<(ControlStatus, Option<&'static str>)> {
        self.retry_status.clone()
    }

    /// Requests a reconnect if the connection is waiting for another attempt, or no longer answers.
    pub fn reconnect_now(&self) {
        self.reconnect.reconnect_now();
    }

    /// Wakes the first retry after a local network change.
    pub fn network_changed(&self) {
        self.reconnect.network_changed();
    }

    /// Starts closing control and stops automatic registration restoration without blocking.
    pub fn disconnect(&self) {
        self.stop.cancel();
        self.policy_task.abort();
    }

    /// Supplies the current hosted session IDs for device registrations, including empty lists.
    pub fn set_active_session_ids_source(
        &self,
        source: impl Fn() -> Vec<String> + Send + Sync + 'static,
    ) {
        *self
            .active_session_ids
            .lock()
            .expect("session ID source poisoned") = Some(Box::new(source));
    }

    /// Registers an optional ID; interface candidates are added automatically.
    pub async fn register(
        &self,
        id: Option<String>,
        name: impl Into<String>,
        platform: Platform,
        candidates: Vec<AddressCandidate>,
    ) -> Result<String> {
        self.register_with_role(id, name.into(), platform, candidates, false)
            .await
    }

    /// Registers an outgoing controller without listing it as a reachable device.
    pub async fn register_controller(
        &self,
        id: Option<String>,
        name: impl Into<String>,
        platform: Platform,
        candidates: Vec<AddressCandidate>,
    ) -> Result<String> {
        if !self.info.borrow().controller_only {
            return Err(Error::Protocol(
                "server does not support controller-only registration",
            ));
        }
        self.register_with_role(id, name.into(), platform, candidates, true)
            .await
    }

    async fn register_with_role(
        &self,
        id: Option<String>,
        name: String,
        platform: Platform,
        mut candidates: Vec<AddressCandidate>,
        controller_only: bool,
    ) -> Result<String> {
        if !controller_only {
            self.policy.send_replace(None);
        }
        if self.proxy.is_some() {
            candidates.clear();
        } else {
            merge_candidates(&mut candidates, self.transports.candidates().await?);
        }
        let payload = Payload::Register(Register {
            id: id.unwrap_or_default(),
            ed25519_public_key: self.identity.public_identity().to_bytes().to_vec(),
            device_name: name,
            platform: platform as i32,
            local_candidates: candidates,
            capabilities: None,
            nat_hint: 0,
            os_version: String::new(),
            app_version: env!("CARGO_PKG_VERSION").into(),
            controller_only,
        });
        match self.request(payload).await? {
            Response::Registered(id) => Ok(id),
            _ => Err(Error::Protocol("unexpected registration response")),
        }
    }

    /// Requests a plan. An unregistered controller is automatically registered.
    /// Calls are serialized because the protocol has no request correlation IDs.
    pub async fn connect_request(
        &self,
        target_id: impl Into<String>,
        candidates: Vec<AddressCandidate>,
    ) -> Result<ConnectPlan> {
        self.connect_request_with_code(target_id, candidates, String::new())
            .await
    }

    /// Requests a plan with an optional one-use server authorization code.
    pub async fn connect_request_with_code(
        &self,
        target_id: impl Into<String>,
        mut candidates: Vec<AddressCandidate>,
        connect_code: String,
    ) -> Result<ConnectPlan> {
        if self.registration().is_none() {
            self.register(None, "Controller", Platform::Unspecified, Vec::new())
                .await?;
        }
        if self.proxy.is_some() {
            candidates.clear();
        } else {
            merge_candidates(&mut candidates, self.transports.candidates().await?);
            if let Some(observed) = self.registration().and_then(|v| v.observed_candidate) {
                merge_candidates(&mut candidates, vec![observed]);
            }
        }
        match self
            .request(Payload::ConnectRequest(ConnectRequest {
                target_id: target_id.into(),
                candidates,
                connect_code,
            }))
            .await?
        {
            Response::Plan(plan) => Ok(plan),
            _ => Err(Error::Protocol("unexpected plan response")),
        }
    }

    /// Reports a controlled session's chosen path or cumulative final byte count.
    pub async fn report_session(&self, report: SessionReport) -> Result<()> {
        match self.request(Payload::SessionReport(report)).await? {
            Response::Acknowledged => Ok(()),
            _ => Err(Error::Protocol("unexpected report response")),
        }
    }

    /// Sends a confirmation code for the HTTP device claim.
    /// The server stores it for up to five minutes when the device has no owner.
    pub async fn publish_claim_code(&self, code: String) -> Result<()> {
        match self
            .request(Payload::DeviceClaim(DeviceClaim { code }))
            .await?
        {
            Response::Acknowledged => Ok(()),
            _ => Err(Error::Protocol("unexpected claim response")),
        }
    }

    /// Authenticates a new relay link with this connection's identity and transports.
    pub async fn relay_bind(&self, token: &[u8], role: PeerRole) -> Result<Box<dyn Link>> {
        let info = self.info.borrow().clone();
        relay_bind_using(
            &info,
            token,
            role,
            &self.identity,
            &self.transports,
            self.proxy.as_ref(),
        )
        .await
    }

    async fn request(&self, payload: Payload) -> Result<Response> {
        if self.stop.is_cancelled() || self.transport_kind().is_none() {
            return Err(Error::Disconnected);
        }
        let active_sessions = match &payload {
            Payload::Register(request) if !request.controller_only => {
                collect_session_ids(self.active_session_ids.clone()).await?
            }
            _ => None,
        };
        let (reply, receive) = oneshot::channel();
        self.commands
            .send(Command {
                payload,
                active_sessions,
                reply,
            })
            .await
            .map_err(|_| Error::Disconnected)?;
        receive.await.map_err(|_| Error::Disconnected)?
    }
}

impl Drop for ControlConnection {
    fn drop(&mut self) {
        self.disconnect();
    }
}

pub(crate) fn merge_candidates(
    into: &mut Vec<AddressCandidate>,
    candidates: Vec<AddressCandidate>,
) {
    for candidate in candidates {
        if !into.contains(&candidate) {
            into.push(candidate);
        }
    }
}

async fn establish(
    info: &ServerInfo,
    identity: &DeviceIdentity,
    transports: &Transports,
    proxy: Option<&ProxyConfig>,
    relay: bool,
    failures: Option<&ConnectionFailures>,
) -> Result<Channel> {
    let started = Instant::now();
    let pin = info.pinned_key()?;
    let quic_address = if relay { &info.relay.quic } else { &info.quic };
    let ws_address = if relay { &info.relay.ws } else { &info.ws };
    let websocket = async {
        let started = Instant::now();
        let attempt = async {
            let link = WebSocketConnector
                .connect_with_server_tls(ws_address, proxy, info.bound_tls_spki())
                .await?;
            Channel::connect(link, identity, pin).await
        };
        let result = tokio::time::timeout(transports.websocket_timeout, attempt)
            .await
            .unwrap_or_else(|_| {
                if proxy.is_some() {
                    Err(
                        kd_transport::Error::from(kd_transport::proxy::Error::ConnectTimeout)
                            .into(),
                    )
                } else {
                    Err(Error::Timeout)
                }
            });
        if let Err(error) = &result
            && let Some(failures) = failures
        {
            failures.report("websocket", error);
        }
        tracing::debug!(
            stage = "server_transport",
            transport = "WebSocket",
            elapsed_ms = started.elapsed().as_millis() as u64,
            success = result.is_ok(),
            "server transport attempt finished"
        );
        result
    };
    let channel = match transports.quic.as_ref().filter(|_| proxy.is_none()) {
        Some(endpoint) => {
            if endpoint.public_key() != identity.public_identity().to_bytes() {
                return Err(Error::Protocol("UDP endpoint and Noise identities differ"));
            }
            let quic = async {
                let started = Instant::now();
                let attempt = async {
                    let mut last = std::io::Error::new(
                        std::io::ErrorKind::AddrNotAvailable,
                        "QUIC address resolved to no endpoints",
                    )
                    .into();
                    for addr in tokio::net::lookup_host(quic_address).await? {
                        match endpoint.connect(addr, pin.to_bytes()).await {
                            Ok(link) => {
                                return Channel::connect(Box::new(link), identity, pin).await;
                            }
                            Err(error) => last = error.into(),
                        }
                    }
                    Err(last)
                };
                let result = tokio::time::timeout(transports.quic_timeout, attempt)
                    .await
                    .unwrap_or(Err(Error::Timeout));
                if let Err(error) = &result
                    && let Some(failures) = failures
                {
                    failures.report("quic", error);
                }
                tracing::debug!(
                    stage = "server_transport",
                    transport = "QUIC",
                    elapsed_ms = started.elapsed().as_millis() as u64,
                    success = result.is_ok(),
                    "server transport attempt finished"
                );
                result
            };
            if transports.websocket {
                let destination = (quic_address.clone(), pin.to_bytes());
                race_transports(destination, quic, websocket).await?
            } else {
                quic.await?
            }
        }
        None if transports.websocket => websocket.await?,
        None => return Err(Error::Protocol("no transport enabled")),
    };
    if !relay {
        let metrics = channel.link.metrics();
        tracing::debug!(
            stage = "server_connected",
            transport = match metrics.kind {
                TransportKind::Quic => "QUIC",
                _ => "WebSocket",
            },
            peer_addr = ?metrics.peer_addr,
            elapsed_ms = started.elapsed().as_millis() as u64,
            "server control connected"
        );
    }
    Ok(channel)
}

async fn race_transports<T>(
    destination: QuicDestination,
    quic: impl Future<Output = Result<T>>,
    websocket: impl Future<Output = Result<T>>,
) -> Result<T> {
    let (skip_quic, generation) = {
        let mut preferences = WEBSOCKET_PREFERENCES
            .lock()
            .expect("transport preference poisoned");
        let now = Instant::now();
        preferences.expires_at.retain(|_, expiry| *expiry > now);
        (
            preferences.expires_at.contains_key(&destination),
            preferences.generation,
        )
    };
    if skip_quic {
        return websocket.await;
    }

    let websocket = async {
        let channel = websocket.await?;
        let mut preferences = WEBSOCKET_PREFERENCES
            .lock()
            .expect("transport preference poisoned");
        // A race started before a clear can finish using the old endpoint.
        if preferences.generation == generation {
            preferences
                .expires_at
                .insert(destination, Instant::now() + WEBSOCKET_PREFERENCE_TTL);
        }
        Ok(channel)
    };
    tokio::pin!(quic, websocket);
    // Poll QUIC first. A definitive QUIC failure can start WebSocket immediately.
    tokio::select! {
        biased;
        result = &mut quic => return match result {
            Ok(channel) => Ok(channel),
            Err(quic_error) => websocket.await.map_err(|error| prefer_transport_error(quic_error, error)),
        },
        _ = tokio::time::sleep(QUIC_LEAD) => {}
    }
    tokio::select! {
        biased;
        result = &mut quic => match result {
            Ok(channel) => Ok(channel),
            Err(quic_error) => websocket.await.map_err(|error| prefer_transport_error(quic_error, error)),
        },
        result = &mut websocket => match result {
            Ok(channel) => Ok(channel),
            Err(error) => quic.await.map_err(|quic_error| prefer_transport_error(quic_error, error)),
        },
    }
}

fn prefer_transport_error(quic: Error, websocket: Error) -> Error {
    if quic.can_retry() { websocket } else { quic }
}

/// Opens an authenticated relay link. Identity and transports also support callers
/// without a persistent control handle. Both participants must bind concurrently.
pub async fn relay_bind(
    info: &ServerInfo,
    token: &[u8],
    role: PeerRole,
    identity: &DeviceIdentity,
    transports: &Transports,
) -> Result<Box<dyn Link>> {
    relay_bind_using(info, token, role, identity, transports, None).await
}

async fn relay_bind_using(
    info: &ServerInfo,
    token: &[u8],
    role: PeerRole,
    identity: &DeviceIdentity,
    transports: &Transports,
    proxy: Option<&ProxyConfig>,
) -> Result<Box<dyn Link>> {
    if token.len() != 16 || !matches!(role, PeerRole::Controller | PeerRole::Device) {
        return Err(Error::Protocol("invalid relay binding"));
    }
    let mut channel = establish(info, identity, transports, proxy, true, None).await?;
    let result = tokio::time::timeout(Duration::from_secs(35), async {
        channel
            .send(Payload::RelayBind(RelayBind {
                token: token.to_vec(),
                role: role as i32,
            }))
            .await?;
        if !matches!(
            channel.receive().await?.payload,
            Some(Payload::RelayBound(_))
        ) {
            return Err(Error::Protocol("expected relay acknowledgement"));
        }
        channel.writer.shutdown().await?;
        if channel.reader.next().await.transpose()?.is_some() {
            return Err(Error::Protocol("unexpected relay bootstrap data"));
        }
        Ok(())
    })
    .await
    .map_err(|_| Error::Timeout)?;
    if let Err(error) = result {
        channel.link.close("relay binding failed");
        return Err(error);
    }
    // This is the sole remaining owner; no bootstrap stream is forwarded.
    Ok(Box::new(SharedLink(channel.link)))
}

struct SharedLink(Arc<dyn Link>);

#[async_trait::async_trait]
impl Link for SharedLink {
    async fn open_stream(
        &self,
    ) -> kd_transport::Result<(kd_transport::BoxSendStream, kd_transport::BoxRecvStream)> {
        self.0.open_stream().await
    }
    async fn accept_stream(
        &self,
    ) -> kd_transport::Result<(kd_transport::BoxSendStream, kd_transport::BoxRecvStream)> {
        self.0.accept_stream().await
    }
    fn max_datagram_size(&self) -> Option<usize> {
        self.0.max_datagram_size()
    }
    async fn send_datagram(&self, data: bytes::Bytes) -> kd_transport::Result<()> {
        self.0.send_datagram(data).await
    }
    async fn recv_datagram(&self) -> kd_transport::Result<bytes::Bytes> {
        self.0.recv_datagram().await
    }
    fn metrics(&self) -> kd_transport::LinkMetrics {
        self.0.metrics()
    }
    fn close(&self, reason: &str) {
        self.0.close(reason);
    }
    async fn closed(&self) {
        self.0.closed().await;
    }
}

#[allow(clippy::too_many_arguments)]
async fn actor(
    channel: &mut Channel,
    info: watch::Sender<ServerInfo>,
    identity: Arc<DeviceIdentity>,
    transports: Transports,
    proxy: Option<ProxyConfig>,
    mut commands: mpsc::Receiver<Command>,
    events: broadcast::Sender<Event>,
    registration: watch::Sender<Option<Registration>>,
    publish_status: impl Fn(ControlStatus, Option<&'static str>),
    reconnect: Arc<ReconnectTrigger>,
    active_session_ids: Arc<ActiveSessionIds>,
    failures: Arc<ConnectionFailures>,
) {
    let mut saved = None;
    loop {
        let mut unanswered = false;
        let mut error = match connected(
            channel,
            &mut commands,
            &events,
            &registration,
            &mut saved,
            &reconnect,
            &mut unanswered,
        )
        .await
        {
            Ok(()) => return,
            Err(error) => error,
        };
        tracing::info!(%error, "server control disconnected");
        channel.link.close("control reconnecting");
        publish_status(ControlStatus::Connecting { retry_at: None }, None);
        let _ = events.send(Event::Disconnected);
        let mut backoff = ReconnectBackoff::default();
        let retry = async {
            loop {
                let reason = error.registration_retry_reason();
                // Whoever asked for the check is waiting for the connection.
                if !std::mem::take(&mut unanswered) {
                    reconnect
                        .wait(
                            &mut backoff,
                            error.can_retry(),
                            error.wait_for_policy(),
                            |retry_at| {
                                let status = if retry_at.is_some() {
                                    ControlStatus::Connecting { retry_at }
                                } else {
                                    tracing::info!(%error, "automatic server reconnect stopped");
                                    ControlStatus::Error(Arc::new(error))
                                };
                                publish_status(status, reason);
                            },
                        )
                        .await;
                }
                publish_status(ControlStatus::Connecting { retry_at: None }, reason);
                tracing::debug!("retrying server control connection");
                let current = info.borrow().clone();
                match establish(
                    &current,
                    &identity,
                    &transports,
                    proxy.as_ref(),
                    false,
                    Some(&failures),
                )
                .await
                {
                    Ok(next) => {
                        *channel = next;
                        match restore(
                            channel,
                            saved.as_ref(),
                            &registration,
                            &events,
                            active_session_ids.clone(),
                        )
                        .await
                        {
                            Ok(()) => break,
                            Err(cause) => {
                                failures.report("registration", &cause);
                                channel.link.close("registration restore failed");
                                error = cause;
                            }
                        }
                    }
                    Err(cause) => {
                        error = cause;
                        if error.can_retry() {
                            match current.rediscover(proxy.as_ref()).await {
                                Ok(Some(next)) => {
                                    info.send_replace(next);
                                }
                                Err(cause) => {
                                    failures.discovery(&cause);
                                    if !cause.can_retry() {
                                        error = cause;
                                    }
                                }
                                Ok(None) => {}
                            }
                        }
                    }
                }
                tracing::debug!(%error, "server control reconnect failed");
            }
        };
        tokio::select! {
            () = retry => {},
            () = reject_disconnected(&mut commands) => return,
        }
        failures.clear();
        let kind = channel.link.metrics().kind;
        publish_status(ControlStatus::Connected(kind), None);
        tracing::info!(transport = ?kind, "server control reconnected");
        let _ = events.send(Event::Reconnected);
    }
}

async fn close_control(channel: &mut Channel) {
    // Both transports send a FIN on the control stream. The server closes the
    // link on EOF, which confirms it received the FIN before the runtime stops.
    let _ = tokio::time::timeout(CONTROL_CLOSE_TIMEOUT, async {
        channel.writer.shutdown().await?;
        channel.link.closed().await;
        Ok::<_, io::Error>(())
    })
    .await;
    channel.link.close("control handle closed");
}

async fn reject_disconnected(commands: &mut mpsc::Receiver<Command>) {
    while let Some(command) = commands.recv().await {
        let _ = command.reply.send(Err(Error::Disconnected));
    }
}

async fn restore(
    channel: &mut Channel,
    saved: Option<&Register>,
    registration: &watch::Sender<Option<Registration>>,
    events: &broadcast::Sender<Event>,
    active_session_ids: Arc<ActiveSessionIds>,
) -> Result<()> {
    let Some(saved) = saved else { return Ok(()) };
    tokio::time::timeout(CONTROL_REQUEST_TIMEOUT, async {
        let active_sessions = if saved.controller_only {
            None
        } else {
            collect_session_ids(active_session_ids).await?
        };
        send_registration(channel, saved, active_sessions).await?;
        loop {
            match channel.receive().await?.payload {
                Some(Payload::RegisterResult(result)) => {
                    let status = RegisterStatus::try_from(result.status)
                        .map_err(|_| Error::Protocol("unknown registration status"))?;
                    if status != RegisterStatus::Success {
                        return Err(Error::RegistrationRejected(status));
                    }
                    validate_id(&result.id)?;
                    if result.id != saved.id {
                        return Err(Error::Protocol("restored ID differs from requested ID"));
                    }
                    if let Some(candidate) = &result.observed_candidate {
                        validate_candidates(std::slice::from_ref(candidate))?;
                    }
                    registration.send_replace(Some(Registration {
                        id: result.id,
                        observed_candidate: result.observed_candidate,
                        controller_only: saved.controller_only,
                    }));
                    return Ok(());
                }
                Some(Payload::IncomingConnection(incoming)) => {
                    validate_invitation(&incoming)?;
                    let _ = events.send(Event::IncomingConnection(incoming));
                }
                Some(Payload::PolicyUpdate(policy)) => {
                    let _ = events.send(Event::PolicyUpdate(policy));
                }
                Some(Payload::TerminateSession(message)) => {
                    let _ = events.send(Event::TerminateSession(message));
                }
                _ => return Err(Error::Protocol("registration restore rejected")),
            }
        }
    })
    .await
    .map_err(|_| Error::Timeout)?
}

async fn collect_session_ids(source: Arc<ActiveSessionIds>) -> Result<Option<Vec<String>>> {
    Ok(tokio::task::spawn_blocking(move || {
        source
            .lock()
            .expect("session ID source poisoned")
            .as_ref()
            .map(|source| source())
    })
    .await
    .map_err(io::Error::other)?)
}

async fn send_registration(
    channel: &mut Channel,
    request: &Register,
    active_session_ids: Option<Vec<String>>,
) -> Result<()> {
    if let Some(active_session_ids) = active_session_ids {
        channel
            .send(Payload::RegistrationSessions(RegistrationSessions {
                active_session_ids,
            }))
            .await?;
    }
    channel.send(Payload::Register(request.clone())).await
}

async fn connected(
    channel: &mut Channel,
    commands: &mut mpsc::Receiver<Command>,
    events: &broadcast::Sender<Event>,
    registration: &watch::Sender<Option<Registration>>,
    saved: &mut Option<Register>,
    reconnect: &ReconnectTrigger,
    unanswered: &mut bool,
) -> Result<()> {
    let mut pending: Option<Pending> = None;
    let mut heartbeat =
        tokio::time::interval_at(Instant::now() + HEARTBEAT_INTERVAL, HEARTBEAT_INTERVAL);
    heartbeat.set_missed_tick_behavior(MissedTickBehavior::Delay);
    let mut last_received = Instant::now();
    let mut check_deadline = None;
    let check = reconnect.manual.notified();
    tokio::pin!(check);
    loop {
        check.as_mut().enable();
        let idle_deadline = check_deadline.unwrap_or(last_received + HEARTBEAT_TIMEOUT);
        let deadline = pending
            .as_ref()
            .map_or(idle_deadline, |p| p.deadline.min(idle_deadline));
        tokio::select! {
            bytes = channel.reader.next() => {
                let bytes = bytes.ok_or(Error::Disconnected)??;
                let message = channel.decode(&bytes)?;
                last_received = Instant::now();
                check_deadline = None;
                *unanswered = false;
                match message.payload {
                    Some(Payload::Heartbeat(_)) | None => {},
                    Some(Payload::IncomingConnection(incoming)) => {
                        validate_invitation(&incoming)?;
                        let _ = events.send(Event::IncomingConnection(incoming));
                    }
                    Some(Payload::PolicyUpdate(policy))=>{let _=events.send(Event::PolicyUpdate(policy));}
                    Some(Payload::TerminateSession(message))=>{let _=events.send(Event::TerminateSession(message));}
                    Some(Payload::SessionReport(_))|Some(Payload::DeviceClaim(_))=>{
                        let pending=pending.take().ok_or(Error::Protocol("unsolicited control acknowledgement"))?;
                        if !matches!(pending.command.payload,Payload::SessionReport(_)|Payload::DeviceClaim(_)){return Err(Error::Protocol("control acknowledgement out of order"))}
                        let _=pending.command.reply.send(Ok(Response::Acknowledged));
                    }
                    Some(Payload::RegisterResult(result)) => {
                        let pending = pending.take().ok_or(Error::Protocol("unsolicited registration response"))?;
                        let Payload::Register(mut request) = pending.command.payload else { return Err(Error::Protocol("registration response out of order")) };
                        let status = RegisterStatus::try_from(result.status).map_err(|_| Error::Protocol("unknown registration status"))?;
                        let response = if status == RegisterStatus::Success {
                            validate_id(&result.id)?;
                            if !request.id.is_empty() && request.id.to_ascii_lowercase() != result.id {
                                return Err(Error::Protocol("assigned ID differs from requested ID"));
                            }
                            if let Some(candidate) = &result.observed_candidate { validate_candidates(std::slice::from_ref(candidate))?; }
                            request.id.clone_from(&result.id);
                            let controller_only = request.controller_only;
                            *saved = Some(request);
                            registration.send_replace(Some(Registration { id: result.id.clone(), observed_candidate: result.observed_candidate, controller_only }));
                            Ok(Response::Registered(result.id))
                        } else { Err(Error::RegistrationRejected(status)) };
                        let _ = pending.command.reply.send(response);
                    }
                    Some(Payload::ConnectPlan(plan)) => {
                        validate_plan(&plan)?;
                        respond(&mut pending, Ok(Response::Plan(plan)))?;
                    }
                    Some(Payload::ConnectError(error)) => {
                        let code = ConnectErrorCode::try_from(error.code).map_err(|_| Error::Protocol("unknown connection status"))?;
                        respond(&mut pending, Err(Error::ConnectRejected(code)))?;
                    }
                    _ => return Err(Error::Protocol("unexpected control message")),
                }
            }
            command = commands.recv(), if pending.is_none() => {
                let Some(mut command) = command else { return Ok(()) };
                let deadline = Instant::now() + CONTROL_REQUEST_TIMEOUT;
                tokio::time::timeout_at(deadline.min(idle_deadline), async {
                    if let Payload::Register(request) = &command.payload {
                        send_registration(channel, request, command.active_sessions.take()).await
                    } else {
                        channel.send(command.payload.clone()).await
                    }
                }).await.map_err(|_| Error::Timeout)??;
                pending = Some(Pending { command, deadline });
            }
            _ = heartbeat.tick() => {
                tokio::time::timeout_at(deadline, channel.send(Payload::Heartbeat(Heartbeat {})))
                    .await.map_err(|_| Error::Timeout)??;
            }
            () = &mut check => {
                check.set(reconnect.manual.notified());
                check_deadline.get_or_insert_with(|| Instant::now() + CHECK_TIMEOUT);
                *unanswered = true;
                heartbeat.reset_immediately();
            }
            _ = tokio::time::sleep_until(deadline) => return Err(Error::Timeout),
            _ = channel.link.closed() => return Err(Error::Disconnected),
        }
    }
}

fn respond(pending: &mut Option<Pending>, response: Result<Response>) -> Result<()> {
    let pending = pending
        .take()
        .ok_or(Error::Protocol("unsolicited connection response"))?;
    if !matches!(pending.command.payload, Payload::ConnectRequest(_)) {
        return Err(Error::Protocol("connection response out of order"));
    }
    let _ = pending.command.reply.send(response);
    Ok(())
}

fn validate_id(id: &str) -> Result<()> {
    kd_proto::validate_device_id(id).map_err(|_| Error::Protocol("invalid assigned ID"))?;
    if id != id.to_ascii_lowercase() {
        return Err(Error::Protocol("assigned ID is not normalized"));
    }
    Ok(())
}

fn validate_key(key: &[u8]) -> Result<()> {
    PublicIdentity::from_bytes(
        key.try_into()
            .map_err(|_| Error::Protocol("invalid peer key length"))?,
    )?;
    Ok(())
}

fn validate_plan(plan: &ConnectPlan) -> Result<()> {
    if plan.token.len() != 16 {
        return Err(Error::Protocol("invalid token length"));
    }
    validate_key(&plan.device_public_key)?;
    validate_candidates(&plan.device_candidates)
}

fn validate_invitation(incoming: &IncomingConnection) -> Result<()> {
    if incoming.token.len() != 16 {
        return Err(Error::Protocol("invalid token length"));
    }
    validate_key(&incoming.controller_public_key)?;
    validate_candidates(&incoming.controller_candidates)
}

fn validate_candidates(candidates: &[AddressCandidate]) -> Result<()> {
    if candidates.len() > 256 {
        return Err(Error::Protocol("too many peer candidates"));
    }
    for candidate in candidates {
        let ip: std::net::IpAddr = candidate
            .address
            .parse()
            .map_err(|_| Error::Protocol("invalid candidate address"))?;
        if ip.is_unspecified() || ip.is_multicast() || !(1..=65535).contains(&candidate.port) {
            return Err(Error::Protocol("invalid candidate address"));
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use std::{
        cell::Cell,
        future::{pending, ready},
    };

    use super::*;

    async fn accept_control(endpoint: &QuicEndpoint, identity: &DeviceIdentity) -> Channel {
        use kd_crypto::ServerHandshake;
        use tokio_util::codec::LengthDelimitedCodec;

        let link = Arc::new(endpoint.accept().await.unwrap());
        let (mut writer, reader) = link.accept_stream().await.unwrap();
        let mut reader = LengthDelimitedCodec::builder()
            .max_frame_length(65535)
            .new_read(reader);
        let mut noise = ServerHandshake::responder(identity).unwrap();
        noise
            .read_message(&reader.next().await.unwrap().unwrap())
            .unwrap();
        crate::wire::write_frame(&mut writer, &noise.write_message(&[]).unwrap())
            .await
            .unwrap();
        Channel {
            link,
            noise: noise.finish().unwrap(),
            writer,
            reader,
        }
    }

    async fn acknowledge_registration(
        channel: &mut Channel,
        controller_only: bool,
        expected_session_ids: Option<&[&str]>,
    ) {
        if let Some(expected_session_ids) = expected_session_ids {
            let payload = channel.receive().await.unwrap().payload;
            let Some(Payload::RegistrationSessions(list)) = payload else {
                panic!("expected session list, got {payload:?}");
            };
            assert_eq!(list.active_session_ids.as_slice(), expected_session_ids);
        }
        assert!(matches!(channel.receive().await.unwrap().payload,
            Some(Payload::Register(request)) if request.controller_only == controller_only));
        channel
            .send(Payload::RegisterResult(kd_proto::v1::RegisterResult {
                status: RegisterStatus::Success as i32,
                id: "device-test".into(),
                observed_candidate: None,
            }))
            .await
            .unwrap();
    }

    #[tokio::test]
    async fn registration_sends_session_lists_only_for_devices_with_a_source() {
        use base64::{Engine, prelude::BASE64_STANDARD};

        let identity = DeviceIdentity::generate().unwrap();
        let endpoint = QuicEndpoint::bind(
            "127.0.0.1:0".parse().unwrap(),
            *identity.to_seed(),
            QuicOptions::default(),
        )
        .unwrap();
        let quic = endpoint.local_addr().unwrap().to_string();
        let key = identity.public_identity();
        let mut info: ServerInfo = serde_json::from_value(serde_json::json!({
            "version": kd_proto::PROTOCOL_VERSION,
            "server_key": BASE64_STANDARD.encode(key.as_bytes()),
            "quic": quic,
            "ws": "ws://127.0.0.1:1",
            "api": "http://127.0.0.1:1/api",
            "relay": {"quic": quic, "ws": "ws://127.0.0.1:1"},
            "controller_only": true,
        }))
        .unwrap();
        crate::ServerPin::Manual(key).verify(&mut info).unwrap();
        let first_close = Notify::new();
        let second_close = Notify::new();

        let server = async {
            let mut channel = accept_control(&endpoint, &identity).await;
            acknowledge_registration(&mut channel, false, Some(&[])).await;
            first_close.notified().await;
            channel.link.close("first reconnect");

            let mut channel = accept_control(&endpoint, &identity).await;
            acknowledge_registration(&mut channel, false, Some(&["live-session"])).await;
            second_close.notified().await;
            channel.link.close("second reconnect");

            let mut channel = accept_control(&endpoint, &identity).await;
            acknowledge_registration(&mut channel, false, Some(&[])).await;
            acknowledge_registration(&mut channel, true, None).await;
            assert!(channel.reader.next().await.is_none());
            channel.link.close("control stream ended");

            let mut channel = accept_control(&endpoint, &identity).await;
            acknowledge_registration(&mut channel, false, None).await;
            assert!(channel.reader.next().await.is_none());
            channel.link.close("control stream ended");
        };
        let client = async {
            let connect = || {
                let identity = Arc::new(DeviceIdentity::generate().unwrap());
                let mut transports = Transports::new(&identity).unwrap();
                transports.websocket = false;
                ControlConnection::connect(info.clone(), identity, transports)
            };
            let control = connect().await.unwrap();
            let ids = Arc::new(Mutex::new(Vec::new()));
            control.set_active_session_ids_source({
                let ids = ids.clone();
                move || ids.lock().unwrap().clone()
            });
            let mut events = control.events();
            control
                .register(None, "Controlled", Platform::Linux, vec![])
                .await
                .unwrap();

            *ids.lock().unwrap() = vec!["live-session".into()];
            first_close.notify_one();
            while !matches!(events.recv().await.unwrap(), Event::Reconnected) {}

            ids.lock().unwrap().clear();
            second_close.notify_one();
            while !matches!(events.recv().await.unwrap(), Event::Reconnected) {}

            *ids.lock().unwrap() = vec!["live-session".into()];
            control
                .register_controller(None, "Controller", Platform::Linux, vec![])
                .await
                .unwrap();
            control.disconnect();

            let without_source = connect().await.unwrap();
            without_source
                .register(None, "Controlled", Platform::Linux, vec![])
                .await
                .unwrap();
            without_source.disconnect();
        };
        tokio::time::timeout(Duration::from_secs(10), async {
            tokio::join!(server, client)
        })
        .await
        .unwrap();
    }

    #[tokio::test(start_paused = true)]
    async fn reconnect_waits_double_with_jitter_and_cap() {
        for _ in 0..32 {
            let mut backoff = ReconnectBackoff::default();
            for seconds in [1, 2, 4, 8, 16, 30, 30, 30] {
                let base = Duration::from_secs(seconds);
                let delay = backoff.next_attempt(false) - Instant::now();
                let maximum = base.mul_f64(1.2).min(MAX_RECONNECT_DELAY);
                assert!((base.mul_f64(0.8)..=maximum).contains(&delay));
            }
            let delay = ReconnectBackoff::default().next_attempt(true) - Instant::now();
            assert!((Duration::from_secs(24)..=MAX_RECONNECT_DELAY).contains(&delay));
        }
    }

    #[tokio::test(start_paused = true)]
    async fn reconnect_wakeups_only_apply_to_the_current_wait() {
        let trigger = ReconnectTrigger::default();
        let start = Instant::now();
        let mut backoff = ReconnectBackoff::default();
        trigger.reconnect_now();
        let wait = trigger.wait(&mut backoff, true, false, |_| ());
        tokio::pin!(wait);
        assert!(futures::poll!(wait.as_mut()).is_pending());
        trigger.reconnect_now();
        wait.await;
        assert_eq!(Instant::now(), start);

        let mut backoff = ReconnectBackoff::default();
        trigger
            .wait(&mut backoff, true, false, |_| trigger.network_changed())
            .await;
        assert_eq!(Instant::now(), start);

        let stopped = trigger.wait(&mut backoff, false, false, |_| ());
        tokio::pin!(stopped);
        assert!(futures::poll!(stopped.as_mut()).is_pending());
        trigger.network_changed();
        assert!(futures::poll!(stopped.as_mut()).is_pending());
        trigger.reconnect_now();
        stopped.await;
    }

    #[tokio::test(start_paused = true)]
    async fn flapping_addresses_only_accelerate_the_first_retry() {
        let trigger = ReconnectTrigger::default();
        let mut backoff = ReconnectBackoff::default();
        let start = Instant::now();
        trigger
            .wait(&mut backoff, true, false, |_| trigger.network_changed())
            .await;
        assert_eq!(Instant::now(), start);

        let attempts = async {
            for _ in 0..8 {
                let mut deadline = None;
                trigger
                    .wait(&mut backoff, true, false, |retry_at| deadline = retry_at)
                    .await;
                assert!(
                    Instant::now() >= deadline.unwrap(),
                    "a change skipped the retry wait"
                );
            }
        };
        let address_changes = async {
            loop {
                tokio::time::sleep(Duration::from_millis(250)).await;
                trigger.network_changed();
            }
        };
        tokio::select! {
            () = attempts => {},
            () = address_changes => unreachable!("address changes run until the test finishes"),
        }
    }

    #[tokio::test(start_paused = true)]
    async fn websocket_preferences_expire_and_can_be_cleared() {
        let destination = ("example.com:443".into(), [1; 32]);
        let quic = || ready(Ok(TransportKind::Quic));
        let websocket = || ready(Ok(TransportKind::WebSocket));
        assert_eq!(
            race_transports(destination.clone(), ready(Err(Error::Timeout)), websocket())
                .await
                .unwrap(),
            TransportKind::WebSocket
        );

        tokio::time::advance(Duration::from_secs(599)).await;
        assert_eq!(
            race_transports(destination.clone(), quic(), websocket())
                .await
                .unwrap(),
            TransportKind::WebSocket
        );

        tokio::time::advance(Duration::from_secs(1)).await;
        let quic_started = Cell::new(false);
        let started = Instant::now();
        let race = race_transports(
            destination.clone(),
            async {
                quic_started.set(true);
                pending().await
            },
            websocket(),
        );
        tokio::pin!(race);
        assert!(futures::poll!(&mut race).is_pending());
        assert!(quic_started.get());
        tokio::time::advance(Duration::from_millis(299)).await;
        assert!(futures::poll!(&mut race).is_pending());
        assert_eq!(race.await.unwrap(), TransportKind::WebSocket);
        assert!(started.elapsed() <= Duration::from_millis(301));
        assert_eq!(
            race_transports(destination.clone(), quic(), websocket())
                .await
                .unwrap(),
            TransportKind::WebSocket
        );

        let other = (destination.0.clone(), [2; 32]);
        let in_flight = race_transports(other.clone(), pending(), websocket());
        tokio::pin!(in_flight);
        assert!(futures::poll!(&mut in_flight).is_pending());
        clear_websocket_preferences();
        assert_eq!(in_flight.await.unwrap(), TransportKind::WebSocket);
        for destination in [destination, other] {
            assert_eq!(
                race_transports(destination, quic(), websocket())
                    .await
                    .unwrap(),
                TransportKind::Quic
            );
        }
    }
}
