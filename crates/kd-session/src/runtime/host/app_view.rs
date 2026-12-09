use std::{
    collections::{BTreeMap, HashSet},
    rc::Weak,
    sync::{OnceLock, Weak as SyncWeak, atomic::AtomicBool},
};

use async_trait::async_trait;
use futures::future::LocalBoxFuture;
use kd_capture::{
    CaptureError, DesktopApplication, DesktopWindow, DisplayInfo, FrameReceiver, LogicalPoint,
};
use prost::Message;
use wire::{AppViewAction as Action, AppViewEndReason as Reason, AppViewStatus as Status};

use super::{
    match_window::valid_size,
    match_window_slot::{MatchWindowSlot, TakeoverAttempt},
    *,
};

type Outcome<T> = std::result::Result<T, Status>;

const MAX_APP_VIEWS: usize = 4;

mod activity;
mod caret;
#[cfg(all(target_os = "macos", feature = "files", feature = "clipboard"))]
mod file_drop;
pub(super) use caret::AppCaretUpdates;
pub use caret::{AppViewCaretRead, AppViewScreenCaret};
#[cfg(all(target_os = "macos", feature = "files", feature = "clipboard"))]
pub(super) use file_drop::AppFileDrops;
mod input;
mod keys;
mod windows;
pub(super) use activity::AppViewNotifications;
pub use activity::{AppViewActivityRead, AppViewActivitySnapshot, AppViewNotificationSample};
pub(super) use input::AppViewInput;
pub(super) use keys::Key;
use windows::SeamlessHost;

/// A remote application's virtual display in one controller's inventory.
#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
pub struct AppViewDisplay {
    /// Session-local display ID.
    pub id: u64,
    /// Stable application view ID, or zero on a single-app connection.
    #[serde(default)]
    pub app_view_id: u64,
    /// Width in physical pixels.
    pub width: u32,
    /// Height in physical pixels.
    pub height: u32,
    /// Whether the display uses a two-times backing scale.
    pub hi_dpi: bool,
    /// Name from the host application catalog.
    pub app_name: String,
    /// Whether the controller receives independent window streams.
    #[serde(default)]
    pub seamless: bool,
}

impl From<wire::AppViewDisplay> for AppViewDisplay {
    fn from(display: wire::AppViewDisplay) -> Self {
        Self {
            id: display.display_id,
            app_view_id: display.app_view_id,
            width: display.width,
            height: display.height,
            hi_dpi: display.hi_dpi,
            app_name: display.app_name,
            seamless: display.seamless,
        }
    }
}

impl From<AppViewDisplay> for wire::AppViewDisplay {
    fn from(display: AppViewDisplay) -> Self {
        Self {
            display_id: display.id,
            app_view_id: display.app_view_id,
            width: display.width,
            height: display.height,
            hi_dpi: display.hi_dpi,
            app_name: display.app_name,
            seamless: display.seamless,
        }
    }
}

/// OS identifiers for a filtered application capture.
pub struct AppViewTarget {
    /// Native display ID.
    pub display: u32,
    /// Process ID of the selected application.
    pub pid: u32,
    /// Launch identity used by the desktop backend to reject recycled PIDs.
    pub process_started: Option<u64>,
    /// Name from the host application catalog.
    pub app_name: String,
}

/// Keeps the app view reserved until desktop restoration and native display release complete.
pub struct AppViewReservation(Arc<MatchWindowReservation>);

impl AppViewReservation {
    /// Records the restoration outcome before dropping the reservation.
    pub fn mark_restored(&self, status: Status) {
        if status != Status::Success {
            self.0.mark_restored(wire::VirtualDisplayStatus::MoveFailed);
        }
    }
}

/// Owns an application display and its restorable window placements.
pub trait AppViewLease: Send {
    /// Identifies the application and its current native display.
    fn target(&self) -> AppViewTarget;
    /// Changes the mode or replaces the screen while preserving the saved placements.
    fn resize(&mut self, size: wire::MatchWindowSize) -> Outcome<()>;
    /// Signals when the original application process exits.
    fn exited(&self) -> watch::Receiver<bool>;
    /// Signals when the local recovery controls release this lease.
    fn restoration(&self) -> Option<watch::Receiver<bool>> {
        None
    }
    /// Whether restoration has already begun outside the session driver.
    fn restoring(&self) -> bool {
        false
    }
    /// Default shortcut setting for the selected application's bundle identifier.
    fn key_mapping_default(&self) -> bool {
        true
    }
    /// Window updates with geometry relative to the application display.
    fn window_changes(&self) -> Option<watch::Receiver<Vec<wire::AppViewWindow>>> {
        None
    }
    /// The selected application's icon in PNG format.
    fn icon_png(&self) -> Vec<u8> {
        Vec::new()
    }
    /// Makes a read-only notification and badge query for the selected process.
    fn activity_reader(&self) -> Option<AppViewActivityRead> {
        None
    }
    /// Takes a pending focused-text query for this lease. A forced query follows input or activation.
    fn caret_reader(&self, _force: bool) -> Option<AppViewCaretRead> {
        None
    }
    /// Applies a controller operation to a top-level window.
    fn operate_window(&mut self, _operation: wire::AppViewWindowOperation) -> Outcome<()> {
        Err(Status::Unsupported)
    }
    /// Restores the windows and releases the screen. Drop must also restore on cancellation.
    fn restore(&mut self) -> Outcome<()>;
}

/// App catalog, desktop operations and local panel notifications for a session.
#[async_trait(?Send)]
pub trait AppViewBackend {
    /// Current host settings, OS support and OS permissions.
    fn availability(&self) -> Status;
    /// Lists locally discovered applications with IDs scoped to this backend.
    async fn list(&self) -> Outcome<Vec<wire::WorkspaceApp>>;
    /// Checks that the requested ID was issued for this session.
    fn knows_app(&self, app_id: u64) -> bool;
    /// Opens the application display and moves the selected application's windows.
    async fn start(
        &self,
        app_id: u64,
        size: wire::MatchWindowSize,
        seamless: bool,
        reservation: AppViewReservation,
    ) -> Outcome<Box<dyn AppViewLease>>;
    /// Updates the local host panel after a change.
    fn changed(&self, display: Option<AppViewDisplay>);
    /// Visible desktop windows in front-to-back order, excluding this host's windows.
    fn desktop_windows(&self) -> kd_capture::Result<Vec<DesktopWindow>> {
        Err(CaptureError::Unsupported)
    }
    /// Desktop windows for the notice baseline, including windows currently hidden.
    fn initial_desktop_windows(&self) -> kd_capture::Result<Vec<DesktopWindow>> {
        self.desktop_windows()
    }
    /// Returns the native input hit owner at a global desktop point, if available.
    fn application_at_position(&self, _point: LogicalPoint) -> Option<DesktopApplication> {
        None
    }
    /// Returns the workspace's frontmost application.
    fn foreground(&self) -> Option<DesktopApplication> {
        None
    }
    /// Returns the owner of the system-wide keyboard focus, when available.
    fn keyboard_focus(&self) -> Option<DesktopApplication> {
        None
    }
    /// Makes a desktop application the recipient of keyboard input.
    fn activate(&self, _pid: u32) -> bool {
        false
    }
    /// Attempts to activate the target and present its main window before the deadline.
    fn activate_target(&self, target: &AppViewTarget, deadline: Instant) -> bool {
        Instant::now() < deadline && self.activate(target.pid)
    }
    /// Capture identifier of the display containing the largest part of this window.
    fn window_display(&self, _window: &DesktopWindow) -> Option<String> {
        None
    }
    /// Reads the window origin and size in desktop points after verifying its process.
    fn window_frame(
        &self,
        _target: &AppViewTarget,
        _id: u64,
    ) -> Option<(LogicalPoint, (f64, f64))> {
        None
    }
    /// Restores the window origin after a remote drag.
    fn restore_window_origin(&self, _target: &AppViewTarget, _id: u64, _origin: LogicalPoint) {}
    /// Whether AX identifies the hit as native title-bar chrome.
    fn native_drag(&self, _target: &AppViewTarget, _id: u64, _point: LogicalPoint) -> bool {
        false
    }
    /// Attempts to activate the app and raise the selected window before the deadline.
    fn raise_app_window(&self, target: &AppViewTarget, _id: u64, deadline: Instant) -> bool {
        self.activate_target(target, deadline)
    }
}

type PublishedAppViews = BTreeMap<(u64, u64), Rc<PublishedAppView>>;

/// The desktop reservation and published views shared by the host's participant roster.
#[derive(Clone, Default)]
pub(in crate::runtime) struct AppViewSlot {
    pub(super) reservation: MatchWindowSlot,
    lease: Rc<RefCell<SyncWeak<MatchWindowReservation>>>,
    current: Rc<RefCell<PublishedAppViews>>,
}

impl AppViewSlot {
    fn reserve(
        &self,
        owner: u64,
        takeover: Option<&TakeoverAttempt>,
    ) -> Outcome<AppViewReservation> {
        if self
            .reservation
            .owner()
            .is_some_and(|held| held.participant == owner)
            && let Some(lease) = self.lease.borrow().upgrade()
        {
            return Ok(AppViewReservation(lease));
        }
        let (lease, _) = self
            .reservation
            .reserve(owner, String::new(), takeover)
            .map_err(|_| Status::Occupied)?;
        let lease = Arc::new(lease);
        self.lease.replace(Arc::downgrade(&lease));
        Ok(AppViewReservation(lease))
    }

    fn clear(&self, owner: u64, id: u64) {
        self.current.borrow_mut().retain(|key, app| {
            if key.0 == owner && (id == 0 || key.1 == id) {
                app.pause();
                false
            } else {
                true
            }
        });
    }
}

pub(super) struct PublishedAppView {
    owner: u64,
    id: u64,
    scoped_id: u64,
    target: AppViewTarget,
    initial_system_windows: Arc<OnceLock<HashSet<(u32, u64)>>>,
    key_mapping_default: bool,
    key_mapping_enabled: Cell<bool>,
    pub(super) snapshot: DisplayInfo,
    paused: Cell<bool>,
    activity_allowed: Arc<AtomicBool>,
    stream: RefCell<Weak<AppViewStream>>,
    seamless: Option<SeamlessHost>,
}

impl PublishedAppView {
    fn live_info(&self, capturer: &dyn Capturer) -> kd_capture::Result<DisplayInfo> {
        let mut info = capturer.app_view_display_info(self.target.display)?;
        // A stale native ID must never route capture or input to a different screen.
        if info.id != self.snapshot.id {
            return Err(CaptureError::DisplayNotFound(self.snapshot.id.clone()));
        }
        info.name.clone_from(&self.target.app_name);
        Ok(info)
    }

    pub(super) fn info(&self, capturer: &dyn Capturer) -> kd_capture::Result<DisplayInfo> {
        if self.paused.get() {
            return Ok(self.snapshot.clone());
        }
        self.live_info(capturer)
    }

    fn pause(&self) {
        self.paused.set(true);
        self.stop_activity();
        if let Some(stream) = self.stream.take().upgrade() {
            stream.stop();
        }
        if let Some(seamless) = &self.seamless {
            seamless.pause();
        }
    }

    fn subscribe(&self, factory: &dyn Capturer) -> kd_capture::Result<Rc<AppViewStream>> {
        if self.paused.get() {
            return Err(CaptureError::DisplayNotFound(self.snapshot.id.clone()));
        }
        if let Some(stream) = self.stream.borrow().upgrade() {
            if !stream.frames.is_closed() {
                return Ok(stream);
            }
            stream.stop();
        }
        self.live_info(factory)?;
        let mut capturer = factory
            .independent_display_capturer()
            .ok_or(CaptureError::Unsupported)?;
        let frames = kd_capture::with_platform_context(|| {
            capturer.start_application_on_display(
                self.target.display,
                self.target.pid,
                CaptureOptions {
                    target_fps: 60,
                    ..Default::default()
                },
            )
        })?;
        let stream = Rc::new(AppViewStream {
            frames,
            capturer: RefCell::new(Some(capturer)),
        });
        self.stream.replace(Rc::downgrade(&stream));
        tracing::info!(
            display = self.target.display,
            pid = self.target.pid,
            "app view capture started"
        );
        Ok(stream)
    }
}

pub(super) struct AppViewStream {
    pub(super) frames: FrameReceiver,
    capturer: RefCell<Option<Box<dyn Capturer>>>,
}

impl AppViewStream {
    pub(super) fn stop(&self) {
        if let Some(mut capturer) = self.capturer.take() {
            if let Err(error) = kd_capture::with_platform_context(|| capturer.stop()) {
                tracing::warn!(%error, "could not stop app view capture");
            }
            tracing::info!("app view capture stopped");
        }
    }
}

impl Drop for AppViewStream {
    fn drop(&mut self) {
        self.stop();
    }
}

#[derive(Clone, Copy, Default, PartialEq, Eq)]
pub(super) struct AppViewAvailability {
    pub(super) status: Status,
    pub(super) occupant: Option<u64>,
}

pub(super) struct OwnedAppView {
    pub(super) id: u64,
    catalog_id: u64,
    pub(super) display: Option<AppViewDisplay>,
    pub(super) lease: Box<dyn AppViewLease>,
    prior: Vec<u64>,
    displaced: Option<u64>,
    initial_system_windows: Arc<OnceLock<HashSet<(u32, u64)>>>,
    key_mapping_override: Option<bool>,
    activity: activity::AppViewActivity,
}

#[derive(Clone, Copy)]
pub(super) struct AppViewEnd {
    status: Status,
    reason: Reason,
    by: Option<u64>,
}

impl AppViewEnd {
    pub(super) fn new(reason: Reason) -> Self {
        Self {
            status: Status::Success,
            reason,
            by: None,
        }
    }

    pub(super) fn failed(status: Status) -> Self {
        Self {
            status,
            ..Self::new(Reason::Failed)
        }
    }

    pub(super) fn takeover(by: u64) -> Self {
        Self {
            by: Some(by),
            ..Self::new(Reason::TakenOver)
        }
    }
}

pub(super) type AppViewExitSignals = (u64, watch::Receiver<bool>, Option<watch::Receiver<bool>>);

pub(super) struct AppViewOperation {
    request_id: u64,
    stop: Option<AppViewEnd>,
    pub(super) waiting_for_release: bool,
    work: LocalBoxFuture<'static, AppViewEffect>,
}

pub(super) struct Start {
    app_id: u64,
    size: wire::MatchWindowSize,
    prior: Vec<u64>,
    seamless: bool,
}

pub(super) enum AppViewEffect {
    Listed(Outcome<Vec<wire::WorkspaceApp>>),
    Released(Start, TakeoverAttempt, wire::VirtualDisplayStatus),
    Started(Outcome<OwnedAppView>, Option<TakeoverAttempt>),
    Resized(OwnedAppView, Outcome<()>),
    Window(OwnedAppView, wire::AppViewWindowOperation, Outcome<()>),
    Ended(u64, AppViewEnd, Vec<u64>, bool),
}

impl HostSession {
    /// Attaches the host's app-view provider to the authenticated session.
    pub fn with_app_view(mut self, backend: Box<dyn AppViewBackend>) -> Self {
        self.app_view_backend = Some(Rc::from(backend));
        self
    }

    pub(super) fn app_view_negotiated(&self) -> bool {
        let ready = self.session.ready().expect("authenticated");
        ready.negotiated.features.contains(&wire::Feature::AppView)
            && matches!(
                ready.peer_platform,
                wire::Platform::Macos | wire::Platform::Windows | wire::Platform::Linux
            )
    }

    pub(super) fn app_view_availability(&self, grants: &[Permission]) -> AppViewAvailability {
        let status = if !self.app_view_negotiated() {
            Status::Unspecified
        } else if !grants.contains(&Permission::View) {
            Status::ViewDenied
        } else if !grants.contains(&Permission::Input) {
            Status::InputDenied
        } else {
            self.app_view_backend
                .as_ref()
                .map_or(Status::Unsupported, |backend| backend.availability())
        };
        if matches!(status, Status::Success | Status::Occupied) {
            let member = self.collaboration();
            if let Some(occupant) = member
                .app_view_slot()
                .reservation
                .occupant(member.peer().id())
            {
                return AppViewAvailability {
                    status: Status::Occupied,
                    occupant: Some(occupant),
                };
            }
        }
        AppViewAvailability {
            status,
            occupant: None,
        }
    }

    pub(super) fn app_view_multi(&self) -> bool {
        let ready = self.session.ready().expect("authenticated");
        ready.negotiated.app_view_multi && !ready.recording_required
    }

    fn app_view_wire_id(&self, id: u64) -> u64 {
        if self.app_view_multi() { id } else { 0 }
    }

    pub(super) fn app_view_result_payload(&self, result: wire::AppViewResult) -> Payload {
        if self.app_view_multi() {
            Payload::AppViewMultiResult(result)
        } else {
            Payload::AppViewResult(result)
        }
    }

    pub(super) fn published_app_views(&self) -> Vec<Rc<PublishedAppView>> {
        if !self.app_view_negotiated() {
            return Vec::new();
        }
        let member = self.collaboration();
        let owner = member.peer().id();
        member
            .app_view_slot()
            .current
            .borrow()
            .values()
            .filter(|app| app.owner == owner || app.scoped_id == 0)
            .cloned()
            .collect()
    }

    fn owned_app_view(&self, id: u64) -> Option<Rc<PublishedAppView>> {
        let member = self.collaboration();
        member
            .app_view_slot()
            .current
            .borrow()
            .get(&(member.peer().id(), id))
            .cloned()
    }

    fn requested_app_view(&self, id: u64) -> Option<u64> {
        if self.app_view_multi() {
            self.app_views.contains_key(&id).then_some(id)
        } else {
            self.app_views.keys().next().copied()
        }
    }

    pub(super) fn app_view_for_display(&self, id: u64) -> Option<Rc<PublishedAppView>> {
        if self.displays.is_app_view_window(id) {
            return self.window_app_for_stream(id).map(|(app, _)| app);
        }
        self.published_app_views()
            .into_iter()
            .find(|app| self.displays.id(&app.snapshot.id) == Some(id))
    }

    pub(super) fn app_view_stream(&self, id: u64) -> kd_capture::Result<Rc<AppViewStream>> {
        if self.displays.is_app_view_window(id) {
            return self.window_stream(id);
        }
        let published = self
            .app_view_for_display(id)
            .filter(|app| app.scoped_id == 0 || app.seamless.is_none())
            .ok_or_else(|| CaptureError::DisplayNotFound(id.to_string()))?;
        published.subscribe(&*self.resources.capturer)
    }

    pub(super) fn app_view_paused(&self, id: u64) -> bool {
        self.displays.is_app_view(id)
            && self
                .app_view_for_display(id)
                .is_some_and(|published| published.paused.get())
    }

    pub(super) fn app_view_pointer(
        &self,
        mouse: &wire::MouseMove,
    ) -> Option<(LogicalPoint, kd_capture::Point)> {
        if self.displays.is_app_view_window(mouse.display_id) {
            return self.app_window_point(mouse);
        }
        let published = self.app_view_for_display(mouse.display_id)?;
        if published.paused.get() {
            return None;
        }
        let display = published.live_info(&*self.resources.capturer).ok()?;
        let local = kd_capture::Point {
            x: mouse.x.clamp(0, display.width.saturating_sub(1) as i32),
            y: mouse.y.clamp(0, display.height.saturating_sub(1) as i32),
        };
        Some((display.local_pixel_to_point(local), local))
    }

    pub(super) async fn app_view_request(
        &mut self,
        request: wire::AppViewRequest,
        grants: &[Permission],
        mut video: MatchWindowVideo<'_>,
    ) -> Result<()> {
        let id = request.request_id;
        let action = request.action();
        let target = self.requested_app_view(request.app_view_id);
        let available = self.app_view_availability(grants);
        let takeover = action == Action::TakeOver;
        let status = if action == Action::List {
            if !grants.contains(&Permission::View) {
                Status::ViewDenied
            } else if let Some(backend) = self.app_view_backend.clone() {
                self.run_app_view_job(
                    id,
                    async move { AppViewEffect::Listed(backend.list().await) },
                );
                return Ok(());
            } else {
                Status::Unsupported
            }
        } else if action != Action::End
            && available.status != Status::Success
            && !(takeover && available.occupant.is_some())
        {
            available.status
        } else if self.collaboration().peer().shared_action().is_err() {
            Status::ControlRequired
        } else if self.macos_locked() && action != Action::End {
            Status::CaptureFailed
        } else if action == Action::Window {
            return self
                .request_window_operation(id, target, request.window_operation)
                .await;
        } else if action == Action::End {
            if let Some(target) = target {
                self.begin_app_view_end(id, target, AppViewEnd::new(Reason::Requested), &mut video);
                return Ok(());
            }
            Status::NotActive
        } else {
            if !matches!(action, Action::Resize | Action::Start | Action::TakeOver) {
                Status::InvalidRequest
            } else if let Some(size) = request.size.filter(valid_size) {
                if action == Action::Resize {
                    if let Some(target) = target {
                        self.resize_app_view(id, target, size, &mut video);
                        return Ok(());
                    }
                    Status::NotActive
                } else if (!self.app_view_multi() && !self.app_views.is_empty())
                    || self
                        .app_views
                        .values()
                        .any(|view| view.catalog_id == request.app_id)
                {
                    Status::Occupied
                } else if self.app_views.len() == MAX_APP_VIEWS {
                    Status::LimitReached
                } else if !self
                    .app_view_backend
                    .as_ref()
                    .is_some_and(|backend| backend.knows_app(request.app_id))
                {
                    Status::AppNotFound
                } else if !self.match_window_multi_display() && self.matched_display.is_some() {
                    Status::WindowBusy
                } else {
                    #[cfg(feature = "workspace")]
                    if self
                        .workspace
                        .as_ref()
                        .is_some_and(|workspace| workspace.active() || workspace.selecting())
                    {
                        return self
                            .send_app_view_result(
                                id,
                                None,
                                AppViewEnd::failed(Status::WindowBusy),
                                None,
                                Vec::new(),
                                grants,
                            )
                            .await;
                    }
                    let start = Start {
                        app_id: request.app_id,
                        size,
                        prior: video.selection(),
                        seamless: request.seamless
                            && self
                                .session
                                .ready()
                                .expect("authenticated")
                                .negotiated
                                .app_view_windows
                            && !self
                                .session
                                .ready()
                                .expect("authenticated")
                                .recording_required,
                    };
                    match self.begin_app_view_start(id, start, takeover) {
                        Ok(()) => return Ok(()),
                        Err(status) => status,
                    }
                }
            } else {
                Status::InvalidSize
            }
        };
        self.send_app_view_result(
            id,
            target,
            AppViewEnd::new(Reason::Unspecified).with_status(status),
            None,
            Vec::new(),
            grants,
        )
        .await
    }

    fn begin_app_view_start(&mut self, id: u64, start: Start, takeover: bool) -> Outcome<()> {
        let member = self.collaboration();
        if takeover
            && self.app_views.is_empty()
            && let Some(attempt) = member
                .app_view_slot()
                .reservation
                .begin_takeover(member.peer().id())
                .map_err(|_| Status::Occupied)?
        {
            self.run_app_view_job(id, async move {
                let status = attempt.wait_for_release().await;
                AppViewEffect::Released(start, attempt, status)
            });
            self.app_view_operation
                .as_mut()
                .expect("pending takeover")
                .waiting_for_release = true;
            return Ok(());
        }
        self.start_app_view(id, start, None)
    }

    fn start_app_view(
        &mut self,
        id: u64,
        start: Start,
        takeover: Option<TakeoverAttempt>,
    ) -> Outcome<()> {
        let member = self.collaboration();
        let reservation = member
            .app_view_slot()
            .reserve(member.peer().id(), takeover.as_ref())?;
        self.next_app_view_id += 1;
        let view_id = self.next_app_view_id;
        let backend = self.app_view_backend.clone().ok_or(Status::Unsupported)?;
        let initial_system_windows = Arc::new(match backend.initial_desktop_windows() {
            Ok(windows) => OnceLock::from(input::system_window_ids(&windows)),
            Err(error) => {
                tracing::debug!(%error, "could not snapshot system windows at app view start");
                OnceLock::new()
            }
        });
        self.remember_app_view_foreground();
        if self.app_views.is_empty()
            && let Err(error) = self.release_input()
        {
            tracing::warn!(%error, "could not release input for app view");
        }
        self.run_app_view_job(id, async move {
            let lease = backend
                .start(start.app_id, start.size, start.seamless, reservation)
                .await;
            AppViewEffect::Started(
                lease.map(|lease| OwnedAppView {
                    id: view_id,
                    catalog_id: start.app_id,
                    display: None,
                    lease,
                    prior: start.prior,
                    displaced: None,
                    initial_system_windows,
                    key_mapping_override: None,
                    activity: activity::AppViewActivity::new(start.app_id),
                }),
                takeover,
            )
        });
        Ok(())
    }

    fn resize_app_view(
        &mut self,
        id: u64,
        target: u64,
        size: wire::MatchWindowSize,
        video: &mut MatchWindowVideo<'_>,
    ) {
        let mut active = self.app_views.remove(&target).expect("active app view");
        self.pause_app_view(target, video);
        let selected = video.selection();
        self.run_app_view_job(id, async move {
            let work = tokio::task::spawn_blocking(move || {
                let status = active.lease.resize(size);
                AppViewEffect::Resized(active, status)
            })
            .await;
            work.unwrap_or_else(|_| {
                AppViewEffect::Ended(
                    target,
                    AppViewEnd::failed(Status::MoveFailed),
                    selected,
                    true,
                )
            })
        });
    }

    fn pause_app_view(&mut self, target: u64, video: &mut MatchWindowVideo<'_>) {
        if let Some(published) = self.owned_app_view(target) {
            if self.app_view_has_focus(&published) {
                self.observe_window_drag(true);
                if let Err(error) = self.release_input() {
                    tracing::warn!(%error, "could not release input for app view");
                }
            }
            published.pause();
        }
        for capture in video.capture.iter_mut().chain(video.concurrent.iter_mut()) {
            if self
                .app_view_for_display(capture.id)
                .is_some_and(|app| app.id == target)
            {
                // Keep the subscription while native work is in progress.
                capture.ended = true;
            }
        }
    }

    pub(super) fn end_app_view(&mut self, end: AppViewEnd, mut video: MatchWindowVideo<'_>) {
        self.app_view_end_all = Some(end);
        if let Some(operation) = &mut self.app_view_operation {
            operation.stop.get_or_insert(end);
        } else {
            self.continue_ending_apps(&mut video);
        }
    }

    pub(super) fn continue_ending_apps(&mut self, video: &mut MatchWindowVideo<'_>) -> bool {
        if let Some(end) = self.app_view_end_all
            && let Some(target) = self.app_views.keys().next().copied()
        {
            self.begin_app_view_end(0, target, end, video);
            return true;
        }
        self.app_view_end_all = None;
        false
    }

    pub(super) fn begin_app_view_end(
        &mut self,
        request_id: u64,
        target: u64,
        end: AppViewEnd,
        video: &mut MatchWindowVideo<'_>,
    ) {
        let Some(mut active) = self.app_views.remove(&target) else {
            return;
        };
        if active.lease.restoring() {
            self.clear_window_drag(target);
        }
        let mut removed = self
            .owned_app_view(target)
            .map_or_else(Vec::new, |app| self.window_stream_ids_for(&app));
        if let Some(display) = &active.display {
            removed.push(display.id);
        }
        self.pause_app_view(target, video);
        let mut selection = video.selection();
        let fallback =
            selection.iter().any(|id| removed.contains(id)) || end.status == Status::CaptureFailed;
        selection.retain(|id| !removed.contains(id));
        if video
            .capture
            .as_ref()
            .is_some_and(|capture| removed.contains(&capture.id))
        {
            *video.capture = None;
        }
        video
            .concurrent
            .retain(|capture| !removed.contains(&capture.id));
        video.outputs.retain(|id, _| !removed.contains(id));
        self.display_codecs.retain(|id, _| !removed.contains(id));
        if fallback {
            if selection.is_empty() {
                selection.extend(active.prior.iter().filter(|id| !removed.contains(id)));
            }
            if let Some(displaced) = active.displaced.filter(|id| !selection.contains(id))
                && selection
                    .iter()
                    .filter(|&&id| !self.displays.is_app_view_window(id))
                    .count()
                    < super::super::media::MAX_SUBSCRIBED_DISPLAYS
            {
                selection.push(displaced);
            }
        }
        self.run_app_view_job(request_id, async move {
            let status = tokio::task::spawn_blocking(move || active.lease.restore())
                .await
                .unwrap_or(Err(Status::MoveFailed))
                .err()
                .unwrap_or(end.status);
            AppViewEffect::Ended(target, end.with_status(status), selection, fallback)
        });
    }

    fn run_app_view_job(
        &mut self,
        request_id: u64,
        work: impl Future<Output = AppViewEffect> + 'static,
    ) {
        self.app_view_operation = Some(AppViewOperation {
            request_id,
            stop: None,
            waiting_for_release: false,
            work: Box::pin(work),
        });
    }

    pub(super) fn app_view_exit_signals(&self) -> Vec<AppViewExitSignals> {
        self.app_views
            .iter()
            .map(|(&id, app)| (id, app.lease.exited(), app.lease.restoration()))
            .collect()
    }

    pub(super) fn unavailable_app_display(&self) -> Option<u64> {
        self.app_views.keys().copied().find(|&id| {
            self.owned_app_view(id)
                .is_some_and(|app| app.info(&*self.resources.capturer).is_err())
        })
    }

    pub(super) async fn next_app_view_exit(signals: Vec<AppViewExitSignals>) -> (u64, AppViewEnd) {
        use futures::stream::{FuturesUnordered, StreamExt};
        let mut waits: FuturesUnordered<_> = signals.into_iter().map(|(id, mut exited, restored)| async move {
            tokio::select! {
                Ok(_) = exited.wait_for(|&done| done) => (id, AppViewEnd::new(Reason::AppExited)),
                () = async move {
                    if let Some(mut restored) = restored {
                        let _ = restored.wait_for(|&done| done).await;
                    } else {
                        std::future::pending::<()>().await;
                    }
                } => (id, AppViewEnd::new(Reason::HostEnded)),
                else => std::future::pending().await,
            }
        }).collect();
        if let Some(end) = waits.next().await {
            end
        } else {
            std::future::pending().await
        }
    }

    pub(super) async fn next_app_window_update(
        updates: Vec<watch::Receiver<Vec<wire::AppViewWindow>>>,
    ) {
        use futures::stream::{FuturesUnordered, StreamExt};
        let mut waits: FuturesUnordered<_> = updates
            .into_iter()
            .map(|mut windows| async move { windows.changed().await })
            .collect();
        while let Some(result) = waits.next().await {
            if result.is_ok() {
                return;
            }
        }
        std::future::pending::<()>().await;
    }

    pub(super) async fn next_app_view(
        operation: &mut Option<AppViewOperation>,
    ) -> (u64, Option<AppViewEnd>, AppViewEffect) {
        let Some(pending) = operation.as_mut() else {
            return std::future::pending().await;
        };
        let effect = pending.work.as_mut().await;
        let pending = operation.take().expect("pending app view operation");
        (pending.request_id, pending.stop, effect)
    }

    pub(super) async fn finish_app_view(
        &mut self,
        id: u64,
        cancelled: Option<AppViewEnd>,
        effect: AppViewEffect,
        grants: &[Permission],
        mut video: MatchWindowVideo<'_>,
    ) -> Result<()> {
        self.send_window_drags().await?;
        let (active, status, takeover) = match effect {
            AppViewEffect::Listed(result) => {
                let result = if grants.contains(&Permission::View) {
                    result
                } else {
                    Err(Status::ViewDenied)
                };
                let (status, apps) = match result {
                    Ok(apps) => (Status::Success, apps),
                    Err(status) => (status, Vec::new()),
                };
                return self
                    .send_app_view_result(
                        id,
                        None,
                        AppViewEnd::new(Reason::Unspecified).with_status(status),
                        None,
                        apps,
                        grants,
                    )
                    .await;
            }
            AppViewEffect::Released(start, attempt, released) => {
                let status = if let Some(end) = cancelled {
                    end.cancellation_status()
                } else if released != wire::VirtualDisplayStatus::Success {
                    Status::MoveFailed
                } else if self.collaboration().peer().shared_action().is_err() {
                    Status::ControlRequired
                } else {
                    self.app_view_availability(grants).status
                };
                let status = if status == Status::Success {
                    match self.start_app_view(id, start, Some(attempt)) {
                        Ok(()) => return Ok(()),
                        Err(status) => status,
                    }
                } else {
                    status
                };
                return self
                    .send_app_view_result(
                        id,
                        None,
                        AppViewEnd::new(Reason::Unspecified).with_status(status),
                        None,
                        Vec::new(),
                        grants,
                    )
                    .await;
            }
            AppViewEffect::Started(Ok(active), takeover) => (active, Ok(()), takeover),
            AppViewEffect::Started(Err(status), _) => {
                return self
                    .send_app_view_result(
                        id,
                        None,
                        AppViewEnd::new(Reason::Unspecified).with_status(status),
                        None,
                        Vec::new(),
                        grants,
                    )
                    .await;
            }
            AppViewEffect::Resized(active, status) => (active, status, None),
            AppViewEffect::Window(active, operation, status) => {
                let target = active.id;
                self.app_views.insert(target, active);
                if let Some(end) = cancelled {
                    self.begin_app_view_end(
                        id,
                        target,
                        end.with_status(end.cancellation_status()),
                        &mut video,
                    );
                    return Ok(());
                }
                self.refresh_app_windows(grants, &mut video).await?;
                let window = self.app_window_metadata(target, operation.window_id);
                return self
                    .send_window_result(
                        id,
                        Some(target),
                        status.err().unwrap_or(Status::Success),
                        window,
                        false,
                    )
                    .await;
            }
            AppViewEffect::Ended(target, end, mut selection, fallback) => {
                let previous = self.app_window_selections();
                self.clear_app_view(target);
                self.apply_window_budgets();
                self.refresh_display_inventory()?;
                self.restore_focus_after_app_view_end(grants);
                self.prune_app_window_streams(&mut video);
                selection.retain(|&id| self.displays.get(id).is_some());
                if grants.contains(&Permission::View) {
                    self.extend_app_window_selection(&previous, &mut selection);
                    if fallback
                        && selection.is_empty()
                        && let Some((id, _)) = self
                            .displays
                            .entries()
                            .iter()
                            .find(|(_, display)| display.is_primary)
                            .or_else(|| self.displays.entries().first())
                    {
                        selection.push(*id);
                    }
                    self.select_app_view_video(&selection, &mut video).await?;
                }
                tracing::info!(reason = ?end.reason, status = ?end.status, "app view ended");
                self.send_app_view_result(
                    id,
                    Some(target),
                    end,
                    Some(video.selection()),
                    Vec::new(),
                    grants,
                )
                .await?;
                if grants.contains(&Permission::View) {
                    self.publish_app_windows(None).await?;
                }
                return Ok(());
            }
        };
        let availability = self.app_view_availability(grants).status;
        let failure = status
            .err()
            .or_else(|| {
                self.collaboration()
                    .peer()
                    .shared_action()
                    .is_err()
                    .then_some(Status::ControlRequired)
            })
            .or((availability != Status::Success).then_some(availability));
        let exited = *active.lease.exited().borrow();
        let restoring = active.lease.restoring();
        let target = active.id;
        self.app_views.insert(target, active);
        let end = cancelled
            .or_else(|| restoring.then(|| AppViewEnd::new(Reason::HostEnded)))
            .or_else(|| exited.then(|| AppViewEnd::new(Reason::AppExited)))
            .or_else(|| failure.map(AppViewEnd::failed));
        if let Some(end) = end {
            self.begin_app_view_end(
                id,
                target,
                end.with_status(end.cancellation_status()),
                &mut video,
            );
        } else if let Err(error) = self.install_app_view(target, &mut video).await {
            tracing::warn!(%error, "could not install app view capture");
            let status = match error {
                Error::AppView(status) => status,
                Error::Capture(CaptureError::PermissionDenied) => Status::ScreenRecordingDenied,
                Error::Capture(CaptureError::DisplayNotFound(_)) => Status::CreationFailed,
                _ => Status::CaptureFailed,
            };
            self.begin_app_view_end(id, target, AppViewEnd::failed(status), &mut video);
        } else {
            self.report_app_view_to_host();
            self.collaboration()
                .peer()
                .announce(wire::SharedAction::AppView);
            self.send_app_view_result(
                id,
                Some(target),
                AppViewEnd::new(Reason::Unspecified),
                Some(video.selection()),
                Vec::new(),
                grants,
            )
            .await?;
            self.publish_app_windows(None).await?;
            if let Some(takeover) = takeover {
                takeover.complete();
            }
        }
        Ok(())
    }

    async fn install_app_view(
        &mut self,
        target_id: u64,
        video: &mut MatchWindowVideo<'_>,
    ) -> Result<()> {
        let state = self.app_views.get_mut(&target_id).expect("active app view");
        let target = state.lease.target();
        let mut snapshot = self
            .resources
            .capturer
            .app_view_display_info(target.display)?;
        snapshot.name.clone_from(&target.app_name);
        let old = state.display.as_ref().map(|display| display.id);
        if old.is_none()
            && let Ok(windows) = self
                .app_view_backend
                .as_deref()
                .expect("active app backend")
                .initial_desktop_windows()
        {
            // The display arrangement may reveal an old window during startup.
            let mut baseline = input::system_window_ids(&windows);
            if let Some(initial) = state.initial_system_windows.get() {
                baseline.extend(initial);
            }
            state.initial_system_windows = Arc::new(OnceLock::from(baseline));
        }
        let state = &self.app_views[&target_id];
        let previous = self.app_window_selections();
        let previous_app = self.owned_app_view(target_id);
        let seamless = state.lease.window_changes().map(|updates| {
            let icon = if old.is_none() {
                state.lease.icon_png()
            } else {
                Vec::new()
            };
            SeamlessHost::new(
                updates,
                icon,
                previous_app
                    .as_deref()
                    .and_then(|app| app.seamless.as_ref()),
            )
        });
        let key_mapping_default = state.lease.key_mapping_default();
        let enabled = state.key_mapping_override.unwrap_or(key_mapping_default);
        let member = self.collaboration();
        let scoped_id = self.app_view_wire_id(target_id);
        let owner = member.peer().id();
        let published = Rc::new(PublishedAppView {
            owner,
            id: target_id,
            scoped_id,
            key_mapping_default,
            key_mapping_enabled: Cell::new(enabled),
            target,
            initial_system_windows: state.initial_system_windows.clone(),
            snapshot,
            paused: Cell::new(false),
            activity_allowed: Arc::new(AtomicBool::new(true)),
            stream: RefCell::default(),
            seamless,
        });
        if let Some(windows) = &published.seamless {
            windows.refresh(&published.snapshot);
        }
        member
            .app_view_slot()
            .current
            .borrow_mut()
            .insert((owner, target_id), published.clone());
        self.apply_window_budgets();
        self.refresh_display_inventory()?;
        let id = self
            .displays
            .id(&published.snapshot.id)
            .ok_or(Error::AppView(Status::CreationFailed))?;
        let mut selection = video.selection();
        self.extend_app_window_selection(&previous, &mut selection);
        let single = !self.multi_display()
            || self
                .session
                .ready()
                .expect("authenticated")
                .recording_required;
        let state = self.app_views.get_mut(&target_id).expect("active app view");
        if let Some(old) = old {
            video.concurrent.retain(|capture| capture.id != old);
            if let Some(index) = selection.iter().position(|&id| id == old) {
                selection[index] = id;
            }
            if old != id {
                video.outputs.remove(&old);
                self.display_codecs.remove(&old);
            }
        } else if published.seamless.is_none() {
            if single {
                selection = vec![id];
            } else {
                if selection
                    .iter()
                    .filter(|&&id| !self.displays.is_app_view_window(id))
                    .count()
                    == super::super::media::MAX_SUBSCRIBED_DISPLAYS
                    && let Some(index) = selection
                        .iter()
                        .rposition(|&id| !self.displays.is_app_view(id))
                {
                    state.displaced = Some(selection.remove(index));
                }
                selection.push(id);
            }
        }
        state.display = Some(AppViewDisplay {
            id,
            app_view_id: scoped_id,
            width: published.snapshot.width,
            height: published.snapshot.height,
            hi_dpi: published.snapshot.scale_factor == 2.0,
            app_name: published.target.app_name.clone(),
            seamless: published.seamless.is_some(),
        });
        selection.retain(|id| self.displays.get(*id).is_some());
        self.prune_app_window_streams(video);
        self.app_view_ready(old, id, &published);
        self.select_app_view_video(&selection, video).await?;
        if selection.contains(&id) && !video.selection().contains(&id) {
            return Err(Error::AppView(Status::CaptureFailed));
        }
        tracing::info!(
            display_id = id,
            width = published.snapshot.width,
            height = published.snapshot.height,
            "app view display ready"
        );
        Ok(())
    }

    async fn select_app_view_video(
        &mut self,
        selection: &[u64],
        video: &mut MatchWindowVideo<'_>,
    ) -> Result<()> {
        if video.capture.take().is_some() {
            self.resources.capturer.stop()?;
        }
        if self.multi_display() {
            self.subscribe_displays(
                selection,
                video.concurrent,
                video.outputs,
                &video.congestion.sample(),
            )
            .await?;
        } else if let Some(&id) = selection.first() {
            *video.capture = Some(
                self.select_display(id, video.outputs, video.congestion)
                    .await?,
            );
        }
        Ok(())
    }

    fn report_app_view_to_host(&self) {
        if let Some(backend) = &self.app_view_backend {
            backend.changed(
                self.app_views
                    .values()
                    .find_map(|view| view.display.clone()),
            );
        }
    }

    fn clear_app_view(&self, id: u64) {
        if let Some(member) = &self.collaboration {
            let owner = member.peer().id();
            member.app_view_slot().clear(owner, id);
            self.app_view_input.borrow_mut().forget_app(owner, id);
        }
        self.report_app_view_to_host();
    }

    pub(super) async fn restore_app_view(&mut self) {
        self.stop_app_view_activity();
        if self
            .app_view_operation
            .as_ref()
            .is_some_and(|operation| operation.waiting_for_release)
        {
            self.app_view_operation = None;
        }
        if self.app_view_operation.is_some() {
            let (_, _, effect) = Self::next_app_view(&mut self.app_view_operation).await;
            match effect {
                AppViewEffect::Started(Ok(active), _)
                | AppViewEffect::Resized(active, _)
                | AppViewEffect::Window(active, _, _) => {
                    self.app_views.insert(active.id, active);
                }
                _ => {}
            }
        }
        let apps = std::mem::take(&mut self.app_views);
        self.clear_app_view(0);
        if !apps.is_empty() {
            let _ = tokio::task::spawn_blocking(move || {
                for (_, mut active) in apps {
                    let _ = active.lease.restore();
                }
            })
            .await;
        }
    }

    pub(super) fn drop_app_view(&mut self) {
        if !self.app_views.is_empty() || self.app_view_operation.is_some() {
            let apps = std::mem::take(&mut self.app_views);
            self.clear_app_view(0);
            self.app_view_operation.take();
            drop(apps);
        }
    }

    async fn send_app_view_result(
        &self,
        request_id: u64,
        target: Option<u64>,
        end: AppViewEnd,
        selection: Option<Vec<u64>>,
        apps: Vec<wire::WorkspaceApp>,
        grants: &[Permission],
    ) -> Result<()> {
        let state = if self.app_view_multi() {
            target.and_then(|id| self.app_views.get(&id))
        } else {
            self.app_views.values().next()
        };
        if selection.is_some() && has_display_access(grants) {
            self.session
                .control_sender()
                .send(message(Payload::DisplayList(self.display_list(grants))))
                .await?;
        }
        let mut payload = wire::AppViewResult {
            request_id,
            status: end.status as i32,
            apps,
            display: state
                .and_then(|active| active.display.clone())
                .map(Into::into),
            app_view_id: self.app_view_wire_id(target.unwrap_or_default()),
            subscription: selection.map(|display_ids| wire::SubscribeDisplays { display_ids }),
            occupant_participant_id: (end.status == Status::Occupied)
                .then(|| self.app_view_availability(grants).occupant)
                .flatten(),
            taken_over_by_participant_id: end.by,
            end_reason: end.reason as i32,
            key_mapping: state.and_then(|view| self.app_view_key_mapping(view.id)),
            ..Default::default()
        };
        if payload.encoded_len() > kd_proto::MAX_MESSAGE_SIZE - 128 {
            // The catalog is still usable when only its icon payload exceeds the control limit.
            for app in &mut payload.apps {
                app.icon_png.clear();
            }
            if payload.encoded_len() > kd_proto::MAX_MESSAGE_SIZE - 128 {
                payload.apps.clear();
                payload.status = Status::CreationFailed as i32;
            }
        }
        self.session
            .control_sender()
            .send(message(self.app_view_result_payload(payload)))
            .await
    }
}

impl AppViewEnd {
    fn with_status(self, status: Status) -> Self {
        Self { status, ..self }
    }

    fn cancellation_status(self) -> Status {
        if self.status == Status::Success {
            Status::NotActive
        } else {
            self.status
        }
    }
}
