use std::{
    collections::HashSet,
    rc::Weak,
    sync::{OnceLock, atomic::AtomicBool},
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
pub struct AppViewReservation(MatchWindowReservation);

impl AppViewReservation {
    /// Records the restoration outcome before dropping the reservation.
    pub fn mark_restored(&self, status: Status) {
        self.0.mark_restored(if status == Status::Success {
            wire::VirtualDisplayStatus::Success
        } else {
            wire::VirtualDisplayStatus::MoveFailed
        });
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

/// One reservation and one published capture target for the host's participant roster.
#[derive(Clone, Default)]
pub(in crate::runtime) struct AppViewSlot {
    pub(super) reservation: MatchWindowSlot,
    current: Rc<RefCell<Option<Rc<PublishedAppView>>>>,
}

impl AppViewSlot {
    fn clear(&self, owner: u64) {
        let mut current = self.current.borrow_mut();
        if current
            .as_ref()
            .is_some_and(|current| current.owner == owner)
        {
            current.take().expect("owned app view").pause();
        }
    }
}

pub(super) struct PublishedAppView {
    owner: u64,
    started_by_request: u64,
    target: AppViewTarget,
    initial_system_windows: Arc<OnceLock<HashSet<(u32, u64)>>>,
    key_mapping_default: bool,
    key_mapping_enabled: Cell<bool>,
    snapshot: DisplayInfo,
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
    pub(super) display: Option<AppViewDisplay>,
    pub(super) lease: Box<dyn AppViewLease>,
    prior: Vec<u64>,
    displaced: Option<u64>,
    started_by_request: u64,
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
    Ended(AppViewEnd, Vec<u64>, bool),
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

    pub(super) fn published_app_view(&self) -> Option<Rc<PublishedAppView>> {
        if !self.app_view_negotiated() {
            return None;
        }
        self.collaboration()
            .app_view_slot()
            .current
            .borrow()
            .clone()
    }

    pub(super) fn app_view_stream(&self, id: u64) -> kd_capture::Result<Rc<AppViewStream>> {
        if self.displays.is_app_view_window(id) {
            return self.window_stream(id);
        }
        let published = self
            .published_app_view()
            .filter(|published| self.displays.id(&published.snapshot.id) == Some(id))
            .ok_or_else(|| CaptureError::DisplayNotFound(id.to_string()))?;
        published.subscribe(&*self.resources.capturer)
    }

    pub(super) fn app_view_paused(&self, id: u64) -> bool {
        self.published_app_view()
            .is_some_and(|published| published.paused.get() && self.displays.is_app_view(id))
    }

    pub(super) fn app_view_pointer(
        &self,
        mouse: &wire::MouseMove,
    ) -> Option<(LogicalPoint, kd_capture::Point)> {
        if self.displays.is_app_view_window(mouse.display_id) {
            return self.app_window_point(mouse);
        }
        let published = self.published_app_view()?;
        if published.paused.get()
            || self.displays.id(&published.snapshot.id) != Some(mouse.display_id)
        {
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
                .request_window_operation(id, request.window_operation)
                .await;
        } else if action == Action::End {
            if self.begin_app_view_end(id, AppViewEnd::new(Reason::Requested), &mut video) {
                return Ok(());
            }
            Status::NotActive
        } else {
            if !matches!(action, Action::Resize | Action::Start | Action::TakeOver) {
                Status::InvalidRequest
            } else if let Some(size) = request.size.filter(valid_size) {
                if action == Action::Resize {
                    if self.app_view.is_some() {
                        self.resize_app_view(id, size, &mut video);
                        return Ok(());
                    }
                    Status::NotActive
                } else if self.app_view.is_some() {
                    Status::Occupied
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
        let (reservation, _) = member
            .app_view_slot()
            .reservation
            .reserve(member.peer().id(), String::new(), takeover.as_ref())
            .map_err(|_| Status::Occupied)?;
        let backend = self.app_view_backend.clone().ok_or(Status::Unsupported)?;
        let initial_system_windows = Arc::new(match backend.initial_desktop_windows() {
            Ok(windows) => OnceLock::from(input::system_window_ids(&windows)),
            Err(error) => {
                tracing::debug!(%error, "could not snapshot system windows at app view start");
                OnceLock::new()
            }
        });
        self.remember_app_view_foreground();
        if let Err(error) = self.release_input() {
            tracing::warn!(%error, "could not release input for app view");
        }
        self.run_app_view_job(id, async move {
            let lease = backend
                .start(
                    start.app_id,
                    start.size,
                    start.seamless,
                    AppViewReservation(reservation),
                )
                .await;
            AppViewEffect::Started(
                lease.map(|lease| OwnedAppView {
                    display: None,
                    lease,
                    prior: start.prior,
                    displaced: None,
                    started_by_request: id,
                    initial_system_windows,
                    key_mapping_override: None,
                    activity: activity::AppViewActivity::default(),
                }),
                takeover,
            )
        });
        Ok(())
    }

    fn resize_app_view(
        &mut self,
        id: u64,
        size: wire::MatchWindowSize,
        video: &mut MatchWindowVideo<'_>,
    ) {
        let mut active = self.app_view.take().expect("active app view");
        self.pause_app_view(active.display.as_ref().map(|display| display.id), video);
        let selected = video.selection();
        self.run_app_view_job(id, async move {
            let work = tokio::task::spawn_blocking(move || {
                let status = active.lease.resize(size);
                AppViewEffect::Resized(active, status)
            })
            .await;
            work.unwrap_or_else(|_| {
                AppViewEffect::Ended(AppViewEnd::failed(Status::MoveFailed), selected, true)
            })
        });
    }

    fn pause_app_view(&mut self, display: Option<u64>, video: &mut MatchWindowVideo<'_>) {
        if let Some(published) = self.published_app_view() {
            published.pause();
        }
        if let Some(id) = display {
            // Keep the subscription in the capture list while the native operation runs.
            if let Some(capture) = video
                .capture
                .iter_mut()
                .chain(video.concurrent.iter_mut())
                .find(|capture| capture.id == id)
            {
                capture.ended = true;
            }
        }
        if let Err(error) = self.release_input() {
            tracing::warn!(%error, "could not release input for app view");
        }
    }

    pub(super) fn end_app_view(&mut self, end: AppViewEnd, mut video: MatchWindowVideo<'_>) {
        if let Some(operation) = &mut self.app_view_operation {
            operation.stop.get_or_insert(end);
        } else {
            self.begin_app_view_end(0, end, &mut video);
        }
    }

    fn begin_app_view_end(
        &mut self,
        request_id: u64,
        end: AppViewEnd,
        video: &mut MatchWindowVideo<'_>,
    ) -> bool {
        let Some(mut active) = self.app_view.take() else {
            return false;
        };
        #[cfg(all(target_os = "macos", feature = "files", feature = "clipboard"))]
        if let Some(features) = &self.features {
            features.app_files().clear_host_drag(0);
        }
        if active.lease.restoring() {
            self.clear_window_drag();
        }
        let old = active.display.as_ref().map(|display| display.id);
        self.pause_app_view(old, video);
        let mut selected = video.selection();
        let has_windows = selected
            .iter()
            .any(|&id| self.displays.is_app_view_window(id));
        selected.retain(|&id| !self.displays.is_app_view_window(id));
        video
            .concurrent
            .retain(|capture| !self.displays.is_app_view_window(capture.id));
        video
            .outputs
            .retain(|&id, _| !self.displays.is_app_view_window(id));
        self.display_codecs
            .retain(|&id, _| !self.displays.is_app_view_window(id));
        let mut fallback = false;
        if let Some(old) = old {
            if video
                .capture
                .as_ref()
                .is_some_and(|capture| capture.id == old)
            {
                *video.capture = None;
            }
            video.concurrent.retain(|capture| capture.id != old);
            video.outputs.remove(&old);
            self.display_codecs.remove(&old);
            let contained = selected
                .iter()
                .position(|&id| id == old)
                .map(|index| selected.remove(index))
                .is_some();
            fallback = contained || has_windows || end.status == Status::CaptureFailed;
            if fallback {
                if let Some(displaced) = active.displaced.filter(|id| !selected.contains(id)) {
                    selected.push(displaced);
                }
                if selected.is_empty() {
                    selected.clone_from(&active.prior);
                }
            }
        } else {
            selected.clone_from(&active.prior);
        }
        self.run_app_view_job(request_id, async move {
            let status = tokio::task::spawn_blocking(move || active.lease.restore())
                .await
                .unwrap_or(Err(Status::MoveFailed))
                .err()
                .unwrap_or(end.status);
            AppViewEffect::Ended(end.with_status(status), selected, fallback)
        });
        true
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
        let active = match effect {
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
                self.send_app_view_result(
                    id,
                    AppViewEnd::new(Reason::Unspecified).with_status(status),
                    None,
                    apps,
                    grants,
                )
                .await?;
                if let Some(end) = cancelled {
                    self.end_app_view(end, video);
                }
                return Ok(());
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
                        AppViewEnd::new(Reason::Unspecified).with_status(status),
                        None,
                        Vec::new(),
                        grants,
                    )
                    .await;
            }
            AppViewEffect::Resized(active, status) => (active, status, None),
            AppViewEffect::Window(active, operation, status) => {
                self.app_view = Some(active);
                if let Some(end) = cancelled {
                    self.begin_app_view_end(
                        id,
                        end.with_status(end.cancellation_status()),
                        &mut video,
                    );
                    return Ok(());
                }
                self.refresh_app_windows(grants, &mut video).await?;
                let window = self.app_window_metadata(operation.window_id);
                return self
                    .send_window_result(id, status.err().unwrap_or(Status::Success), window, false)
                    .await;
            }
            AppViewEffect::Ended(end, mut selection, fallback) => {
                self.clear_app_view();
                self.refresh_display_inventory()?;
                selection.retain(|&id| self.displays.get(id).is_some());
                if grants.contains(&Permission::View) {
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
                return self
                    .send_app_view_result(id, end, Some(video.selection()), Vec::new(), grants)
                    .await;
            }
        };
        let (active, status, takeover) = active;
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
        self.app_view = Some(active);
        let end = cancelled
            .or_else(|| restoring.then(|| AppViewEnd::new(Reason::HostEnded)))
            .or_else(|| exited.then(|| AppViewEnd::new(Reason::AppExited)))
            .or_else(|| failure.map(AppViewEnd::failed));
        if let Some(end) = end {
            self.begin_app_view_end(id, end.with_status(end.cancellation_status()), &mut video);
        } else if let Err(error) = self.install_app_view(&mut video).await {
            tracing::warn!(%error, "could not install app view capture");
            let status = match error {
                Error::AppView(status) => status,
                Error::Capture(CaptureError::PermissionDenied) => Status::ScreenRecordingDenied,
                Error::Capture(CaptureError::DisplayNotFound(_)) => Status::CreationFailed,
                _ => Status::CaptureFailed,
            };
            self.begin_app_view_end(id, AppViewEnd::failed(status), &mut video);
        } else {
            let display = self
                .app_view
                .as_ref()
                .and_then(|active| active.display.clone());
            self.app_view_backend
                .as_ref()
                .expect("active app backend")
                .changed(display);
            self.collaboration()
                .peer()
                .announce(wire::SharedAction::AppView);
            self.send_app_view_result(
                id,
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

    async fn install_app_view(&mut self, video: &mut MatchWindowVideo<'_>) -> Result<()> {
        let state = self.app_view.as_mut().expect("active app view");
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
        let state = self.app_view.as_ref().expect("active app view");
        let previous = self.owned_window_app();
        let seamless = state.lease.window_changes().map(|updates| {
            let icon = if old.is_none() {
                state.lease.icon_png()
            } else {
                Vec::new()
            };
            SeamlessHost::new(
                updates,
                icon,
                previous.as_deref().and_then(|app| app.seamless.as_ref()),
            )
        });
        let started_by_request = state.started_by_request;
        let key_mapping_default = state.lease.key_mapping_default();
        let enabled = state.key_mapping_override.unwrap_or(key_mapping_default);
        let member = self.collaboration();
        let slot = member.app_view_slot();
        let published = Rc::new(PublishedAppView {
            owner: member.peer().id(),
            started_by_request,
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
        slot.current.replace(Some(published.clone()));
        self.refresh_display_inventory()?;
        let id = self
            .displays
            .id(&published.snapshot.id)
            .ok_or(Error::AppView(Status::CreationFailed))?;
        let mut selection = video.selection();
        let single = !self.multi_display()
            || self
                .session
                .ready()
                .expect("authenticated")
                .recording_required;
        let window_streams = self.window_stream_ids();
        let state = self.app_view.as_mut().expect("active app view");
        if let Some(old) = old {
            video.concurrent.retain(|capture| capture.id != old);
            if let Some(index) = selection.iter().position(|&id| id == old) {
                selection[index] = id;
            }
            if old != id {
                video.outputs.remove(&old);
                self.display_codecs.remove(&old);
            }
        } else if published.seamless.is_some() {
            selection.extend(window_streams);
        } else if single {
            selection = vec![id];
        } else {
            if selection.len() == super::super::media::MAX_SUBSCRIBED_DISPLAYS {
                state.displaced = selection.pop();
            }
            selection.push(id);
        }
        state.display = Some(AppViewDisplay {
            id,
            width: published.snapshot.width,
            height: published.snapshot.height,
            hi_dpi: published.snapshot.scale_factor == 2.0,
            app_name: published.target.app_name.clone(),
            seamless: published.seamless.is_some(),
        });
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

    fn clear_app_view(&self) {
        if let Some(member) = &self.collaboration {
            member.app_view_slot().clear(member.peer().id());
        }
        if let Some(backend) = &self.app_view_backend {
            backend.changed(None);
        }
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
                    self.app_view = Some(active);
                }
                _ => {}
            }
        }
        self.clear_app_view();
        if let Some(mut active) = self.app_view.take() {
            let _ = tokio::task::spawn_blocking(move || active.lease.restore()).await;
        }
    }

    pub(super) fn drop_app_view(&mut self) {
        if self.app_view.is_some() || self.app_view_operation.is_some() {
            self.clear_app_view();
        }
        self.app_view_operation.take();
        self.app_view.take();
    }

    async fn send_app_view_result(
        &self,
        request_id: u64,
        end: AppViewEnd,
        selection: Option<Vec<u64>>,
        apps: Vec<wire::WorkspaceApp>,
        grants: &[Permission],
    ) -> Result<()> {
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
            display: self
                .app_view
                .as_ref()
                .and_then(|active| active.display.clone())
                .map(Into::into),
            subscription: selection.map(|display_ids| wire::SubscribeDisplays { display_ids }),
            occupant_participant_id: (end.status == Status::Occupied)
                .then(|| self.app_view_availability(grants).occupant)
                .flatten(),
            taken_over_by_participant_id: end.by,
            end_reason: end.reason as i32,
            key_mapping: self.app_view_key_mapping(),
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
            .send(message(Payload::AppViewResult(payload)))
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
