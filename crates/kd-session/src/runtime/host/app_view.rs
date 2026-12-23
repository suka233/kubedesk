use std::{
    collections::{BTreeMap, HashSet},
    rc::Weak,
    sync::{OnceLock, Weak as SyncWeak, atomic::AtomicBool},
};

use async_trait::async_trait;
use futures::future::LocalBoxFuture;
use kd_capture::{
    CaptureError, DesktopApplication, DesktopWindow, DisplayCaptureFactory, DisplayInfo,
    LogicalPoint,
};
use prost::Message;
use tokio::sync::oneshot;
use wire::{AppViewAction as Action, AppViewEndReason as Reason, AppViewStatus as Status};

use super::{
    match_window::valid_size,
    match_window_slot::{MatchWindowSlot, TakeoverAttempt},
    *,
};

type Outcome<T> = std::result::Result<T, Status>;

const MAX_APP_VIEWS: usize = 4;
pub(crate) const MAX_APP_WINDOW_CHOICES: usize = 256;

/// Which native windows an application view may bring onto its stage.
pub enum AppViewStartWindows {
    /// The peer uses the original whole-application behavior.
    WholeApplication,
    /// The application's frontmost window, or its first window after launch.
    Frontmost,
    /// The given windows of this application.
    Existing(Vec<u64>),
    /// A window created by the application's New Window command.
    New,
}

impl AppViewStartWindows {
    fn explicit(selection: wire::AppViewWindowSelection) -> Outcome<Self> {
        let ids = selection.window_ids;
        match (selection.new_window, ids.is_empty()) {
            (true, true) => Ok(Self::New),
            (false, false)
                if ids.len() <= MAX_APP_WINDOW_CHOICES
                    && unique_window_ids(ids.iter().copied()) =>
            {
                Ok(Self::Existing(ids))
            }
            _ => Err(Status::InvalidRequest),
        }
    }
}

pub(crate) fn unique_window_ids(mut ids: impl Iterator<Item = u64>) -> bool {
    let mut seen = HashSet::new();
    ids.all(|id| id != 0 && seen.insert(id))
}

pub(super) fn capture_failure_status(error: &CaptureError) -> Status {
    match error {
        CaptureError::PermissionDenied => Status::ScreenRecordingDenied,
        CaptureError::DisplayNotFound(_) => Status::CreationFailed,
        _ => Status::CaptureFailed,
    }
}

mod activity;
mod capture;
mod caret;
pub(super) use capture::AppViewStream;
use capture::{CaptureTiming, StreamSlot, Target, wait_stopped};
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
    /// Reports a stage size that could not be reached by an in-place growth operation.
    fn pending_stage_growth(&self) -> Option<wire::MatchWindowSize> {
        None
    }
    /// Replaces the stage after in-place growth failed.
    fn recover_stage_growth(&mut self, size: wire::MatchWindowSize) -> Outcome<()> {
        self.resize(size)
    }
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
    /// Other top-level windows and New Window availability for this view.
    fn window_catalog_changes(&self) -> Option<watch::Receiver<wire::AppViewWindowCatalog>> {
        None
    }
    /// Adds existing windows or creates a window in this view.
    fn open_windows(&mut self, _windows: AppViewStartWindows) -> Outcome<()> {
        Err(Status::Unsupported)
    }
    /// Marks validated remote input that can cause a new top-level window.
    fn remote_window_input(&self) {}
    /// Arms the desktop observer immediately before posting a validated button press.
    fn window_clicked(&self, _window_id: u64, _stage: &DisplayInfo, _injected_at: Instant) {}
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
    /// Asks the original application process to quit through its normal lifecycle.
    fn quit_application(&mut self) -> Outcome<()> {
        #[cfg(target_os = "macos")]
        {
            let target = self.target();
            let started = target.process_started.ok_or(Status::AppNotFound)?;
            kd_capture::with_platform_context(|| {
                use kd_a11y::workspace::{Process, quit};
                quit(
                    Process {
                        pid: target.pid,
                        started,
                    },
                    &[],
                )
                .map_err(|error| match error {
                    kd_a11y::Error::WindowNotFound => Status::AppNotFound,
                    kd_a11y::Error::PermissionDenied(_) => Status::AccessibilityDenied,
                    _ => Status::NotActive,
                })
            })
        }
        #[cfg(not(target_os = "macos"))]
        {
            Err(Status::Unsupported)
        }
    }
    /// Restores the windows and releases the screen. Drop must also restore on cancellation.
    fn restore(&mut self) -> Outcome<()>;
}

/// App catalog, desktop operations and local panel notifications for a session.
#[async_trait(?Send)]
pub trait AppViewBackend {
    /// Current host settings, OS support and OS permissions.
    fn availability(&self) -> Status;
    /// Checks availability without a synchronous wait when the backend requires native I/O.
    async fn availability_async(&self) -> Status {
        self.availability()
    }
    /// Lists locally discovered applications with IDs scoped to this backend.
    async fn list(&self) -> Outcome<Vec<wire::WorkspaceApp>>;
    /// Checks that the requested ID was issued for this session.
    fn knows_app(&self, app_id: u64) -> bool;
    /// Checks the catalog on its worker when it shares a native desktop resource.
    async fn knows_app_async(&self, app_id: u64) -> bool {
        self.knows_app(app_id)
    }
    /// Enumerates top-level windows of a catalog app without activating it.
    async fn list_windows(&self, _app_id: u64) -> Outcome<wire::AppViewWindowCatalog> {
        Err(Status::Unsupported)
    }
    /// Opens the application display and moves the selected application's windows.
    async fn start(
        &self,
        app_id: u64,
        size: wire::MatchWindowSize,
        seamless: bool,
        windows: AppViewStartWindows,
        stage_limit: Option<(u32, u32)>,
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
    /// Reads the window notice baseline while the application is being opened.
    async fn app_view_window_baseline(&self) -> kd_capture::Result<Vec<DesktopWindow>> {
        self.initial_desktop_windows()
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

    /// Names of the applications this participant has open.
    pub(in crate::runtime) fn app_names(&self, owner: u64) -> Vec<String> {
        self.current
            .borrow()
            .values()
            .filter(|app| app.owner == owner)
            .map(|app| crate::runtime::collaboration::display_name(&app.target.app_name))
            .collect()
    }

    fn clear(&self, owner: u64, id: u64) -> Vec<watch::Receiver<()>> {
        let mut stops = Vec::new();
        self.current.borrow_mut().retain(|key, app| {
            if key.0 == owner && (id == 0 || key.1 == id) {
                stops.extend(app.pause());
                false
            } else {
                true
            }
        });
        stops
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
    stream: RefCell<StreamSlot>,
    timing: CaptureTiming,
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

    fn pause(&self) -> Vec<watch::Receiver<()>> {
        self.paused.set(true);
        self.stop_activity();
        let mut stops: Vec<_> = self.stream.borrow().stop().into_iter().collect();
        if let Some(seamless) = &self.seamless {
            stops.extend(seamless.pause());
        }
        stops
    }

    fn subscribe(&self, factory: &dyn Capturer) -> kd_capture::Result<Rc<AppViewStream>> {
        if self.paused.get() {
            return Err(CaptureError::DisplayNotFound(self.snapshot.id.clone()));
        }
        let mut slot = self.stream.borrow_mut();
        if let Some(stream) = slot.active() {
            return Ok(stream);
        }
        let stream = AppViewStream::start(
            factory
                .app_view_capture_factory()
                .ok_or(CaptureError::Unsupported)?,
            Target::Application {
                display: self.target.display,
                pid: self.target.pid,
                id: Some(self.snapshot.id.clone()),
            },
            CaptureOptions {
                target_fps: 60,
                ..Default::default()
            },
            self.timing,
            slot.stop(),
        );
        slot.set(&stream);
        Ok(stream)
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
    window_catalog: Option<watch::Receiver<wire::AppViewWindowCatalog>>,
    prior: Vec<u64>,
    initial_system_windows: Arc<OnceLock<HashSet<(u32, u64)>>>,
    key_mapping_override: Option<bool>,
    activity: activity::AppViewActivity,
    timing: CaptureTiming,
    startup_stopped: Option<watch::Receiver<()>>,
    stage_limit: Option<(u32, u32)>,
}

impl OwnedAppView {
    async fn prepare_capture(
        &mut self,
        factory: Option<DisplayCaptureFactory>,
        cancelled: oneshot::Receiver<()>,
    ) -> (Option<Rc<AppViewStream>>, Outcome<()>) {
        if self.lease.window_changes().is_some() {
            return (None, Ok(()));
        }
        let Some(factory) = factory else {
            return (None, Err(Status::CaptureFailed));
        };
        let target = self.lease.target();
        let stream = AppViewStream::start(
            factory,
            Target::Application {
                display: target.display,
                pid: target.pid,
                id: None,
            },
            CaptureOptions {
                target_fps: 60,
                ..Default::default()
            },
            self.timing,
            None,
        );
        self.startup_stopped = Some(stream.stopped());
        let signals = vec![(self.id, self.lease.exited(), self.lease.restoration())];
        let result = tokio::select! {
            _ = cancelled => return (None, Ok(())),
            _ = HostSession::next_app_view_exit(signals) => return (None, Ok(())),
            result = stream.prepared() => result,
        };
        let status = result.map_err(|error| capture_failure_status(&error));
        (Some(stream), status)
    }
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
    startup_cancel: Option<oneshot::Sender<()>>,
    work: LocalBoxFuture<'static, AppViewEffect>,
}

pub(super) struct Start {
    app_id: u64,
    size: wire::MatchWindowSize,
    prior: Vec<u64>,
    seamless: bool,
    use_stage: bool,
    windows: AppViewStartWindows,
    requested: Instant,
}

pub(super) enum AppViewEffect {
    Listed(Outcome<Vec<wire::WorkspaceApp>>),
    WindowsListed(Outcome<wire::AppViewWindowCatalog>),
    WindowsOpened(OwnedAppView, Outcome<()>),
    Released(Start, TakeoverAttempt, wire::VirtualDisplayStatus),
    Started(
        Outcome<OwnedAppView>,
        Option<TakeoverAttempt>,
        Option<Rc<AppViewStream>>,
        Outcome<()>,
    ),
    Resized(OwnedAppView, Outcome<()>, Option<Rc<AppViewStream>>),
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
            && (ready.negotiated.app_view_single_display
                || matches!(
                    ready.peer_platform,
                    wire::Platform::Macos | wire::Platform::Windows | wire::Platform::Linux
                ))
    }

    pub(super) async fn app_view_availability(&self, grants: &[Permission]) -> AppViewAvailability {
        let status = if !self.app_view_negotiated() {
            Status::Unspecified
        } else if !grants.contains(&Permission::View) {
            Status::ViewDenied
        } else if !grants.contains(&Permission::Input) {
            Status::InputDenied
        } else if let Some(backend) = &self.app_view_backend {
            backend.availability_async().await
        } else {
            Status::Unsupported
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

    fn app_view_window_choice(&self) -> bool {
        self.session
            .ready()
            .expect("authenticated")
            .negotiated
            .app_view_window_choice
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

    pub(super) fn app_view_for_encode_failure(&self, display_id: u64) -> Option<(u64, bool)> {
        let app = self.app_view_for_display(display_id)?;
        if app.owner != self.collaboration().peer().id() {
            return None;
        }
        let active = self.app_views.get(&app.id)?;
        Some((active.id, active.lease.restoring()))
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
        window_id: u64,
    ) -> Option<(LogicalPoint, kd_capture::Point, DisplayInfo)> {
        if self.displays.is_app_view_window(mouse.display_id) {
            return self.app_window_point(mouse, window_id);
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
        Some((display.local_pixel_to_point(local), local, display))
    }

    pub(super) async fn app_view_request(
        &mut self,
        request: wire::AppViewRequest,
        requested: Instant,
        grants: &[Permission],
        mut video: MatchWindowVideo<'_>,
    ) -> Result<()> {
        let id = request.request_id;
        let action = request.action();
        let target = self.requested_app_view(request.app_view_id);
        let available = self.app_view_availability(grants).await;
        let takeover = action == Action::TakeOver;
        let list_windows = action == Action::ListWindows;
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
        } else if (matches!(action, Action::ListWindows | Action::OpenWindows)
            || request.window_selection.is_some())
            && !self.app_view_window_choice()
        {
            Status::Unsupported
        } else if action != Action::End
            && available.status != Status::Success
            && !((takeover || list_windows) && available.occupant.is_some())
        {
            available.status
        } else if self.collaboration().peer().shared_action().is_err() {
            Status::ControlRequired
        } else if self.macos_locked() && action != Action::End {
            Status::CaptureFailed
        } else if list_windows {
            let backend = self.app_view_backend.clone().expect("app view available");
            if backend.knows_app_async(request.app_id).await {
                self.run_app_view_job(id, async move {
                    AppViewEffect::WindowsListed(backend.list_windows(request.app_id).await)
                });
                return Ok(());
            }
            Status::AppNotFound
        } else if action == Action::OpenWindows {
            match self.open_app_view_windows(id, target, request.window_selection) {
                Ok(()) => return Ok(()),
                Err(status) => status,
            }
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
                        self.resize_app_view(Some(id), target, size, requested, &mut video);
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
                } else if !match &self.app_view_backend {
                    Some(backend) => backend.knows_app_async(request.app_id).await,
                    None => false,
                } {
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
                    let windows = match request.window_selection {
                        Some(choice) => AppViewStartWindows::explicit(choice),
                        None if self.app_view_window_choice() => Ok(AppViewStartWindows::Frontmost),
                        None => Ok(AppViewStartWindows::WholeApplication),
                    };
                    let windows = match windows {
                        Ok(windows) => windows,
                        Err(status) => {
                            return self.send_window_catalog(id, None, Err(status)).await;
                        }
                    };
                    let start = Start {
                        requested,
                        app_id: request.app_id,
                        use_stage: request.use_stage
                            && self
                                .session
                                .ready()
                                .expect("authenticated")
                                .negotiated
                                .app_view_stage,
                        size,
                        windows,
                        prior: self
                            .app_views
                            .values()
                            .next()
                            .map_or_else(|| video.selection(), |app| app.prior.clone()),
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

    fn open_app_view_windows(
        &mut self,
        id: u64,
        target: Option<u64>,
        choice: Option<wire::AppViewWindowSelection>,
    ) -> Outcome<()> {
        let windows = AppViewStartWindows::explicit(choice.ok_or(Status::InvalidRequest)?)?;
        let target = target.ok_or(Status::NotActive)?;
        let mut active = self.app_views.remove(&target).ok_or(Status::NotActive)?;
        self.run_app_view_job(id, async move {
            let (active, result) = tokio::task::spawn_blocking(move || {
                let result = active.lease.open_windows(windows);
                (active, result)
            })
            .await
            .expect("app view window worker");
            AppViewEffect::WindowsOpened(active, result)
        });
        Ok(())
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
        let factory = self.resources.capturer.app_view_capture_factory();
        let (cancel, cancelled) = oneshot::channel();
        let encoders = self.resources.encoders.clone();
        let codec = self.video_codec.and_then(|codec| codec_kind(codec).ok());
        self.remember_app_view_foreground();
        if self.app_views.is_empty()
            && let Err(error) = self.release_input()
        {
            tracing::warn!(%error, "could not release input for app view");
        }
        self.run_app_view_job(id, async move {
            let started = Instant::now();
            let snapshot = async {
                let windows = backend.app_view_window_baseline().await;
                (windows, started.elapsed())
            };
            let stage = async {
                let limit = if start.seamless
                    && start.use_stage
                    && let Some(codec) = codec
                {
                    encoders
                        .app_stage_limit(codec)
                        .await
                        .map(|(width, height)| (width.min(4096) & !1, height.min(2304) & !1))
                } else {
                    None
                };
                (limit, started.elapsed())
            };
            let ((windows, baseline_elapsed), (stage_limit, stage_elapsed)) =
                tokio::join!(snapshot, stage);
            let mut baseline = match windows {
                Ok(windows) => Some(input::system_window_ids(&windows)),
                Err(error) => {
                    tracing::debug!(%error, "could not snapshot system windows at app view start");
                    None
                }
            };
            let backend_started = Instant::now();
            let lease = match backend
                .start(
                    start.app_id,
                    start.size,
                    start.seamless,
                    start.windows,
                    stage_limit,
                    reservation,
                )
                .await
            {
                Ok(lease) => lease,
                Err(status) => return AppViewEffect::Started(Err(status), takeover, None, Ok(())),
            };
            let display_ready = Instant::now();
            if lease.window_changes().is_none()
                && let Ok(windows) = backend.app_view_window_baseline().await
            {
                baseline
                    .get_or_insert_with(HashSet::new)
                    .extend(input::system_window_ids(&windows));
            }
            tracing::debug!(
                request_id = id,
                native_display = lease.target().display,
                baseline_ms = baseline_elapsed.as_millis(),
                stage_limit_ms = stage_elapsed.as_millis(),
                desktop_ms = (display_ready - backend_started).as_millis(),
                final_baseline_ms = display_ready.elapsed().as_millis(),
                "prepared application view capture"
            );
            let mut active = OwnedAppView {
                id: view_id,
                catalog_id: start.app_id,
                display: None,
                window_catalog: lease.window_catalog_changes().map(|mut catalog| {
                    catalog.mark_changed();
                    catalog
                }),
                lease,
                prior: start.prior,
                initial_system_windows: Arc::new(
                    baseline.map_or_else(OnceLock::new, OnceLock::from),
                ),
                key_mapping_override: None,
                activity: activity::AppViewActivity::new(start.app_id),
                timing: CaptureTiming {
                    request_id: id,
                    requested: start.requested,
                    display_ready,
                },
                startup_stopped: None,
                stage_limit,
            };
            let (capture, status) = active.prepare_capture(factory, cancelled).await;
            AppViewEffect::Started(Ok(active), takeover, capture, status)
        });
        self.app_view_operation
            .as_mut()
            .expect("starting app view")
            .startup_cancel = Some(cancel);
        Ok(())
    }

    pub(super) fn recover_app_view_stage(&mut self, video: &mut MatchWindowVideo<'_>) -> bool {
        let growth = self.app_views.iter().find_map(|(&id, app)| {
            app.display.as_ref()?;
            Some((id, app.lease.pending_stage_growth()?))
        });
        if let Some((id, size)) = growth {
            self.resize_app_view(None, id, size, Instant::now(), video);
            return true;
        }
        false
    }

    fn resize_app_view(
        &mut self,
        request: Option<u64>,
        target: u64,
        size: wire::MatchWindowSize,
        requested: Instant,
        video: &mut MatchWindowVideo<'_>,
    ) {
        let mut active = self.app_views.remove(&target).expect("active app view");
        let stops = self.pause_app_view(target, video);
        let selected = video.selection();
        let subscribed = active
            .display
            .as_ref()
            .is_some_and(|display| selected.contains(&display.id));
        let factory = self.resources.capturer.app_view_capture_factory();
        let (cancel, cancelled) = oneshot::channel();
        let id = request.unwrap_or_default();
        self.run_app_view_job(id, async move {
            wait_stopped(stops).await;
            let result = tokio::task::spawn_blocking(move || {
                let status = if request.is_some() {
                    active.lease.resize(size)
                } else {
                    active.lease.recover_stage_growth(size)
                };
                (active, status)
            })
            .await;
            let Ok((mut active, mut status)) = result else {
                return AppViewEffect::Ended(
                    target,
                    AppViewEnd::failed(Status::MoveFailed),
                    selected,
                    true,
                );
            };
            active.timing = CaptureTiming {
                request_id: id,
                requested,
                display_ready: Instant::now(),
            };
            let capture = if status.is_ok() && subscribed {
                let (capture, prepared) = active.prepare_capture(factory, cancelled).await;
                status = prepared;
                capture
            } else {
                None
            };
            AppViewEffect::Resized(active, status, capture)
        });
        self.app_view_operation
            .as_mut()
            .expect("resizing app view")
            .startup_cancel = Some(cancel);
    }

    fn pause_app_view(
        &mut self,
        target: u64,
        video: &mut MatchWindowVideo<'_>,
    ) -> Vec<watch::Receiver<()>> {
        let stops = if let Some(published) = self.owned_app_view(target) {
            if self.app_view_has_focus(&published) {
                self.observe_window_move(true);
                if let Err(error) = self.release_input() {
                    tracing::warn!(%error, "could not release input for app view");
                }
            }
            published.pause()
        } else {
            Vec::new()
        };
        for capture in video.capture.iter_mut().chain(video.concurrent.iter_mut()) {
            if self
                .app_view_for_display(capture.id)
                .is_some_and(|app| app.id == target)
            {
                // Keep the subscription while native work is in progress.
                capture.ended = true;
            }
        }
        stops
    }

    pub(super) fn end_app_view(&mut self, end: AppViewEnd, mut video: MatchWindowVideo<'_>) {
        self.app_view_end_all = Some(end);
        if let Some(operation) = &mut self.app_view_operation {
            operation.stop.get_or_insert(end);
            operation.startup_cancel.take();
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
        tracing::info!(
            request_id,
            app_view_id = target,
            native_display = active.lease.target().display,
            reason = ?end.reason,
            status = ?end.status,
            "restoring app view"
        );
        if active.lease.restoring() {
            self.clear_window_move(target);
        }
        let mut removed = self
            .owned_app_view(target)
            .map_or_else(Vec::new, |app| self.window_stream_ids_for(&app));
        if let Some(display) = &active.display {
            removed.push(display.id);
        }
        let mut stops = self.pause_app_view(target, video);
        stops.extend(active.startup_stopped.take());
        let mut selection = video.selection();
        let restore_selection = self.app_views.is_empty()
            && (selection.is_empty() || selection.iter().all(|id| removed.contains(id)));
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
        let exclusive = !self.multi_display()
            || self
                .session
                .ready()
                .expect("authenticated")
                .recording_required;
        let fallback = exclusive && restore_selection && !active.prior.is_empty();
        if fallback {
            selection.extend(active.prior.iter().filter(|id| !removed.contains(id)));
        }
        let retiring_stage = active.stage_limit.and_then(|_| {
            let display = active.display.as_ref()?;
            Some(wire::AppViewWindows {
                display_id: display.id,
                app_view_id: display.app_view_id,
                subscription: Some(wire::SubscribeDisplays {
                    display_ids: selection.clone(),
                    ..Default::default()
                }),
                ..Default::default()
            })
        });
        let control = self.session.control_sender();
        self.run_app_view_job(request_id, async move {
            if let Some(stage) = retiring_stage
                && let Err(error) = control.try_send(message(Payload::AppViewWindows(stage)))
            {
                tracing::debug!(%error, "could not publish app stage retirement before restoration");
            }
            wait_stopped(stops).await;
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
            startup_cancel: None,
            work: Box::pin(work),
        });
    }

    pub(super) fn app_view_exit_signals(&self) -> Vec<AppViewExitSignals> {
        self.app_views
            .iter()
            .map(|(&id, app)| (id, app.lease.exited(), app.lease.restoration()))
            .collect()
    }

    pub(super) async fn next_app_view_exit(signals: Vec<AppViewExitSignals>) -> (u64, AppViewEnd) {
        use futures::stream::{FuturesUnordered, StreamExt};
        let mut waits: FuturesUnordered<_> = signals.into_iter().map(|(id, mut exited, restored)| async move {
            tokio::select! {
                Ok(_) = exited.wait_for(|&done| done) => (id, AppViewEnd::new(Reason::AppExited)),
                () = async move {
                    if let Some(mut restored) = restored
                        && restored.wait_for(|&done| done).await.is_ok()
                    {
                        return;
                    }
                    std::future::pending::<()>().await;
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

    pub(super) async fn next_app_window_update<T>(updates: Vec<watch::Receiver<T>>) {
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

    pub(super) fn app_window_catalog_updates(
        &self,
    ) -> Vec<watch::Receiver<wire::AppViewWindowCatalog>> {
        self.app_views
            .values()
            .filter(|view| view.display.is_some())
            .filter_map(|view| view.window_catalog.clone())
            .collect()
    }

    pub(super) async fn publish_app_window_catalogs(
        &mut self,
        grants: &[Permission],
    ) -> Result<()> {
        let published = self
            .app_views
            .values_mut()
            .filter_map(|view| {
                let display = view.display.as_ref()?;
                let catalog = view.window_catalog.as_mut()?;
                if !catalog.has_changed().unwrap_or(false) {
                    return None;
                }
                Some((display.app_view_id, catalog.borrow_and_update().clone()))
            })
            .collect::<Vec<_>>();
        if !grants.contains(&Permission::View) || !grants.contains(&Permission::Input) {
            return Ok(());
        }
        for (id, catalog) in published {
            self.send_window_catalog(0, Some(id), Ok(catalog)).await?;
        }
        Ok(())
    }

    async fn send_window_catalog(
        &self,
        request_id: u64,
        scope: Option<u64>,
        result: Outcome<wire::AppViewWindowCatalog>,
    ) -> Result<()> {
        let (status, window_catalog) = match result {
            Ok(catalog) => (Status::Success, Some(catalog)),
            Err(status) => (status, None),
        };
        let mut result = wire::AppViewResult {
            request_id,
            app_view_id: scope.unwrap_or_default(),
            status: status as i32,
            window_catalog,
            ..Default::default()
        };
        if result.encoded_len() > kd_proto::MAX_MESSAGE_SIZE - 128
            && let Some(catalog) = &mut result.window_catalog
        {
            for window in &mut catalog.windows {
                window.thumbnail_png.clear();
            }
        }
        self.session
            .control_sender()
            .send(message(self.app_view_result_payload(result)))
            .await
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
        let (active, status, takeover, prepared) = match effect {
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
            AppViewEffect::WindowsListed(result) => {
                let available = self.app_view_availability(grants).await;
                let result = if available.status != Status::Success && available.occupant.is_none()
                {
                    Err(available.status)
                } else if self.collaboration().peer().shared_action().is_err() {
                    Err(Status::ControlRequired)
                } else if self.macos_locked() || self.read_macos_screen_lock().await == Some(true) {
                    Err(Status::CaptureFailed)
                } else {
                    result
                };
                return self.send_window_catalog(id, None, result).await;
            }
            AppViewEffect::WindowsOpened(active, result) => {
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
                self.publish_app_window_catalogs(grants).await?;
                return self
                    .send_window_result(
                        id,
                        Some(target),
                        result.err().unwrap_or(Status::Success),
                        None,
                        false,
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
                    self.app_view_availability(grants).await.status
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
            AppViewEffect::Started(Ok(active), takeover, prepared, status) => {
                (active, status, takeover, prepared)
            }
            AppViewEffect::Started(Err(status), ..) => {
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
            AppViewEffect::Resized(active, status, prepared) => (active, status, None, prepared),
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
                if let Err(error) = self.refresh_display_inventory().await {
                    tracing::warn!(app_view_id = target, %error, "could not refresh displays after app view restoration");
                }
                self.restore_focus_after_app_view_end(grants).await;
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
                tracing::info!(app_view_id = target, reason = ?end.reason, status = ?end.status, "app view ended");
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
        let availability = self.app_view_availability(grants).await.status;
        let failure = status
            .err()
            .or_else(|| {
                prepared
                    .as_ref()
                    .and_then(|stream| stream.error())
                    .map(|error| capture_failure_status(&error))
            })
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
            drop(prepared);
            self.begin_app_view_end(
                id,
                target,
                end.with_status(end.cancellation_status()),
                &mut video,
            );
        } else if let Err(error) = self
            .install_app_view(target, prepared.as_ref(), &mut video)
            .await
        {
            drop(prepared);
            tracing::warn!(%error, "could not install app view capture");
            let status = match error {
                Error::AppView(status) => status,
                Error::Capture(error) => capture_failure_status(&error),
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
        prepared: Option<&Rc<AppViewStream>>,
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
                state.stage_limit,
                previous_app
                    .as_deref()
                    .and_then(|app| app.seamless.as_ref()),
            )
        });
        let key_mapping_default = state.lease.key_mapping_default();
        let enabled = state.key_mapping_override.unwrap_or(key_mapping_default);
        let scoped_id = self.app_view_wire_id(target_id);
        let owner = self.collaboration().peer().id();
        let mut stream = StreamSlot::default();
        if let Some(prepared) = prepared {
            stream.set(prepared);
        }
        let mut published = PublishedAppView {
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
            stream: RefCell::new(stream),
            timing: state.timing,
            seamless,
        };
        if let Some(windows) = &published.seamless {
            windows.refresh(&published.snapshot);
        }
        let single = !self.multi_display()
            || self
                .session
                .ready()
                .expect("authenticated")
                .recording_required;
        // Fetch the initial pixels while preparing the view for publication.
        // Keep the worker alive through subscription.
        let initial_window_capture = if old.is_none() && !single {
            published.prepare_first_window_capture(&*self.resources.capturer)
        } else {
            None
        };
        if old.is_none() && published.seamless.is_some() {
            let started = Instant::now();
            let backend = self.app_view_backend.as_ref().expect("app view backend");
            if let Ok(windows) = backend.app_view_window_baseline().await {
                let mut baseline = published
                    .initial_system_windows
                    .get()
                    .cloned()
                    .unwrap_or_default();
                baseline.extend(input::system_window_ids(&windows));
                let baseline = Arc::new(OnceLock::from(baseline));
                published.initial_system_windows = baseline.clone();
                self.app_views
                    .get_mut(&target_id)
                    .expect("active app view")
                    .initial_system_windows = baseline;
            }
            tracing::debug!(
                native_display = published.target.display,
                final_baseline_ms = started.elapsed().as_millis(),
                "finished initial application system window snapshot"
            );
        }
        let published = Rc::new(published);
        self.collaboration()
            .app_view_slot()
            .current
            .borrow_mut()
            .insert((owner, target_id), published.clone());
        self.apply_window_budgets();
        self.refresh_display_inventory().await?;
        let id = self
            .displays
            .id(&published.snapshot.id)
            .ok_or(Error::AppView(Status::CreationFailed))?;
        let mut selection = video.selection();
        self.extend_app_window_selection(&previous, &mut selection);
        let state = self.app_views.get_mut(&target_id).expect("active app view");
        state.startup_stopped.take();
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
                selection.push(id);
            }
        }
        if !super::super::media::valid_display_subscription(&selection, |id| {
            self.displays.is_app_view_window(id)
        }) {
            return Err(Error::AppView(Status::LimitReached));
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
        drop(initial_window_capture);
        let subscribed = video.selection();
        if selection.contains(&id) && !subscribed.contains(&id) {
            return Err(Error::AppView(Status::CaptureFailed));
        }
        tracing::info!(
            display_id = id,
            width = published.snapshot.width,
            height = published.snapshot.height,
            seamless = published.seamless.is_some(),
            ?subscribed,
            "app view display ready"
        );
        Ok(())
    }

    pub(super) async fn keep_app_video_on_match_selection(
        &self,
        requested: &[u64],
        grants: &[Permission],
        video: &MatchWindowVideo<'_>,
    ) -> Result<bool> {
        let Some(matched) = &self.matched_display else {
            return Ok(false);
        };
        if !requested.contains(&matched.display.display_id) {
            return Ok(false);
        }
        let Some(app) = self.app_views.values().find(|app| app.display.is_some()) else {
            return Ok(false);
        };
        let selected = video.selection();
        if selected.len() == requested.len()
            || !selected
                .iter()
                .filter(|&&id| !self.displays.is_app_view(id))
                .eq(requested)
        {
            return Ok(false);
        }
        // The desktop view can repeat its selection before it sees the new app streams.
        // Keep the captures and send the effective subscription back to the controller.
        tracing::debug!(
            ?requested,
            ?selected,
            "retained app view capture on match selection"
        );
        self.send_app_view_result(
            0,
            Some(app.id),
            AppViewEnd::new(Reason::Unspecified),
            Some(selected),
            Vec::new(),
            grants,
        )
        .await?;
        Ok(true)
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
            self.subscribe_displays(selection, video.concurrent, video.outputs, video.congestion)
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

    fn clear_app_view(&self, id: u64) -> Vec<watch::Receiver<()>> {
        let stops = if let Some(member) = &self.collaboration {
            let owner = member.peer().id();
            let stops = member.app_view_slot().clear(owner, id);
            self.app_view_input.borrow_mut().forget_app(owner, id);
            stops
        } else {
            Vec::new()
        };
        self.report_app_view_to_host();
        stops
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
        if let Some(operation) = &mut self.app_view_operation {
            operation.startup_cancel.take();
            let (_, _, effect) = Self::next_app_view(&mut self.app_view_operation).await;
            match effect {
                AppViewEffect::Started(Ok(active), ..)
                | AppViewEffect::Resized(active, ..)
                | AppViewEffect::Window(active, _, _) => {
                    self.app_views.insert(active.id, active);
                }
                _ => {}
            }
        }
        let mut apps = std::mem::take(&mut self.app_views);
        let mut stops = self.clear_app_view(0);
        stops.extend(
            apps.values_mut()
                .filter_map(|app| app.startup_stopped.take()),
        );
        if !apps.is_empty() {
            wait_stopped(stops).await;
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
                .send(message(Payload::DisplayList(
                    self.display_list(grants).await,
                )))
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
            subscription: selection.map(|display_ids| wire::SubscribeDisplays {
                display_ids,
                ..Default::default()
            }),
            occupant_participant_id: if end.status == Status::Occupied {
                self.app_view_availability(grants).await.occupant
            } else {
                None
            },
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
