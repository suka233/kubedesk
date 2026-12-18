//! Dedicated second-screen sessions and authenticated companion casts.

use std::{
    collections::HashMap,
    rc::Rc,
    sync::{Arc, Mutex},
    time::Duration,
};

use kd_capture::DisplayInfo;
use kd_proto::v1::{
    self as wire, CloseReason, Permission, SecondScreenCompanion, SecondScreenMessage,
    SecondScreenSetup, SecondScreenState, second_screen_message::Payload,
};
use kd_session::runtime::{
    HostResources, HostSession, MigrationStatus, SECOND_SCREEN_PERMISSIONS, SecondScreenChannel,
    SecondScreenHostControl, SessionEnd,
};
use serde::{Deserialize, Serialize};
use tokio::sync::{mpsc, watch};

use crate::{Error, Node, PeerInfo, RemoteSession, Result, cast, race};

pub use kd_proto::v1::{
    CastScreen as Screen, SecondScreenSide as Side, SecondScreenStatus as Status,
};
pub use kd_session::runtime::SecondScreenLease as Lease;

/// Highest virtual display rate that fits the reported refresh, with a 60 Hz fallback.
pub fn select_refresh_hz(refresh_hz: f64) -> u32 {
    [144, 120]
        .into_iter()
        .find(|&mode| f64::from(mode) <= refresh_hz)
        .unwrap_or(60)
}

mod native;
pub(crate) use native::Native;

pub(crate) type BackendRef = Rc<dyn Backend>;

/// Creates virtual displays on the desktop that supplies the session's capture and input.
#[async_trait::async_trait(?Send)]
pub trait Backend {
    /// Reports whether the platform can create a lease.
    fn availability(&self) -> Status;

    /// Allocates a display after authentication, with its actual capture geometry.
    async fn create(
        &self,
        screen: Screen,
        side: Side,
    ) -> std::result::Result<(Box<dyn Lease>, DisplayInfo), Status>;

    /// Creates a display owned by the specified logical session.
    async fn create_for(
        &self,
        _session_id: &str,
        screen: Screen,
        side: Side,
    ) -> std::result::Result<(Box<dyn Lease>, DisplayInfo), Status> {
        self.create(screen, side).await
    }
}

type ServiceBackend = Arc<dyn Backend + Send + Sync>;

#[async_trait::async_trait(?Send)]
impl Backend for ServiceBackend {
    fn availability(&self) -> Status {
        self.as_ref().availability()
    }

    async fn create(
        &self,
        screen: Screen,
        side: Side,
    ) -> std::result::Result<(Box<dyn Lease>, DisplayInfo), Status> {
        self.as_ref().create(screen, side).await
    }

    async fn create_for(
        &self,
        session_id: &str,
        screen: Screen,
        side: Side,
    ) -> std::result::Result<(Box<dyn Lease>, DisplayInfo), Status> {
        self.as_ref().create_for(session_id, screen, side).await
    }
}

/// Opens the Windows virtual-display helper in the specified console session.
#[cfg(all(windows, feature = "screen", feature = "input"))]
pub fn console_backend(session_id: u32) -> impl Backend {
    Native::console(session_id)
}

/// Optional desktop services supplied by the hosting application.
#[derive(Default)]
pub struct HostOptions {
    /// Overrides the platform's virtual display backend.
    pub backend: Option<Rc<dyn Backend>>,
    /// Picks the actual local display for an authenticated companion cast.
    pub physical_screen: Option<PhysicalScreenProvider>,
}

/// Second-screen failure for presentation at the application boundary.
pub fn status(error: &Error) -> Status {
    match error {
        Error::Session(kd_session::Error::SecondScreen(status)) => *status,
        Error::Session(kd_session::Error::Cast(wire::CastStatus::PolicyDenied)) => {
            Status::PolicyDenied
        }
        Error::Session(kd_session::Error::Cast(wire::CastStatus::Busy)) => Status::Busy,
        Error::Session(kd_session::Error::Cast(wire::CastStatus::Unsupported)) => {
            Status::Unsupported
        }
        Error::Session(kd_session::Error::Cast(wire::CastStatus::AppClosed)) => Status::AppClosed,
        _ => Status::Rejected,
    }
}

pub(crate) fn failure(status: Status) -> Error {
    kd_session::Error::SecondScreen(status).into()
}

/// Whether the local device is extending its desktop or presenting its peer's display.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Role {
    /// Owns the virtual monitor.
    Host,
    /// Shows the virtual monitor.
    Display,
}

/// Lifecycle of an authenticated, logical second-screen session.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Phase {
    /// Preparing capture and the viewing session.
    Connecting,
    /// The negotiated screen is available for viewing and input.
    Live,
    /// Waiting for a replacement path with the same authenticated peer.
    Reconnecting,
    /// Closed and released.
    Ended,
}

#[derive(Clone, Debug)]
struct Lifecycle {
    phase: Phase,
    reason: Option<String>,
}

/// Control and observation for one second screen.
#[derive(Clone)]
pub struct Session {
    /// Stable ID through path recovery.
    pub id: String,
    /// Authenticated device and presentation label.
    pub peer: PeerInfo,
    /// Local role.
    pub role: Role,
    /// Physical display ID selected for an authenticated companion window, when applicable.
    pub physical_display: Option<u32>,
    configuration: watch::Receiver<SecondScreenState>,
    lifecycle: watch::Receiver<Lifecycle>,
    stop: watch::Sender<bool>,
    side: Option<SecondScreenHostControl>,
    screen: Option<watch::Sender<Option<Screen>>>,
    node: std::sync::Weak<Node>,
}

impl Session {
    /// Returns the current state for a console application observing this session.
    pub fn summary(&self) -> Summary {
        let mode = *self.configuration().borrow();
        Summary {
            id: self.id.clone(),
            peer_id: self.peer.id.clone(),
            peer_name: self.peer.name.clone(),
            role: self.role,
            side: match mode.side() {
                Side::Left => "left",
                Side::Right => "right",
                Side::Top => "top",
                Side::Bottom => "bottom",
            }
            .into(),
            pixel_width: mode.pixel_width,
            pixel_height: mode.pixel_height,
            scale: mode.scale,
            refresh_hz: mode.refresh_hz,
            phase: self.phase(),
            end_reason: self.end_reason(),
            physical_display: self.physical_display,
        }
    }
    /// Last applied mode and placement on the host.
    pub fn configuration(&self) -> watch::Receiver<SecondScreenState> {
        self.configuration.clone()
    }

    /// Current phase.
    pub fn phase(&self) -> Phase {
        self.lifecycle.borrow().phase
    }

    /// Terminal reason if this session ended.
    pub fn end_reason(&self) -> Option<String> {
        self.lifecycle.borrow().reason.clone()
    }

    /// Waits for a lifecycle change, including closure.
    pub async fn changed(&mut self) -> bool {
        self.lifecycle.changed().await.is_ok()
    }

    /// Reports changed physical dimensions from the local display window.
    pub fn update_screen(&self, screen: Screen) -> Result<()> {
        kd_session::runtime::validate_cast_screen(&screen)
            .map_err(|_| failure(Status::Unsupported))?;
        let updates = self
            .screen
            .as_ref()
            .ok_or_else(|| failure(Status::Rejected))?;
        updates.send_if_modified(|current| {
            if *current == Some(screen) {
                return false;
            }
            *current = Some(screen);
            true
        });
        Ok(())
    }

    /// Changes the side of the host's primary monitor and remembers the new placement.
    pub async fn set_side(&self, side: Side) -> Result<()> {
        self.side
            .as_ref()
            .ok_or_else(|| failure(Status::Rejected))?
            .set_side(side)
            .await?;
        if let Some(node) = self.node.upgrade() {
            node.remember_second_screen(&self.peer, side, None)?;
        }
        Ok(())
    }

    /// Ends the logical session and waits for the host to release its display.
    pub async fn stop(&self) {
        self.stop.send_replace(true);
        self.wait_ended().await;
    }

    /// Waits for both transport shutdown and display cleanup.
    pub async fn wait_ended(&self) {
        let _ = self
            .lifecycle
            .clone()
            .wait_for(|state| state.phase == Phase::Ended)
            .await;
    }
}

/// State of a dedicated display shown by the desktop client.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Summary {
    /// Logical display session, retained across a network path change.
    pub id: String,
    /// Authenticated device identifier.
    pub peer_id: String,
    /// Display name of the other device.
    pub peer_name: String,
    /// Role of the local desktop.
    pub role: Role,
    /// Applied direction relative to the host's primary display.
    pub side: String,
    /// Capture width in physical pixels.
    pub pixel_width: u32,
    /// Capture height in physical pixels.
    pub pixel_height: u32,
    /// Applied virtual display refresh in Hz. Zero means the peer did not report it.
    #[serde(default)]
    pub refresh_hz: u32,
    /// Display scale reported by the host.
    pub scale: f64,
    /// Current connection or cleanup phase.
    pub phase: Phase,
    /// Final reason when playback or capture has ended.
    pub end_reason: Option<String>,
    /// Local physical monitor used for companion playback.
    pub physical_display: Option<u32>,
}

/// Companion receiver's chosen physical display and current mode.
#[derive(Clone, Copy)]
pub struct PhysicalScreen {
    /// Platform-local monitor identifier used to position the full-screen window.
    pub id: u32,
    /// Current mode of that same physical display.
    pub screen: Screen,
}

/// Supplies a physical display for a companion session without using its virtual primary.
pub type PhysicalScreenProvider = Rc<dyn Fn() -> Option<PhysicalScreen>>;

/// A companion cast authorized by the original authenticated remote-control session.
pub struct IncomingCompanion {
    /// Normal viewing session with dedicated second-screen controls.
    pub remote: RemoteSession,
}

struct Permit {
    parent_id: String,
    key: [u8; 32],
    expires: tokio::time::Instant,
    parent: SecondScreenChannel,
    physical: PhysicalScreen,
    side: Side,
}

impl Permit {
    fn valid(&self) -> bool {
        self.expires > tokio::time::Instant::now()
            && *self.parent.ended().borrow() == SessionEnd::Open
            && full_grants(&self.parent.permissions().borrow())
    }
}

#[derive(Default)]
pub(crate) struct Registry {
    pub(crate) sessions: watch::Sender<Vec<Session>>,
    incoming: Mutex<Option<mpsc::UnboundedSender<IncomingCompanion>>>,
    permits: Mutex<HashMap<[u8; 32], Permit>>,
    companions: Mutex<HashMap<String, Companion>>,
    service_backend: Mutex<Option<ServiceBackend>>,
}

#[derive(Clone, Copy, Default, Deserialize, Serialize)]
#[serde(default)]
pub(crate) struct Preference {
    side: i32,
    companion: bool,
}

impl Node {
    /// Checks the platform, policy and local setting for a second-screen host.
    pub fn second_screen_host_support(&self) -> Status {
        if !self.cast_policy().second_screen {
            return Status::PolicyDenied;
        }
        if let Some(backend) = self.second_screen_service_backend() {
            return backend.availability();
        }
        let status = Native::local(self).availability();
        if status != Status::Success {
            status
        } else if !self.stored_host_security().allow_remote_virtual_displays {
            Status::DisabledInSettings
        } else {
            Status::Success
        }
    }

    /// Uses an authenticated local service for the interactive application's display leases.
    pub fn set_second_screen_service_backend(&self, backend: Option<ServiceBackend>) {
        *self
            .second_screen
            .service_backend
            .lock()
            .expect("display backend poisoned") = backend;
    }

    pub(crate) fn second_screen_service_backend(&self) -> Option<ServiceBackend> {
        self.second_screen
            .service_backend
            .lock()
            .expect("display backend poisoned")
            .clone()
    }

    /// Tracks host and display sessions created by this device.
    pub fn second_screen_sessions(&self) -> watch::Receiver<Vec<Session>> {
        self.second_screen.sessions.subscribe()
    }

    /// Subscribes the interactive UI to authenticated incoming companion sessions.
    pub fn second_screen_companions(&self) -> mpsc::UnboundedReceiver<IncomingCompanion> {
        let (sender, receiver) = mpsc::unbounded_channel();
        *self
            .second_screen
            .incoming
            .lock()
            .expect("companion receiver poisoned") = Some(sender);
        receiver
    }

    pub(crate) fn has_second_screen_receiver(&self) -> bool {
        self.second_screen
            .incoming
            .lock()
            .expect("companion receiver poisoned")
            .as_ref()
            .is_some_and(|sender| !sender.is_closed())
    }

    pub(crate) fn can_receive_companion(&self) -> bool {
        self.has_second_screen_receiver()
            || self.near_service() && self.near_desktop_lifetime().is_some()
    }

    pub(crate) fn deliver_second_screen_companion(&self, remote: RemoteSession) -> Result<()> {
        self.second_screen
            .incoming
            .lock()
            .expect("companion receiver poisoned")
            .as_ref()
            .ok_or(Error::Closed)?
            .send(IncomingCompanion { remote })
            .map_err(|_| Error::Closed)
    }

    /// Returns the switch attached to an authenticated outgoing remote session.
    pub fn second_screen_companion(&self, id: &str) -> Option<Companion> {
        self.second_screen
            .companions
            .lock()
            .expect("companion registry poisoned")
            .get(id)
            .cloned()
    }

    pub(crate) fn register_second_screen_companion(&self, id: &str, companion: Companion) {
        let mut ended = companion.parent.ended();
        let id = id.to_owned();
        self.second_screen
            .companions
            .lock()
            .expect("companion registry poisoned")
            .insert(id.clone(), companion);
        let node = self.own.clone();
        tokio::task::spawn_local(async move {
            let _ = ended.wait_for(|end| *end != SessionEnd::Open).await;
            if let Some(node) = node.upgrade() {
                node.second_screen
                    .companions
                    .lock()
                    .expect("companion registry poisoned")
                    .remove(&id);
            }
        });
    }

    /// Reads the placement and companion preference saved for this authenticated device.
    pub fn second_screen_preference(&self, fingerprint: &str) -> (Side, bool) {
        let state = self.state.lock().expect("state poisoned");
        let preference = state
            .settings
            .second_screen
            .get(fingerprint)
            .copied()
            .unwrap_or_default();
        (
            Side::try_from(preference.side).unwrap_or_default(),
            preference.companion,
        )
    }

    pub(crate) fn remember_second_screen(
        &self,
        peer: &PeerInfo,
        side: Side,
        companion: Option<bool>,
    ) -> Result<()> {
        self.state.update(|settings| {
            let preference = settings
                .second_screen
                .entry(peer.fingerprint.clone())
                .or_default();
            preference.side = side as i32;
            if let Some(companion) = companion {
                preference.companion = companion;
            }
        })
    }
}

pub(crate) fn full_grants(grants: &[Permission]) -> bool {
    SECOND_SCREEN_PERMISSIONS
        .iter()
        .all(|grant| grants.contains(grant))
}

struct RunState {
    lifecycle: watch::Sender<Lifecycle>,
    stopped: watch::Receiver<bool>,
    node: Arc<Node>,
    id: String,
}

impl RunState {
    fn phase(&self, phase: Phase) {
        self.lifecycle.send_if_modified(|state| {
            if state.phase == phase {
                return false;
            }
            state.phase = phase;
            true
        });
    }

    fn finish(&self, reason: String) {
        self.lifecycle.send_replace(Lifecycle {
            phase: Phase::Ended,
            reason: Some(reason),
        });
    }
}

impl Drop for RunState {
    fn drop(&mut self) {
        if self.lifecycle.borrow().phase != Phase::Ended {
            self.finish("closed".into());
        }
        self.node
            .second_screen
            .sessions
            .send_modify(|sessions| sessions.retain(|session| session.id != self.id));
    }
}

fn peer_end_code(end: &SessionEnd) -> &'static str {
    if matches!(end, SessionEnd::Closed(CloseReason::Normal)) {
        "remote"
    } else {
        end.code()
    }
}

impl Registry {
    #[allow(clippy::too_many_arguments)]
    fn start(
        &self,
        node: Arc<Node>,
        id: String,
        peer: PeerInfo,
        configuration: watch::Receiver<SecondScreenState>,
        side: Option<SecondScreenHostControl>,
        screen: Option<watch::Sender<Option<Screen>>>,
        physical_display: Option<u32>,
    ) -> (Session, RunState) {
        let (lifecycle, lifecycle_changes) = watch::channel(Lifecycle {
            phase: Phase::Connecting,
            reason: None,
        });
        let (stop, stopped) = watch::channel(false);
        let session = Session {
            id: id.clone(),
            peer,
            role: if side.is_some() {
                Role::Host
            } else {
                Role::Display
            },
            physical_display,
            configuration,
            lifecycle: lifecycle_changes,
            stop,
            side,
            screen,
            node: Arc::downgrade(&node),
        };
        self.sessions
            .send_modify(|sessions| sessions.push(session.clone()));
        (
            session,
            RunState {
                lifecycle,
                stopped,
                node,
                id,
            },
        )
    }
}

pub(crate) struct StopOnDrop<'a>(pub(crate) &'a Session);

impl Drop for StopOnDrop<'_> {
    fn drop(&mut self) {
        self.0.stop.send_replace(true);
    }
}

async fn wait_stop(stopped: &mut watch::Receiver<bool>) {
    let _ = stopped.wait_for(|stop| *stop).await;
}

async fn changed_path(path: &mut Option<watch::Receiver<MigrationStatus>>) -> bool {
    if let Some(path) = path
        && path.changed().await.is_ok()
    {
        return path.borrow_and_update().connected;
    }
    std::future::pending().await
}

pub(crate) async fn reject_host(session: &kd_session::runtime::SecureSession, status: Status) {
    let result = wire::SessionMessage {
        payload: Some(wire::session_message::Payload::SecondScreen(
            SecondScreenMessage {
                payload: Some(Payload::State(SecondScreenState {
                    status: status as i32,
                    ..Default::default()
                })),
            },
        )),
    };
    let _ = tokio::time::timeout(
        Duration::from_secs(2),
        session.control_sender().send_wait(result),
    )
    .await;
    let _ = session.close(CloseReason::PermissionDenied).await;
}

pub(crate) struct StartHost {
    pub(crate) candidate: race::Candidate,
    pub(crate) id: String,
    pub(crate) server_id: crate::paths::ServerSessionId,
    pub(crate) resources: HostResources,
    pub(crate) backend: BackendRef,
    pub(crate) screen: Screen,
    pub(crate) side: Side,
    pub(crate) security: Option<watch::Receiver<crate::HostSecuritySettings>>,
    pub(crate) requires_cast_send: bool,
}

impl StartHost {
    pub(crate) async fn start(self, node: &Arc<Node>) -> Result<Session> {
        let Self {
            mut candidate,
            id,
            server_id,
            resources,
            backend,
            screen,
            side,
            mut security,
            requires_cast_send,
        } = self;
        let peer = PeerInfo::from(candidate.session.info());
        let ready = candidate.session.ready().ok_or(Error::Closed)?;
        let mut policy = node.cast_policy.subscribe();
        let remote_control = security.is_some();
        let allowed = move |policy: &crate::EffectiveHostPolicy| {
            policy.second_screen
                && (!requires_cast_send || policy.cast_send)
                && (!remote_control || full_grants(&policy.permissions))
        };
        let mut status = backend.availability();
        if !allowed(&policy.borrow()) {
            status = Status::PolicyDenied;
        } else if !full_grants(&ready.permissions) {
            status = Status::Rejected;
        } else if status == Status::Success
            && !security.as_ref().map_or_else(
                || {
                    node.second_screen_service_backend().is_some()
                        || node.stored_host_security().allow_remote_virtual_displays
                },
                |security| security.borrow().allow_remote_virtual_displays,
            )
        {
            status = Status::DisabledInSettings;
        }
        if status != Status::Success {
            reject_host(&candidate.session, status).await;
            return Err(failure(status));
        }
        candidate.session.start_keepalive().await;
        let channel = candidate
            .session
            .second_screen_channel()
            .ok_or(Error::Closed)?;
        let ended = channel.ended();
        let paths = crate::paths::start(
            node,
            &candidate.session,
            std::mem::take(&mut candidate.probes),
            candidate.mode,
            &id,
            server_id,
        )
        .await?;
        let mut path = candidate.session.migration_status();
        let created = tokio::select! {
            biased;
            _ = policy.wait_for(|policy| !allowed(policy)) => Err(Status::PolicyDenied),
            result = backend.create_for(&id, screen, side) => result,
            _ = parent_ended(&channel) => return Err(Error::Closed),
        };
        let (lease, display) = match created {
            Ok(created) => created,
            Err(status) => {
                reject_host(&candidate.session, status).await;
                return Err(failure(status));
            }
        };
        candidate
            .session
            .set_second_screen_cast_display(display.id.clone());
        node.remember_second_screen(&peer, side, None)?;
        let (host, handle, side_control) = HostSession::new_second_screen(
            candidate.session,
            resources,
            Box::new(cast::SenderDelegate),
            lease,
            screen,
            side,
            display,
        )?;
        let update_lease = node.session_lease()?;
        let (session, mut run) = node.second_screen.start(
            node.clone(),
            id,
            peer,
            side_control.state(),
            Some(side_control),
            None,
            None,
        );
        tokio::task::spawn_local(async move {
            let _paths = paths;
            let _update_lease = update_lease;
            let mut host = Box::pin(host.run());
            run.phase(Phase::Live);
            let mut policy_tick = tokio::time::interval(Duration::from_secs(1));
            let close_reason = loop {
                tokio::select! {
                    biased;
                    result = &mut host => {
                        if let Err(error) = result {
                            tracing::debug!(%error, "second screen host ended");
                        }
                        run.finish(peer_end_code(&ended.borrow()).into());
                        return;
                    }
                    _ = policy.wait_for(|policy| !allowed(policy)) => break CloseReason::EndedByPolicy,
                    _ = wait_stop(&mut run.stopped) => break CloseReason::Normal,
                    connected = changed_path(&mut path) =>
                        run.phase(if connected { Phase::Live } else { Phase::Reconnecting }),
                    _ = policy_tick.tick() => {
                        let enabled = match &mut security {
                            Some(security) => security.borrow_and_update().allow_remote_virtual_displays,
                            None => run.node.second_screen_service_backend().map_or_else(
                                || run.node.stored_host_security().allow_remote_virtual_displays,
                                |backend| backend.availability() == Status::Success,
                            ),
                        };
                        if !enabled {
                            break CloseReason::EndedByPolicy;
                        }
                    }
                }
            };
            let _ = handle.close(close_reason).await;
            let _ = host.await;
            run.finish(if close_reason == CloseReason::Normal {
                "local".into()
            } else {
                SessionEnd::Closed(close_reason).code().into()
            });
        });
        Ok(session)
    }
}

pub(crate) fn check_initial_state(state: SecondScreenState) -> Result<SecondScreenState> {
    if state.status() != Status::Success {
        return Err(failure(state.status()));
    }
    validate_state(state)
}

fn validate_state(state: SecondScreenState) -> Result<SecondScreenState> {
    if Side::try_from(state.side).is_err()
        || state.pixel_width == 0
        || state.pixel_height == 0
        || state.pixel_width > 32768
        || state.pixel_height > 32768
        || !state.scale.is_finite()
        || !(0.25..=16.0).contains(&state.scale)
        || state.refresh_hz > 144
    {
        return Err(failure(Status::Rejected));
    }
    Ok(state)
}

pub(crate) fn watch_display(
    node: Arc<Node>,
    remote: &RemoteSession,
    channel: SecondScreenChannel,
    initial: SecondScreenState,
    mut path: Option<watch::Receiver<MigrationStatus>>,
    physical_display: Option<u32>,
) -> Session {
    let (configuration, modes) = watch::channel(initial);
    let mut policy = node.cast_policy.subscribe();
    let (update, mut screen) = watch::channel(None);
    let viewer = remote.cast_viewer();
    let (session, mut run) = node.second_screen.start(
        node.clone(),
        remote.session_id().into(),
        remote.peer().clone(),
        modes,
        None,
        Some(update),
        physical_display,
    );
    tokio::task::spawn_local(async move {
        run.phase(Phase::Live);
        let game = viewer.game_mode_control();
        let mut refresh = if initial.refresh_hz == 0 {
            60
        } else {
            initial.refresh_hz
        };
        if game.status().supported {
            let _ = game.set(true, refresh).await;
        }
        let ending = loop {
            tokio::select! {
                end = viewer.ended() => break peer_end_code(&end).into(),
                _ = policy.wait_for(|policy| !policy.second_screen) => {
                    let _ = viewer.close(CloseReason::EndedByPolicy).await;
                    let _ = viewer.ended().await;
                    break "ended_by_policy".into();
                }
                _ = wait_stop(&mut run.stopped) => {
                    let _ = viewer.close(CloseReason::Normal).await;
                    let _ = viewer.ended().await;
                    break "local".into();
                }
                connected = changed_path(&mut path) =>
                    run.phase(if connected { Phase::Live } else { Phase::Reconnecting }),
                message = channel.recv() => match message {
                    Ok(SecondScreenMessage { payload: Some(Payload::State(state)) }) => {
                        if state.status() == Status::Success {
                            match validate_state(state) {
                                Ok(state) => {
                                    configuration.send_replace(state);
                                    if state.refresh_hz != 0 && state.refresh_hz != refresh {
                                        let game_status = game.status();
                                        if game_status.enabled && game_status.target_fps == refresh {
                                            let _ = game.set(true, state.refresh_hz).await;
                                        }
                                        refresh = state.refresh_hz;
                                    }
                                }
                                Err(_) => break "protocolError".into(),
                            }
                        }
                    }
                    Ok(_) => break "protocolError".into(),
                    Err(_) => break peer_end_code(&viewer.ended().await).into(),
                },
                changed = screen.changed() => {
                    if changed.is_err() { break "closed".into(); }
                    let updated = *screen.borrow_and_update();
                    if let Some(screen) = updated
                        && channel.send(SecondScreenMessage { payload: Some(Payload::Screen(screen)) }).await.is_err()
                    {
                        break peer_end_code(&viewer.ended().await).into();
                    }
                }
            }
        };
        let _ = viewer.close(CloseReason::Normal).await;
        run.finish(ending);
    });
    session
}

pub(crate) async fn parent_ended(parent: &SecondScreenChannel) {
    let mut ended = parent.ended();
    let mut permissions = parent.permissions();
    tokio::select! {
        _ = ended.wait_for(|end| *end != SessionEnd::Open) => {}
        _ = permissions.wait_for(|grants| !full_grants(grants)) => {}
    }
}

pub(crate) async fn optional_parent_ended(parent: Option<&SecondScreenChannel>) {
    if let Some(parent) = parent {
        parent_ended(parent).await;
    } else {
        std::future::pending::<()>().await;
    }
}

struct PermitOwner<'a> {
    node: &'a Node,
    id: String,
}

impl Drop for PermitOwner<'_> {
    fn drop(&mut self) {
        self.node
            .second_screen
            .permits
            .lock()
            .expect("companion permits poisoned")
            .retain(|_, permit| permit.parent_id != self.id);
    }
}

pub(crate) async fn receive_companion(
    node: &Node,
    channel: SecondScreenChannel,
    peer: PeerInfo,
    physical: PhysicalScreenProvider,
    id: String,
) {
    let owner = PermitOwner { node, id };
    loop {
        let message = channel.recv().await;
        let Ok(SecondScreenMessage {
            payload: Some(Payload::Companion(request)),
        }) = message
        else {
            return;
        };
        let status = match (
            request.token.as_slice().try_into(),
            Side::try_from(request.side),
        ) {
            (Ok(token), Ok(side))
                if node.cast_policy().second_screen
                    && node.can_receive_companion()
                    && full_grants(&channel.permissions().borrow()) =>
            {
                if let Some(physical) = physical() {
                    let mut permits = node
                        .second_screen
                        .permits
                        .lock()
                        .expect("companion permits poisoned");
                    permits.retain(|_, permit| permit.valid());
                    if permits.values().any(|permit| permit.key == peer.public_key) {
                        Status::Busy
                    } else {
                        permits.insert(
                            token,
                            Permit {
                                parent_id: owner.id.clone(),
                                key: peer.public_key,
                                expires: tokio::time::Instant::now() + Duration::from_secs(20),
                                parent: channel.clone(),
                                physical,
                                side,
                            },
                        );
                        Status::Success
                    }
                } else {
                    Status::Unsupported
                }
            }
            _ => Status::Rejected,
        };
        if channel
            .send(SecondScreenMessage {
                payload: Some(Payload::CompanionStatus(status as i32)),
            })
            .await
            .is_err()
        {
            return;
        }
    }
}

pub(crate) fn redeem_companion(
    node: &Node,
    setup: &SecondScreenSetup,
    peer: &PeerInfo,
) -> Option<(PhysicalScreen, SecondScreenChannel)> {
    let token: [u8; 32] = setup.parent_token.as_slice().try_into().ok()?;
    let mut permits = node
        .second_screen
        .permits
        .lock()
        .expect("companion permits poisoned");
    let permit = permits.get(&token)?;
    if permit.key != peer.public_key || permit.side as i32 != setup.side || !permit.valid() {
        return None;
    }
    permits
        .remove(&token)
        .map(|permit| (permit.physical, permit.parent))
}

pub(crate) async fn request_companion(parent: &SecondScreenChannel, side: Side) -> Result<Vec<u8>> {
    if !full_grants(&parent.permissions().borrow()) {
        return Err(failure(Status::Rejected));
    }
    let mut token = vec![0; 32];
    getrandom::getrandom(&mut token).map_err(|_| failure(Status::Rejected))?;
    parent
        .send(SecondScreenMessage {
            payload: Some(Payload::Companion(SecondScreenCompanion {
                token: token.clone(),
                side: side as i32,
            })),
        })
        .await?;
    let message = tokio::time::timeout(Duration::from_secs(10), parent.recv())
        .await
        .map_err(|_| kd_session::Error::Timeout)??;
    match message.payload {
        Some(Payload::CompanionStatus(status)) => {
            match Status::try_from(status).unwrap_or(Status::Rejected) {
                Status::Success => Ok(token),
                status => Err(failure(status)),
            }
        }
        _ => Err(failure(Status::Rejected)),
    }
}

/// Companion switch associated with an authenticated parent remote-control session.
#[derive(Clone)]
pub struct Companion {
    node: std::sync::Weak<Node>,
    peer: PeerInfo,
    parent: SecondScreenChannel,
    route: cast::Route,
    active: Arc<tokio::sync::Mutex<Option<Session>>>,
    enabled: watch::Sender<bool>,
}

impl Companion {
    pub(crate) fn new(
        node: Arc<Node>,
        peer: PeerInfo,
        parent: SecondScreenChannel,
        route: cast::Route,
    ) -> Self {
        Self {
            node: Arc::downgrade(&node),
            peer,
            parent,
            route,
            active: Default::default(),
            enabled: watch::channel(false).0,
        }
    }

    /// Reports whether the local system can extend its desktop onto this peer.
    pub fn available(&self) -> bool {
        full_grants(&self.parent.permissions().borrow())
            && *self.parent.ended().borrow() == SessionEnd::Open
            && self
                .node
                .upgrade()
                .is_some_and(|node| node.second_screen_host_support() == Status::Success)
    }

    /// Reports switch changes, including when the linked display ends.
    pub fn changes(&self) -> watch::Receiver<bool> {
        self.enabled.subscribe()
    }

    /// Starts an authorized companion cast, changes its placement or ends it.
    pub async fn set(&self, on: bool, side: Option<Side>) -> Result<()> {
        self.set_inner(on, side, None).await
    }

    /// Uses application-owned display and capture resources to start the companion.
    pub async fn set_with_sender(
        &self,
        on: bool,
        side: Option<Side>,
        sender: &cast::Sender,
    ) -> Result<()> {
        self.set_inner(on, side, Some(sender)).await
    }

    async fn set_inner(
        &self,
        on: bool,
        side: Option<Side>,
        sender: Option<&cast::Sender>,
    ) -> Result<()> {
        let node = self.node.upgrade().ok_or(Error::Closed)?;
        let mut active = self.active.lock().await;
        let (remembered, _) = node.second_screen_preference(&self.peer.fingerprint);
        let side = side.unwrap_or(remembered);
        if !on {
            node.remember_second_screen(&self.peer, side, Some(false))?;
            if let Some(session) = active.take() {
                session.stop().await;
            }
            self.enabled.send_replace(false);
            return Ok(());
        }
        if let Some(session) = active
            .as_ref()
            .filter(|session| session.phase() != Phase::Ended)
        {
            session.set_side(side).await?;
            return node.remember_second_screen(&self.peer, side, Some(true));
        }
        let native_sender;
        let sender = match sender {
            Some(sender) => sender,
            None => {
                let status = node.second_screen_host_support();
                if status != Status::Success {
                    return Err(failure(status));
                }
                native_sender = cast::Sender::new(&node)?;
                &native_sender
            }
        };
        let session = tokio::select! {
            session = async {
                let token = request_companion(&self.parent, side).await?;
                sender.start_second_screen_cast(self.route.clone(), Some(side), None, token, |_| {}).await
            } => session?,
            _ = parent_ended(&self.parent) => return Err(failure(Status::Rejected)),
        };
        if let Err(error) = node.remember_second_screen(&session.peer, side, Some(true)) {
            session.stop().await;
            return Err(error);
        }
        *active = Some(session.clone());
        self.enabled.send_replace(true);
        let companion = self.clone();
        tokio::task::spawn_local(async move {
            tokio::select! {
                _ = parent_ended(&companion.parent) => session.stop().await,
                _ = session.wait_ended() => {}
            }
            let mut active = companion.active.lock().await;
            if active
                .as_ref()
                .is_some_and(|current| current.id == session.id)
            {
                *active = None;
                companion.enabled.send_replace(false);
            }
        });
        Ok(())
    }

    pub(crate) fn restore_preference(&self) {
        let Some(node) = self.node.upgrade() else {
            return;
        };
        let (side, remembered) = node.second_screen_preference(&self.peer.fingerprint);
        if remembered && self.available() {
            let companion = self.clone();
            tokio::task::spawn_local(async move {
                if let Err(error) = companion.set(true, Some(side)).await {
                    tracing::debug!(%error, "could not restore the companion display");
                }
            });
        }
    }
}

pub(crate) fn physical_screen() -> Option<PhysicalScreen> {
    #[cfg(target_os = "macos")]
    {
        let (id, display) = kd_capture::macos_physical_display().ok()?;
        Some(PhysicalScreen {
            id,
            screen: Screen {
                pixel_width: display.width,
                pixel_height: display.height,
                scale: display.scale_factor,
                refresh_hz: kd_capture::macos_display_refresh_hz(id),
                platform: wire::Platform::Macos as i32,
                touch: false,
            },
        })
    }
    #[cfg(not(target_os = "macos"))]
    None
}

#[cfg(all(test, feature = "screen", feature = "input"))]
mod tests;
