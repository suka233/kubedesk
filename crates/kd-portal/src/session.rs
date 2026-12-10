use std::{
    collections::HashMap,
    io,
    os::fd::OwnedFd,
    path::{Path, PathBuf},
    sync::{Arc, LazyLock, OnceLock},
    time::Duration,
};

use ashpd::{
    desktop::{
        PersistMode, Session,
        remote_desktop::{Axis, DeviceType, KeyState, RemoteDesktop, SelectDevicesOptions},
        screencast::{CursorMode, Screencast, SelectSourcesOptions, SourceType, Stream},
    },
    zbus::{self, Connection},
};
use futures::StreamExt;
use tokio::{
    runtime::{Builder, Runtime},
    sync::{Mutex, oneshot, watch},
    task::AbortHandle,
    time::{Instant, sleep_until, timeout, timeout_at},
};

use crate::token::TokenStore;

const PROBE_TIMEOUT: Duration = Duration::from_secs(3);
const CALL_TIMEOUT: Duration = Duration::from_secs(3);
const RESTORE_TIMEOUT: Duration = Duration::from_secs(15);
const IDLE_TIMEOUT: Duration = Duration::from_secs(60);

/// Screen sharing and input interfaces advertised by the session bus.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Capabilities {
    /// Version of RemoteDesktop when it can supply both keyboard and pointer devices.
    pub remote_desktop_version: Option<u32>,
    /// Whether the compositor can provide cursor metadata for monitor streams.
    pub cursor_metadata: bool,
}

/// An authorized monitor and its compositor coordinates, when supplied.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Monitor {
    /// Stable within the session, and across restored sessions when the portal supplies an ID.
    pub id: String,
    /// PipeWire node ID, also used as the target for absolute pointer motion.
    pub node_id: u32,
    /// Origin in the compositor's coordinate space.
    pub position: Option<(i32, i32)>,
    /// Dimensions in the compositor's coordinate space.
    pub logical_size: Option<(u32, u32)>,
}

/// Errors from the desktop portal or its connection to the session bus.
#[derive(Debug, thiserror::Error)]
pub enum PortalError {
    #[error("Wayland monitor sharing is unavailable on the desktop portal")]
    Unavailable,
    #[error("Wayland screen sharing was denied or cancelled in the system dialog")]
    Denied,
    #[error(
        "the saved Wayland sharing authorization could not be restored. Reconnect to authorize sharing again"
    )]
    RestoreRejected,
    #[error("the Wayland desktop portal ended screen sharing")]
    Closed,
    #[error("the Wayland desktop portal only granted screen viewing")]
    ViewOnly,
    #[error("the Wayland desktop portal returned no usable monitor streams")]
    NoMonitors,
    #[error("the Wayland desktop portal timed out while {0}")]
    Timeout(&'static str),
    #[error("Wayland desktop portal: {0}")]
    Request(#[from] ashpd::Error),
    #[error("Wayland desktop portal session bus: {0}")]
    Bus(#[from] zbus::Error),
    #[error("Wayland desktop portal I/O: {0}")]
    Io(#[from] io::Error),
    #[error("the Wayland desktop portal worker stopped")]
    Worker,
}

type Result<T> = std::result::Result<T, PortalError>;

fn runtime() -> Result<&'static Runtime> {
    static RUNTIME: OnceLock<std::result::Result<Runtime, io::Error>> = OnceLock::new();
    RUNTIME
        .get_or_init(|| {
            Builder::new_multi_thread()
                .worker_threads(1)
                .thread_name("desktop-portal")
                .enable_all()
                .build()
        })
        .as_ref()
        .map_err(|error| io::Error::new(error.kind(), error.to_string()).into())
}

async fn on_worker<T: Send + 'static>(
    future: impl Future<Output = Result<T>> + Send + 'static,
) -> Result<T> {
    let task = runtime()?.spawn(future);
    let _abort = AbortOnDrop(task.abort_handle());
    task.await.map_err(|_| PortalError::Worker)?
}

struct AbortOnDrop(AbortHandle);
impl Drop for AbortOnDrop {
    fn drop(&mut self) {
        self.0.abort();
    }
}

/// Probes and caches portal availability without creating a session or prompting.
pub fn capabilities() -> Option<Capabilities> {
    static CAPABILITIES: OnceLock<Option<Capabilities>> = OnceLock::new();
    *CAPABILITIES.get_or_init(|| {
        futures::executor::block_on(on_worker(async {
            timeout(PROBE_TIMEOUT, async {
                let portals = Portals::connect().await?;
                Ok(Capabilities {
                    remote_desktop_version: portals.desktop.as_ref().map(RemoteDesktop::version),
                    cursor_metadata: portals
                        .cast
                        .available_cursor_modes()
                        .await
                        .is_ok_and(|modes| modes.contains(CursorMode::Metadata)),
                })
            })
            .await
            .map_err(|_| PortalError::Timeout("checking available interfaces"))?
        }))
        .inspect_err(|error| tracing::debug!(%error, "could not probe the desktop portal"))
        .ok()
    })
}

struct Portals {
    connection: Connection,
    cast: Screencast,
    desktop: Option<RemoteDesktop>,
}

impl Portals {
    async fn connect() -> Result<Self> {
        let connection = Connection::session().await?;
        let cast = Screencast::with_connection(connection.clone()).await?;
        if !cast
            .available_source_types()
            .await?
            .contains(SourceType::Monitor)
        {
            return Err(PortalError::Unavailable);
        }
        let desktop = match RemoteDesktop::with_connection(connection.clone()).await {
            Ok(desktop)
                if desktop.available_device_types().await.is_ok_and(|devices| {
                    devices.contains(DeviceType::Keyboard | DeviceType::Pointer)
                }) =>
            {
                Some(desktop)
            }
            _ => None,
        };
        Ok(Self {
            connection,
            cast,
            desktop,
        })
    }
}

// Each authorized session has its own bus connection. On cancellation this
// also withdraws outstanding requests whose handles ashpd has yet to return.
struct ConnectionGuard(Connection);
impl Drop for ConnectionGuard {
    fn drop(&mut self) {
        let connection = self.0.clone();
        if let Ok(runtime) = runtime() {
            runtime.spawn(async move {
                let _ = connection.close().await;
            });
        }
    }
}

enum Backend {
    Remote(RemoteDesktop, Session<RemoteDesktop>),
    Cast(Session<Screencast>),
}

impl Backend {
    async fn open_remote(&self, cast: &Screencast) -> Result<OwnedFd> {
        Ok(match self {
            Self::Remote(_, session) => {
                cast.open_pipe_wire_remote(session, Default::default())
                    .await?
            }
            Self::Cast(session) => {
                cast.open_pipe_wire_remote(session, Default::default())
                    .await?
            }
        })
    }

    async fn close(&self) -> std::result::Result<(), ashpd::Error> {
        match self {
            Self::Remote(_, session) => session.close().await,
            Self::Cast(session) => session.close().await,
        }
    }
}

#[derive(Clone, Copy)]
struct Usage {
    leases: usize,
    idle_since: Instant,
}

struct Active {
    backend: Arc<Backend>,
    cast: Arc<Screencast>,
    monitors: Vec<Monitor>,
    cursor_metadata: bool,
    input: bool,
    closed: watch::Receiver<bool>,
    usage: watch::Sender<Usage>,
    _monitor: AbortOnDrop,
    _connection: ConnectionGuard,
}

impl Active {
    fn lease(self: &Arc<Self>) -> PortalSession {
        self.usage.send_modify(|usage| usage.leases += 1);
        PortalSession(Arc::new(Lease {
            active: self.clone(),
        }))
    }
}

struct Lease {
    active: Arc<Active>,
}
impl Drop for Lease {
    fn drop(&mut self) {
        self.active.usage.send_modify(|usage| {
            usage.leases -= 1;
            if usage.leases == 0 {
                usage.idle_since = Instant::now();
            }
        });
    }
}

static SESSIONS: LazyLock<Mutex<HashMap<PathBuf, Arc<Active>>>> = LazyLock::new(Mutex::default);

/// Lease on an authorized portal session. Clones share the same lease.
#[derive(Clone)]
pub struct PortalSession(Arc<Lease>);

impl PortalSession {
    /// Maximum time to obtain authorization when starting without a restore token.
    pub const CONSENT_TIMEOUT: Duration = Duration::from_secs(60);

    /// Obtains or opens a session. Call only after approving the incoming connection.
    pub async fn acquire(data_dir: PathBuf) -> Result<Self> {
        on_worker(async move {
            let mut sessions = SESSIONS.lock().await;
            if let Some(active) = sessions
                .get(&data_dir)
                .filter(|active| !*active.closed.borrow())
            {
                return Ok(active.lease());
            }
            let active = Arc::new(open(&data_dir).await?);
            let lease = active.lease();
            sessions.insert(data_dir.clone(), active.clone());
            tokio::spawn(retire(data_dir, active));
            Ok(lease)
        })
        .await
    }

    /// Synchronous entry point for callers that construct native resources on a worker.
    pub fn acquire_blocking(data_dir: PathBuf) -> Result<Self> {
        futures::executor::block_on(Self::acquire(data_dir))
    }

    fn active(&self) -> &Arc<Active> {
        &self.0.active
    }

    /// Monitors shared by the local user for this session.
    pub fn monitors(&self) -> &[Monitor] {
        &self.active().monitors
    }

    /// Whether the cursor is supplied as PipeWire metadata.
    pub fn cursor_metadata(&self) -> bool {
        self.active().cursor_metadata
    }

    /// Whether the current session was granted both keyboard and pointer devices.
    pub fn has_input(&self) -> bool {
        self.active().input
    }

    /// Whether the system has ended screen sharing.
    pub fn is_closed(&self) -> bool {
        *self.active().closed.borrow()
    }

    /// Observes revocation even when no PipeWire stream is running.
    pub fn closed(&self) -> watch::Receiver<bool> {
        self.active().closed.clone()
    }

    /// Opens a restricted PipeWire connection for the nodes authorized in this session.
    pub fn open_pipewire(&self) -> Result<OwnedFd> {
        let active = self.active().clone();
        self.call(async move { active.backend.open_remote(&active.cast).await })
    }

    /// Delivers one ordered input event to the authorized desktop.
    pub fn notify(&self, event: InputEvent) -> Result<()> {
        if !self.has_input() {
            return Err(PortalError::ViewOnly);
        }
        let active = self.active().clone();
        self.call(async move { notify(&active.backend, event).await })
    }

    fn call<T: Send + 'static>(
        &self,
        future: impl Future<Output = Result<T>> + Send + 'static,
    ) -> Result<T> {
        if self.is_closed() {
            return Err(PortalError::Closed);
        }
        let mut closed = self.closed();
        futures::executor::block_on(on_worker(async move {
            tokio::select! {
                _ = wait_closed(&mut closed) => Err(PortalError::Closed),
                result = timeout(CALL_TIMEOUT, future) => result.map_err(|_| PortalError::Timeout("calling the desktop portal"))?,
            }
        }))
    }
}

async fn wait_closed(closed: &mut watch::Receiver<bool>) {
    let _ = closed.wait_for(|closed| *closed).await;
}

async fn retire(data_dir: PathBuf, active: Arc<Active>) {
    let mut usage = active.usage.subscribe();
    let mut closed = active.closed.clone();
    loop {
        let current = *usage.borrow_and_update();
        tokio::select! {
            _ = wait_closed(&mut closed) => break,
            _ = usage.changed() => continue,
            _ = sleep_until(current.idle_since + IDLE_TIMEOUT), if current.leases == 0 => {
                let mut sessions = SESSIONS.lock().await;
                let current = *usage.borrow();
                if current.leases != 0 || current.idle_since.elapsed() < IDLE_TIMEOUT {
                    continue;
                }
                if sessions.get(&data_dir).is_some_and(|session| Arc::ptr_eq(session, &active)) {
                    sessions.remove(&data_dir);
                }
                drop(sessions);
                let _ = timeout(CALL_TIMEOUT, active.backend.close()).await;
                return;
            }
        }
    }
    let mut sessions = SESSIONS.lock().await;
    if sessions
        .get(&data_dir)
        .is_some_and(|session| Arc::ptr_eq(session, &active))
    {
        sessions.remove(&data_dir);
    }
}

async fn open(data_dir: &Path) -> Result<Active> {
    let started = Instant::now();
    let portals = timeout_at(started + RESTORE_TIMEOUT, Portals::connect())
        .await
        .map_err(|_| PortalError::Timeout("connecting to the desktop portal"))??;
    let token_store = TokenStore::new(data_dir);
    let token = if portals
        .desktop
        .as_ref()
        .is_some_and(|desktop| desktop.version() >= 2)
    {
        token_store.take().map_err(|error| {
            if error.kind() == io::ErrorKind::InvalidData {
                PortalError::RestoreRejected
            } else {
                error.into()
            }
        })?
    } else {
        None
    };
    let (wait, operation) = authorization_wait(token.as_deref());
    timeout_at(
        started + wait,
        authorize(portals, token_store, token.as_deref()),
    )
    .await
    .map_err(|_| PortalError::Timeout(operation))?
}

fn authorization_wait(token: Option<&str>) -> (Duration, &'static str) {
    if token.is_some() {
        (RESTORE_TIMEOUT, "restoring screen sharing authorization")
    } else {
        (
            PortalSession::CONSENT_TIMEOUT,
            "waiting for screen sharing authorization",
        )
    }
}

async fn authorize(
    portals: Portals,
    token_store: TokenStore,
    token: Option<&str>,
) -> Result<Active> {
    let Portals {
        connection,
        cast,
        desktop,
    } = portals;
    let connection = ConnectionGuard(connection);
    let modes = cast
        .available_cursor_modes()
        .await
        .unwrap_or_else(|_| CursorMode::Hidden.into());
    let mode = if modes.contains(CursorMode::Metadata) {
        CursorMode::Metadata
    } else if modes.contains(CursorMode::Embedded) {
        CursorMode::Embedded
    } else {
        CursorMode::Hidden
    };
    let sources = SelectSourcesOptions::default()
        .set_sources(Some(SourceType::Monitor.into()))
        .set_multiple(true)
        .set_cursor_mode((cast.version() >= 2).then_some(mode));
    let backend = Arc::new(match desktop {
        Some(desktop) => {
            let session = desktop.create_session(Default::default()).await?;
            Backend::Remote(desktop, session)
        }
        None => Backend::Cast(cast.create_session(Default::default()).await?),
    });
    let cast = Arc::new(cast);
    let (closed_tx, closed) = watch::channel(false);
    let (ready, watched) = oneshot::channel();
    let monitor = tokio::spawn(watch_closed(
        cast.clone(),
        backend.clone(),
        ready,
        closed_tx,
    ));
    let monitor = AbortOnDrop(monitor.abort_handle());
    watched.await.map_err(|_| PortalError::Worker)??;

    let (monitors, input) = match &*backend {
        Backend::Remote(desktop, session) => {
            let devices = DeviceType::Keyboard | DeviceType::Pointer;
            let mut options = SelectDevicesOptions::default().set_devices(devices);
            let restored = token.is_some();
            if desktop.version() >= 2 {
                options = options
                    .set_persist_mode(PersistMode::ExplicitlyRevoked)
                    .set_restore_token(token);
            }
            desktop
                .select_devices(session, options)
                .await
                .and_then(|request| request.response())
                .map_err(|error| authorization_error(error, restored))?;
            cast.select_sources(session, sources)
                .await
                .and_then(|request| request.response())
                .map_err(|error| authorization_error(error, false))?;
            let grant = desktop
                .start(session, None, Default::default())
                .await
                .and_then(|request| request.response())
                .map_err(|error| authorization_error(error, restored))?;
            let monitors = monitors(grant.streams())?;
            if let Some(token) = grant.restore_token()
                && let Err(error) = token_store.write(token)
            {
                tracing::warn!(%error, "could not save Wayland sharing authorization");
            }
            (monitors, grant.devices().contains(devices))
        }
        Backend::Cast(session) => {
            cast.select_sources(session, sources)
                .await
                .and_then(|request| request.response())
                .map_err(|error| authorization_error(error, false))?;
            let grant = cast
                .start(session, None, Default::default())
                .await
                .and_then(|request| request.response())
                .map_err(|error| authorization_error(error, false))?;
            (monitors(grant.streams())?, false)
        }
    };
    if *closed.borrow() {
        return Err(PortalError::Closed);
    }
    let (usage, _) = watch::channel(Usage {
        leases: 0,
        idle_since: Instant::now(),
    });
    Ok(Active {
        backend,
        cast,
        monitors,
        cursor_metadata: mode == CursorMode::Metadata,
        input,
        closed,
        usage,
        _monitor: monitor,
        _connection: connection,
    })
}

async fn watch_closed(
    cast: Arc<Screencast>,
    backend: Arc<Backend>,
    ready: oneshot::Sender<Result<()>>,
    closed: watch::Sender<bool>,
) {
    async fn listen<T: ashpd::desktop::SessionPortal>(
        cast: &Screencast,
        session: &Session<T>,
        ready: oneshot::Sender<Result<()>>,
    ) {
        let streams = async {
            Ok::<_, PortalError>((
                session.receive_closed().await?,
                cast.receive_owner_changed().await?,
            ))
        }
        .await;
        match streams {
            Ok((signals, mut owner)) => {
                let _ = ready.send(Ok(()));
                futures::pin_mut!(signals);
                tokio::select! { _ = signals.next() => {}, _ = owner.next() => {} }
            }
            Err(error) => {
                let _ = ready.send(Err(error));
            }
        }
    }
    match &*backend {
        Backend::Remote(_, session) => listen(&cast, session, ready).await,
        Backend::Cast(session) => listen(&cast, session, ready).await,
    }
    closed.send_replace(true);
}

fn authorization_error(error: ashpd::Error, restored: bool) -> PortalError {
    use ashpd::{Error, PortalError as RequestError, desktop::ResponseError};
    match error {
        Error::Response(ResponseError::Cancelled)
        | Error::Portal(RequestError::Cancelled(_) | RequestError::NotAllowed(_)) => {
            PortalError::Denied
        }
        Error::Response(ResponseError::Other)
        | Error::Portal(RequestError::InvalidArgument(_) | RequestError::NotFound(_))
            if restored =>
        {
            PortalError::RestoreRejected
        }
        error => error.into(),
    }
}

fn monitors(streams: &[Stream]) -> Result<Vec<Monitor>> {
    if streams.is_empty() || streams.len() > 16 {
        return Err(PortalError::NoMonitors);
    }
    let mut monitors = Vec::<Monitor>::with_capacity(streams.len());
    for stream in streams {
        let node_id = stream.pipe_wire_node_id();
        if node_id == 0 || monitors.iter().any(|monitor| monitor.node_id == node_id) {
            return Err(PortalError::NoMonitors);
        }
        let id = stream
            .id()
            .filter(|id| !id.is_empty())
            .filter(|id| {
                streams
                    .iter()
                    .filter(|stream| stream.id() == Some(*id))
                    .count()
                    == 1
            })
            .map_or_else(
                || format!("portal-node:{node_id}"),
                |id| format!("portal:{id}"),
            );
        monitors.push(Monitor {
            id,
            node_id,
            position: stream.position(),
            logical_size: stream
                .size()
                .filter(|&(width, height)| width > 0 && height > 0)
                .map(|(width, height)| (width as u32, height as u32)),
        });
    }
    Ok(monitors)
}

/// Input notifications accepted by RemoteDesktop.
#[derive(Clone, Copy, Debug)]
pub enum InputEvent {
    /// Absolute position in the named stream's logical coordinate space.
    Motion { node: u32, x: f64, y: f64 },
    /// Button encoded as an evdev button code.
    Button { code: i32, down: bool },
    /// Physical key encoded as an evdev keycode.
    Keycode { code: i32, down: bool },
    /// Layout-independent XKB keysym.
    Keysym { symbol: i32, down: bool },
    /// Smooth scroll offsets and end-of-gesture flag.
    Axis { dx: f64, dy: f64, finish: bool },
    /// Discrete wheel steps on one axis.
    Steps { horizontal: bool, steps: i32 },
}

async fn notify(backend: &Backend, event: InputEvent) -> Result<()> {
    let Backend::Remote(desktop, session) = backend else {
        return Err(PortalError::ViewOnly);
    };
    let state = |down| {
        if down {
            KeyState::Pressed
        } else {
            KeyState::Released
        }
    };
    match event {
        InputEvent::Motion { node, x, y } => {
            desktop
                .notify_pointer_motion_absolute(session, node, x, y, Default::default())
                .await?
        }
        InputEvent::Button { code, down } => {
            desktop
                .notify_pointer_button(session, code, state(down), Default::default())
                .await?
        }
        InputEvent::Keycode { code, down } => {
            desktop
                .notify_keyboard_keycode(session, code, state(down), Default::default())
                .await?
        }
        InputEvent::Keysym { symbol, down } => {
            desktop
                .notify_keyboard_keysym(session, symbol, state(down), Default::default())
                .await?
        }
        InputEvent::Axis { dx, dy, finish } => {
            desktop
                .notify_pointer_axis(
                    session,
                    dx,
                    dy,
                    ashpd::desktop::remote_desktop::NotifyPointerAxisOptions::default()
                        .set_finish(finish),
                )
                .await?
        }
        InputEvent::Steps { horizontal, steps } => {
            let axis = if horizontal {
                Axis::Horizontal
            } else {
                Axis::Vertical
            };
            desktop
                .notify_pointer_axis_discrete(session, axis, steps, Default::default())
                .await?;
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use ashpd::{
        desktop::ResponseError,
        zvariant::{self, Value, serialized::Context},
    };

    #[test]
    fn parses_required_and_optional_stream_properties() {
        let reply = zvariant::to_bytes(
            Context::new_dbus(zvariant::LE, 0),
            &vec![
                (
                    18u32,
                    HashMap::from([
                        ("id", Value::from("monitor-a")),
                        ("position", Value::from((-1280i32, 0i32))),
                        ("size", Value::from((1280i32, 720i32))),
                    ]),
                ),
                (34u32, HashMap::from([("size", Value::from((0i32, -1i32)))])),
            ],
        )
        .unwrap();
        let (streams, _) = reply.deserialize::<Vec<Stream>>().unwrap();
        let parsed = monitors(&streams).unwrap();
        assert_eq!(
            parsed,
            [
                Monitor {
                    id: "portal:monitor-a".into(),
                    node_id: 18,
                    position: Some((-1280, 0)),
                    logical_size: Some((1280, 720))
                },
                Monitor {
                    id: "portal-node:34".into(),
                    node_id: 34,
                    position: None,
                    logical_size: None
                },
            ]
        );
        assert!(monitors(&[streams[0].clone(), streams[0].clone()]).is_err());
        assert!(monitors(&[]).is_err());
    }

    #[test]
    fn distinguishes_cancelled_requests_from_failed_restoration() {
        assert!(matches!(
            authorization_error(ashpd::Error::Response(ResponseError::Cancelled), true),
            PortalError::Denied
        ));
        assert!(matches!(
            authorization_error(ashpd::Error::Response(ResponseError::Other), true),
            PortalError::RestoreRejected
        ));
    }

    #[test]
    fn a_saved_token_shortens_authorization_after_reopening_the_data_directory() {
        let directory = tempfile::tempdir().unwrap();
        let first = TokenStore::new(directory.path());
        assert_eq!(
            authorization_wait(first.take().unwrap().as_deref()).0,
            Duration::from_secs(60)
        );
        first.write("first-grant").unwrap();

        let reopened = TokenStore::new(directory.path());
        let token = reopened.take().unwrap();
        assert_eq!(token.as_deref(), Some("first-grant"));
        assert_eq!(
            authorization_wait(token.as_deref()).0,
            Duration::from_secs(15)
        );
        assert_eq!(
            authorization_wait(reopened.take().unwrap().as_deref()).0,
            Duration::from_secs(60)
        );

        reopened.write("replacement-grant").unwrap();
        assert_eq!(
            TokenStore::new(directory.path()).take().unwrap().as_deref(),
            Some("replacement-grant")
        );
    }
}
