#![cfg(all(feature = "screen", not(any(target_os = "android", target_os = "ios"))))]

#[path = "support/clipboard.rs"]
mod clipboard;
mod support;

use std::{
    cell::Cell,
    collections::{HashMap, HashSet},
    sync::{Arc, Mutex, Weak},
    time::{Duration, Instant},
};

use async_trait::async_trait;
use clipboard::FakeClipboard;
use kd_capture::{
    AppWindowCapture, CaptureError, CaptureOptions, Capturer, DesktopApplication, DesktopWindow,
    DisplayCaptureFactory, DisplayInfo, FrameReceiver, FrameSender, LogicalPoint, frame_channel,
    popup_trace,
};
use kd_codec::{CodecKind, EncodedPacket, EncoderConfig, RawFrame, VideoEncoder};
use kd_proto::v1::{
    self as wire, CloseReason, Feature, Permission, Platform, session_message::Payload,
};
use kd_session::{
    Error, HostSession, ViewerSession,
    runtime::{
        AppViewActivityRead, AppViewActivitySnapshot, AppViewBackend, AppViewCaretRead,
        AppViewDisplay, AppViewEndReason as End, AppViewLease, AppViewNotice, AppViewNoticeKind,
        AppViewNotificationSample, AppViewReservation, AppViewScreenCaret, AppViewStartWindows,
        AppViewStatus as Status, AppViewTarget, CollaborationHost, EncoderFactory, FeatureHandle,
        FeatureOptions, HostCollaborationHandle, HostControl, HostHandle, MatchWindowBackend,
        MatchWindowLease, MatchWindowReservation, MatchWindowSize, MatchedDisplay, MessageSender,
        SessionEvent, ViewerHandle, advertise_app_view, advertise_app_view_input_details,
        advertise_app_view_multi, advertise_app_view_notifications,
        advertise_app_view_single_display, advertise_app_view_window_visibility,
        advertise_app_view_windows, advertise_match_window, advertise_multi_display, host_hello,
        viewer_hello,
    },
};
use kd_testkit::{MemoryOptions, pattern::PatternCapturer};
use support::encode_failure::EncodeFailures;
use support::{Action, HostUi, ViewerUi, pair, policy, resources, wait_for};
use tokio::{
    sync::{broadcast, oneshot, watch},
    task::{JoinHandle, LocalSet},
};

const APP_ID: u64 = 7;
const PID: u32 = 85;
const SECOND_APP: u64 = APP_ID + 1;
const SECOND_PID: u32 = PID + 1;
const MODE: MatchWindowSize = MatchWindowSize {
    width: 352,
    height: 240,
    max_width: 640,
    max_height: 480,
    hi_dpi: false,
};
const MATCH_MODE: MatchWindowSize = MatchWindowSize {
    width: 384,
    height: 256,
    ..MODE
};

#[derive(Clone, Debug, PartialEq)]
enum Step {
    Created(u32),
    CaptureStarted(u32),
    CaptureStopped(u32),
    Resized(u32),
    Rebuilt(u32),
    Restored(u32),
    Destroyed(u32),
    WindowCapture(AppWindowCapture),
    StageCapture(kd_capture::AppStageCapture),
    StageFilter(kd_capture::AppStageCapture),
    WindowFilter(AppWindowCapture),
    Raised(u64),
    Closed(u64),
    QuitRequested(u32),
    ResetOrigin(u64, LogicalPoint),
}

#[derive(Default)]
struct Desktop {
    views: HashMap<u32, TestView>,
    matched: Option<DisplayInfo>,
    match_captures: usize,
    stage_origin: Option<LogicalPoint>,
    stage_growth: Option<MatchWindowSize>,
    fail_resize: bool,
    next_id: u32,
    steps: Vec<Step>,
    physical_captures: usize,
    physical_capture_starts: usize,
    physical_keyframes_requested: usize,
    physical_frames_encoded: usize,
    other_frames_encoded: HashMap<(u32, u32), usize>,
    encoder_fps: HashMap<(u32, u32), u32>,
    unavailable: Option<Status>,
    fail_capture: bool,
    app_capture_result: watch::Sender<Option<(u32, bool)>>,
    availability_checked: watch::Sender<()>,
    fail_window_capture: bool,
    app_enumeration: Option<Arc<TestEnumeration>>,
    panel: Vec<Option<AppViewDisplay>>,
    windows: Vec<DesktopWindow>,
    hidden_windows: Vec<DesktopWindow>,
    hit: Option<u32>,
    hit_follows_foreground: bool,
    foreground: Option<DesktopApplication>,
    keyboard_focus: Option<DesktopApplication>,
    activations: Vec<u32>,
    window_activations: Vec<(u64, bool)>,
    activation_failures: u8,
    activation_stalled: bool,
    second_screen: bool,
    parents: HashMap<u64, (u64, wire::AppViewWindowKind)>,
    window_frames: HashMap<u64, Weak<FrameSender>>,
    window_filter_origin: watch::Sender<Option<LogicalPoint>>,
    current_window: Option<u64>,
    native_titlebar: bool,
    activity: HashMap<u32, TestActivity>,
    caret: TestCaret,
}

struct TestEnumeration {
    work: Box<dyn Fn() -> kd_capture::Result<()> + Send + Sync>,
    progress: watch::Sender<EnumerationProgress>,
}

#[derive(Clone, Copy, Default)]
struct EnumerationProgress {
    attempts: usize,
    completed: usize,
}

impl TestEnumeration {
    fn new(wait: Duration, result: kd_capture::Result<()>) -> Arc<Self> {
        Self::with_work(move || {
            std::thread::sleep(wait);
            result.clone()
        })
    }

    fn blocked() -> (Arc<Self>, oneshot::Sender<()>) {
        let (release, released) = oneshot::channel();
        let released = Mutex::new(Some(released));
        let enumeration = Self::with_work(move || {
            let receiver = released.lock().unwrap().take().expect("one enumeration");
            receiver
                .blocking_recv()
                .map_err(|_| CaptureError::Unsupported)
        });
        (enumeration, release)
    }

    fn with_work(work: impl Fn() -> kd_capture::Result<()> + Send + Sync + 'static) -> Arc<Self> {
        Arc::new(Self {
            work: Box::new(work),
            progress: watch::Sender::default(),
        })
    }

    fn read(&self) -> kd_capture::Result<()> {
        self.progress.send_modify(|progress| progress.attempts += 1);
        let result = (self.work)();
        self.progress
            .send_modify(|progress| progress.completed += 1);
        result
    }
}

#[derive(Default)]
struct TestCaret {
    sample: Option<(u64, LogicalPoint, (f64, f64))>,
    changed: bool,
    continuous: bool,
    reads: watch::Sender<Vec<Instant>>,
}

struct TestView {
    id: u32,
    info: Option<DisplayInfo>,
    captured: bool,
    exited: watch::Sender<bool>,
    restored: watch::Sender<bool>,
    window_updates: Option<watch::Sender<Vec<wire::AppViewWindow>>>,
    selected: Option<HashSet<u64>>,
    window_catalog: Option<watch::Sender<wire::AppViewWindowCatalog>>,
}

#[derive(Default)]
struct TestActivity {
    reads: usize,
    badge: String,
}

type State = Arc<Mutex<Desktop>>;

impl Desktop {
    fn display(&mut self, size: MatchWindowSize) -> (u32, DisplayInfo) {
        self.next_id += 1;
        let mut info = PatternCapturer::new(size.width, size.height)
            .unwrap()
            .displays()
            .unwrap()
            .remove(0);
        info.id = format!("app-{}", self.next_id);
        info.is_virtual = true;
        info.is_primary = false;
        info.scale_factor = if size.hi_dpi { 2.0 } else { 1.0 };
        if let Some(origin) = self.stage_origin {
            info.position_points = origin;
        }
        (self.next_id, info)
    }

    fn publish_windows(&self) {
        for (&pid, view) in &self.views {
            if let Some(catalog) = &view.window_catalog {
                catalog.send_replace(self.window_choices(pid, view.selected.as_ref()));
            }
            let Some((updates, stage)) = view.window_updates.as_ref().zip(view.info.as_ref())
            else {
                continue;
            };
            let windows = self
                .windows
                .iter()
                .filter(|window| {
                    window.owner.pid == pid
                        && view.selected.as_ref().is_none_or(|selected| {
                            selected.contains(&window.id)
                                || self
                                    .parents
                                    .get(&window.id)
                                    .is_some_and(|(parent, _)| selected.contains(parent))
                        })
                })
                .enumerate()
                .map(|(index, window)| {
                    let parent = self.parents.get(&window.id);
                    wire::AppViewWindow {
                        window_id: window.id,
                        title: window.title.clone(),
                        kind: parent.map_or(wire::AppViewWindowKind::Normal, |(_, kind)| *kind)
                            as i32,
                        parent_window_id: parent.map(|(id, _)| *id),
                        width_px: (window.size.0 * stage.scale_factor) as u32,
                        height_px: (window.size.1 * stage.scale_factor) as u32,
                        width_points: window.size.0,
                        height_points: window.size.1,
                        x_points: window.origin.x - stage.position_points.x,
                        y_points: window.origin.y - stage.position_points.y,
                        z_order: index as u32,
                        active: self.current_window == Some(window.id),
                        ..Default::default()
                    }
                })
                .collect();
            updates.send_replace(windows);
        }
    }

    fn window_choices(
        &self,
        pid: u32,
        selected: Option<&HashSet<u64>>,
    ) -> wire::AppViewWindowCatalog {
        wire::AppViewWindowCatalog {
            windows: self
                .windows
                .iter()
                .filter(|window| window.owner.pid == pid && !self.parents.contains_key(&window.id))
                .enumerate()
                .filter(|(_, window)| selected.is_none_or(|ids| !ids.contains(&window.id)))
                .map(|(index, window)| wire::AppViewWindowChoice {
                    window_id: window.id,
                    title: window.title.clone(),
                    frontmost: index == 0,
                    ..Default::default()
                })
                .collect(),
            can_open_new_window: true,
        }
    }

    fn selection(
        &mut self,
        pid: u32,
        windows: AppViewStartWindows,
    ) -> Result<Option<HashSet<u64>>, Status> {
        let id = match windows {
            AppViewStartWindows::WholeApplication => return Ok(None),
            AppViewStartWindows::Frontmost => {
                self.windows
                    .iter()
                    .find(|window| window.owner.pid == pid)
                    .ok_or(Status::NoWindow)?
                    .id
            }
            AppViewStartWindows::Existing(ids) => {
                if !ids.iter().all(|id| {
                    self.windows
                        .iter()
                        .any(|window| window.id == *id && window.owner.pid == pid)
                }) {
                    return Err(Status::WindowNotFound);
                }
                return Ok(Some(ids.into_iter().collect()));
            }
            AppViewStartWindows::New => {
                let id = self
                    .windows
                    .iter()
                    .map(|window| window.id)
                    .max()
                    .unwrap_or_default()
                    + 1;
                let mut window = window_at(id, 50.0, 60.0, 200.0, 120.0);
                window.owner = application(pid);
                self.windows.push(window);
                id
            }
        };
        Ok(Some(HashSet::from([id])))
    }

    fn primary_app(&mut self) -> &mut TestView {
        self.views.get_mut(&PID).unwrap()
    }

    fn raise(&mut self, id: u64) -> bool {
        let Some(index) = self.windows.iter().position(|window| window.id == id) else {
            return false;
        };
        let window = self.windows.remove(index);
        self.foreground = Some(window.owner.clone());
        self.windows.insert(0, window);
        self.current_window = Some(id);
        self.steps.push(Step::Raised(id));
        self.publish_windows();
        true
    }
}

struct Backend(State, Cell<bool>, Arc<Mutex<Vec<Action>>>);

struct Matching(State);

#[async_trait(?Send)]
impl MatchWindowBackend for Matching {
    fn availability(&self) -> wire::VirtualDisplayStatus {
        wire::VirtualDisplayStatus::Success
    }

    async fn start(
        &self,
        source: &DisplayInfo,
        size: MatchWindowSize,
        reservation: MatchWindowReservation,
    ) -> Result<Box<dyn MatchWindowLease>, wire::VirtualDisplayStatus> {
        let mut matched = source.clone();
        matched.id = "matched-display".into();
        (matched.width, matched.height) = (size.width, size.height);
        matched.is_virtual = true;
        self.0.lock().unwrap().matched = Some(matched);
        Ok(Box::new(MatchLease {
            state: self.0.clone(),
            _reservation: reservation,
        }))
    }

    fn changed(&self, _display: Option<MatchedDisplay>) {}
}

struct MatchLease {
    state: State,
    _reservation: MatchWindowReservation,
}

impl MatchWindowLease for MatchLease {
    fn display(&self) -> Result<DisplayInfo, wire::VirtualDisplayStatus> {
        self.state
            .lock()
            .unwrap()
            .matched
            .clone()
            .ok_or(wire::VirtualDisplayStatus::NotFound)
    }

    fn resize(&mut self, _size: MatchWindowSize) -> Result<(), wire::VirtualDisplayStatus> {
        Err(wire::VirtualDisplayStatus::Unsupported)
    }

    fn restore(&mut self) -> Result<(), wire::VirtualDisplayStatus> {
        self.state.lock().unwrap().matched = None;
        Ok(())
    }
}

impl Drop for MatchLease {
    fn drop(&mut self) {
        let _ = self.restore();
    }
}

#[async_trait(?Send)]
impl AppViewBackend for Backend {
    fn availability(&self) -> Status {
        let desktop = self.0.lock().unwrap();
        desktop.availability_checked.send_replace(());
        desktop.unavailable.unwrap_or(Status::Success)
    }

    async fn list(&self) -> Result<Vec<wire::WorkspaceApp>, Status> {
        self.1.set(true);
        Ok((0..4)
            .map(|index| wire::WorkspaceApp {
                id: APP_ID + index,
                name: application(PID + index as u32).name,
                running: true,
                launchable: true,
                icon_png: vec![137, 80, 78, 71],
                identifier: Some(format!("com.example.app{index}")),
            })
            .collect())
    }

    fn knows_app(&self, app_id: u64) -> bool {
        self.1.get() && (APP_ID..APP_ID + 4).contains(&app_id)
    }

    async fn list_windows(&self, app_id: u64) -> Result<wire::AppViewWindowCatalog, Status> {
        Ok(self
            .0
            .lock()
            .unwrap()
            .window_choices(PID + (app_id - APP_ID) as u32, None))
    }

    async fn start(
        &self,
        app_id: u64,
        size: MatchWindowSize,
        seamless: bool,
        windows: AppViewStartWindows,
        _stage_limit: Option<(u32, u32)>,
        reservation: AppViewReservation,
    ) -> Result<Box<dyn AppViewLease>, Status> {
        assert!(self.knows_app(app_id));
        let (exited, observed) = watch::channel(false);
        let (restored, recovery) = watch::channel(false);
        let pid = PID + (app_id - APP_ID) as u32;
        let id = {
            let mut desktop = self.0.lock().unwrap();
            let selected = desktop.selection(pid, windows)?;
            let window_catalog = selected
                .as_ref()
                .map(|_| watch::channel(wire::AppViewWindowCatalog::default()).0);
            let (id, info) = desktop.display(size);
            desktop.steps.push(Step::Created(id));
            let prior = desktop.views.insert(
                pid,
                TestView {
                    id,
                    info: Some(info),
                    captured: false,
                    exited,
                    restored,
                    window_updates: seamless.then(|| watch::channel(Vec::new()).0),
                    selected,
                    window_catalog,
                },
            );
            assert!(prior.is_none(), "same application acquired twice");
            desktop.publish_windows();
            id
        };
        Ok(Box::new(Lease {
            state: self.0.clone(),
            size,
            id,
            pid,
            observed,
            recovery,
            _reservation: reservation,
        }))
    }

    fn changed(&self, display: Option<AppViewDisplay>) {
        self.0.lock().unwrap().panel.push(display);
    }

    fn desktop_windows(&self) -> kd_capture::Result<Vec<DesktopWindow>> {
        Ok(self.0.lock().unwrap().windows.clone())
    }

    fn initial_desktop_windows(&self) -> kd_capture::Result<Vec<DesktopWindow>> {
        let desktop = self.0.lock().unwrap();
        Ok(desktop
            .windows
            .iter()
            .chain(&desktop.hidden_windows)
            .cloned()
            .collect())
    }

    fn application_at_position(&self, _point: LogicalPoint) -> Option<DesktopApplication> {
        let desktop = self.0.lock().unwrap();
        if desktop.hit_follows_foreground {
            return desktop.foreground.clone();
        }
        desktop.hit.map(application)
    }

    fn foreground(&self) -> Option<DesktopApplication> {
        self.0.lock().unwrap().foreground.clone()
    }

    fn keyboard_focus(&self) -> Option<DesktopApplication> {
        self.0.lock().unwrap().keyboard_focus.clone()
    }

    fn activate(&self, pid: u32) -> bool {
        let mut desktop = self.0.lock().unwrap();
        desktop.activations.push(pid);
        if pid == PID && desktop.activation_failures > 0 {
            desktop.activation_failures -= 1;
            return false;
        }
        if pid != PID || !desktop.activation_stalled {
            desktop.foreground = Some(application(pid));
        }
        true
    }

    fn window_display(&self, window: &DesktopWindow) -> Option<String> {
        let desktop = self.0.lock().unwrap();
        if window.origin.x < 0.0 {
            desktop
                .views
                .get(&PID)?
                .info
                .as_ref()
                .map(|info| info.id.clone())
        } else {
            Some("pattern-display".into())
        }
    }

    fn window_frame(&self, _target: &AppViewTarget, id: u64) -> Option<(LogicalPoint, (f64, f64))> {
        self.0
            .lock()
            .unwrap()
            .windows
            .iter()
            .find(|window| window.id == id)
            .map(|window| (window.origin, window.size))
    }

    fn restore_window_origin(&self, _target: &AppViewTarget, id: u64, origin: LogicalPoint) {
        let mut desktop = self.0.lock().unwrap();
        desktop
            .windows
            .iter_mut()
            .find(|window| window.id == id)
            .unwrap()
            .origin = origin;
        desktop.steps.push(Step::ResetOrigin(id, origin));
        desktop.publish_windows();
    }

    fn native_drag(&self, _target: &AppViewTarget, _id: u64, _point: LogicalPoint) -> bool {
        self.0.lock().unwrap().native_titlebar
    }

    fn raise_app_window(&self, _target: &AppViewTarget, id: u64, _deadline: Instant) -> bool {
        let pressed = self
            .2
            .lock()
            .unwrap()
            .iter()
            .any(|action| matches!(action, Action::Button(_, true)));
        let mut desktop = self.0.lock().unwrap();
        desktop.window_activations.push((id, pressed));
        // Simulate a request accepted by the OS that never changes the foreground.
        desktop.activation_stalled || desktop.raise(id)
    }
}

struct Lease {
    state: State,
    size: MatchWindowSize,
    id: u32,
    pid: u32,
    observed: watch::Receiver<bool>,
    recovery: watch::Receiver<bool>,
    _reservation: AppViewReservation,
}

impl Lease {
    fn resize_display(&mut self, size: MatchWindowSize, replace: bool) -> Result<(), Status> {
        let mut desktop = self.state.lock().unwrap();
        assert!(!desktop.views[&self.pid].captured);
        if desktop.fail_resize {
            return Err(Status::CreationFailed);
        }
        if replace
            || size.width > self.size.max_width
            || size.height > self.size.max_height
            || size.hi_dpi != self.size.hi_dpi
        {
            let (id, info) = desktop.display(size);
            self.id = id;
            let view = desktop.views.get_mut(&self.pid).unwrap();
            view.id = id;
            view.info = Some(info);
            desktop.steps.push(Step::Rebuilt(self.id));
            self.size = size;
        } else {
            let info = desktop
                .views
                .get_mut(&self.pid)
                .unwrap()
                .info
                .as_mut()
                .unwrap();
            (info.width, info.height) = (size.width, size.height);
            desktop.steps.push(Step::Resized(self.id));
        }
        Ok(())
    }
}

impl AppViewLease for Lease {
    fn window_catalog_changes(&self) -> Option<watch::Receiver<wire::AppViewWindowCatalog>> {
        self.state.lock().unwrap().views[&self.pid]
            .window_catalog
            .as_ref()
            .map(watch::Sender::subscribe)
    }

    fn open_windows(&mut self, windows: AppViewStartWindows) -> Result<(), Status> {
        let mut desktop = self.state.lock().unwrap();
        let selected = desktop
            .selection(self.pid, windows)?
            .ok_or(Status::InvalidRequest)?;
        desktop
            .views
            .get_mut(&self.pid)
            .unwrap()
            .selected
            .as_mut()
            .ok_or(Status::NotActive)?
            .extend(selected);
        desktop.publish_windows();
        Ok(())
    }

    fn caret_reader(&self, force: bool) -> Option<AppViewCaretRead> {
        let mut desktop = self.state.lock().unwrap();
        let caret = &mut desktop.caret;
        if !force && !caret.continuous && !caret.changed {
            return None;
        }
        caret.changed = false;
        let state = self.state.clone();
        Some(Box::new(move || {
            let desktop = state.lock().unwrap();
            desktop
                .caret
                .reads
                .send_modify(|reads| reads.push(Instant::now()));
            desktop
                .caret
                .sample
                .map(|(window_id, origin, size)| AppViewScreenCaret {
                    window_id,
                    origin,
                    size,
                })
        }))
    }

    fn activity_reader(&self) -> Option<AppViewActivityRead> {
        let pid = self.pid;
        self.state.lock().unwrap().activity.get(&pid)?;
        let state = self.state.clone();
        Some(Box::new(move |read_badge, allowed| {
            if !allowed() {
                return AppViewActivitySnapshot::default();
            }
            let mut desktop = state.lock().unwrap();
            let activity = desktop.activity.get_mut(&pid).unwrap();
            activity.reads += 1;
            AppViewActivitySnapshot {
                notifications: Some(vec![AppViewNotificationSample {
                    id: Some("sample".into()),
                    title: "Application message".into(),
                    body: "Example preview".into(),
                    timestamp_ms: Some(1_800_000_000_000),
                }]),
                badge: read_badge.then(|| activity.badge.clone()),
            }
        }))
    }

    fn target(&self) -> AppViewTarget {
        AppViewTarget {
            display: self.id,
            pid: self.pid,
            process_started: None,
            app_name: application(self.pid).name,
        }
    }

    fn resize(&mut self, size: MatchWindowSize) -> Result<(), Status> {
        self.resize_display(size, false)
    }

    fn pending_stage_growth(&self) -> Option<MatchWindowSize> {
        self.state.lock().unwrap().stage_growth
    }

    fn recover_stage_growth(&mut self, size: MatchWindowSize) -> Result<(), Status> {
        assert_eq!(self.state.lock().unwrap().stage_growth.take(), Some(size));
        self.resize_display(size, true)
    }

    fn exited(&self) -> watch::Receiver<bool> {
        self.observed.clone()
    }

    fn restoration(&self) -> Option<watch::Receiver<bool>> {
        Some(self.recovery.clone())
    }

    fn window_changes(&self) -> Option<watch::Receiver<Vec<wire::AppViewWindow>>> {
        self.state
            .lock()
            .unwrap()
            .views
            .get(&self.pid)?
            .window_updates
            .as_ref()
            .map(watch::Sender::subscribe)
    }

    fn icon_png(&self) -> Vec<u8> {
        vec![137, 80, 78, 71]
    }

    fn operate_window(&mut self, operation: wire::AppViewWindowOperation) -> Result<(), Status> {
        use wire::AppViewWindowAction as Action;
        let mut desktop = self.state.lock().unwrap();
        let id = operation.window_id;
        if operation.action() == Action::Activate {
            return desktop
                .raise(id)
                .then_some(())
                .ok_or(Status::WindowNotFound);
        }
        let Some(index) = desktop.windows.iter().position(|window| window.id == id) else {
            return Err(Status::WindowNotFound);
        };
        match operation.action() {
            Action::Resize | Action::Zoom => {
                desktop.windows[index].size = (
                    f64::from(operation.width_px.min(220)),
                    f64::from(operation.height_px.min(160)),
                );
            }
            Action::Close => {
                desktop.windows.remove(index);
                desktop.steps.push(Step::Closed(id));
            }
            _ => return Err(Status::InvalidRequest),
        }
        desktop.publish_windows();
        Ok(())
    }

    fn quit_application(&mut self) -> Result<(), Status> {
        let mut desktop = self.state.lock().unwrap();
        desktop.steps.push(Step::QuitRequested(self.pid));
        let mut confirmation = window_at(43, 70.0, 50.0, 180.0, 100.0);
        confirmation.owner = application(self.pid);
        confirmation.title = "Save changes?".into();
        desktop.windows.push(confirmation);
        desktop.publish_windows();
        Ok(())
    }

    fn restore(&mut self) -> Result<(), Status> {
        let mut desktop = self.state.lock().unwrap();
        if let Some(view) = desktop.views.remove(&self.pid) {
            assert!(!view.captured, "capture must stop before restoration");
            desktop
                .steps
                .extend([Step::Restored(self.id), Step::Destroyed(self.id)]);
        }
        Ok(())
    }
}

struct Displays {
    state: State,
    pattern: PatternCapturer,
    app_capture: Option<u32>,
    physical_capture: bool,
    window_frames: Option<Arc<FrameSender>>,
}

impl Displays {
    fn new(state: State) -> Self {
        Self {
            state,
            pattern: PatternCapturer::new(320, 180).unwrap(),
            app_capture: None,
            physical_capture: false,
            window_frames: None,
        }
    }
}

impl Drop for Displays {
    fn drop(&mut self) {
        let _ = self.stop();
    }
}

impl Capturer for Displays {
    fn displays(&self) -> kd_capture::Result<Vec<DisplayInfo>> {
        let mut displays = PatternCapturer::new(320, 180)?.displays()?;
        let desktop = self.state.lock().unwrap();
        if desktop.second_screen {
            let mut other = displays[0].clone();
            other.id = "second-display".into();
            other.is_primary = false;
            other.position_points.x = 320.0;
            other.position_pixels.x = 320;
            displays.push(other);
        }
        if let Some(matched) = &desktop.matched {
            displays[0].is_primary = false;
            displays.push(matched.clone());
        }
        Ok(displays)
    }

    fn app_view_display_info(&self, display: u32) -> kd_capture::Result<DisplayInfo> {
        let state = self.state.lock().unwrap();
        state
            .views
            .values()
            .find(|view| view.id == display)
            .and_then(|view| view.info.clone())
            .ok_or_else(|| CaptureError::DisplayNotFound(display.to_string()))
    }

    fn independent_display_capturer(&self) -> Option<Box<dyn Capturer>> {
        Some(Box::new(Self::new(self.state.clone())))
    }

    fn display_capture_factory(&self) -> Option<DisplayCaptureFactory> {
        self.state.lock().unwrap().matched.as_ref()?;
        self.app_view_capture_factory()
    }

    fn app_view_capture_factory(&self) -> Option<DisplayCaptureFactory> {
        let state = self.state.clone();
        Some(Box::new(move || Box::new(Self::new(state))))
    }

    fn start(
        &mut self,
        display: &str,
        options: CaptureOptions,
    ) -> kd_capture::Result<FrameReceiver> {
        assert!(
            !display.starts_with("app-"),
            "unfiltered capture for application display"
        );
        let mut desktop = self.state.lock().unwrap();
        if let Some(matched) = desktop
            .matched
            .as_ref()
            .filter(|matched| matched.id == display)
        {
            self.pattern = PatternCapturer::new(matched.width, matched.height)?;
            desktop.match_captures += 1;
            return self.pattern.start("pattern-display", options);
        }
        let frames = self.pattern.start(display, options)?;
        self.physical_capture = true;
        desktop.physical_captures += 1;
        desktop.physical_capture_starts += 1;
        Ok(frames)
    }

    fn start_application_on_display(
        &mut self,
        display: u32,
        pid: u32,
        options: CaptureOptions,
    ) -> kd_capture::Result<FrameReceiver> {
        let enumeration = self.state.lock().unwrap().app_enumeration.clone();
        if let Some(enumeration) = enumeration {
            enumeration.read()?;
        }
        let mut state = self.state.lock().unwrap();
        if state.fail_capture {
            state
                .app_capture_result
                .send_replace(Some((display, false)));
            return Err(CaptureError::Unsupported);
        }
        // The view can be restored while enumeration is blocked.
        let view = state
            .views
            .get_mut(&pid)
            .filter(|view| view.id == display)
            .ok_or_else(|| CaptureError::DisplayNotFound(display.to_string()))?;
        let info = view
            .info
            .as_ref()
            .ok_or_else(|| CaptureError::DisplayNotFound(display.to_string()))?;
        self.pattern = PatternCapturer::new(info.width, info.height)?;
        assert!(!std::mem::replace(&mut view.captured, true));
        state.steps.push(Step::CaptureStarted(display));
        self.app_capture = Some(display);
        let frames = self.pattern.start("pattern-display", options)?;
        state.app_capture_result.send_replace(Some((display, true)));
        Ok(frames)
    }

    fn stop(&mut self) -> kd_capture::Result<()> {
        self.window_frames.take();
        if std::mem::take(&mut self.physical_capture) {
            self.state.lock().unwrap().physical_captures -= 1;
        }
        if let Some(display) = self.app_capture.take() {
            let mut state = self.state.lock().unwrap();
            let view = state
                .views
                .values_mut()
                .find(|view| view.id == display)
                .unwrap();
            assert!(std::mem::replace(&mut view.captured, false));
            state.steps.push(Step::CaptureStopped(display));
        }
        self.pattern.stop()
    }

    fn start_app_window(
        &mut self,
        region: &AppWindowCapture,
        _options: CaptureOptions,
    ) -> kd_capture::Result<FrameReceiver> {
        let enumeration = self.state.lock().unwrap().app_enumeration.clone();
        if let Some(enumeration) = enumeration {
            enumeration.read()?;
        }
        let mut desktop = self.state.lock().unwrap();
        if std::mem::take(&mut desktop.fail_window_capture) {
            return Err(CaptureError::Timeout("enumerating capture content"));
        }
        let (sender, receiver) = frame_channel();
        sender.send(PatternCapturer::new(region.pixels.0, region.pixels.1)?.frame_at(0));
        let sender = Arc::new(sender);
        desktop
            .window_frames
            .insert(region.windows[0].id, Arc::downgrade(&sender));
        self.window_frames = Some(sender);
        desktop.steps.push(Step::WindowCapture(region.clone()));
        Ok(receiver)
    }

    fn update_app_window(&mut self, region: &AppWindowCapture) -> kd_capture::Result<()> {
        self.window_frames
            .as_ref()
            .unwrap()
            .send(PatternCapturer::new(region.pixels.0, region.pixels.1)?.frame_at(1));
        let mut desktop = self.state.lock().unwrap();
        desktop.steps.push(Step::WindowFilter(region.clone()));
        desktop
            .window_filter_origin
            .send_replace(Some(region.origin));
        Ok(())
    }

    fn start_app_stage(
        &mut self,
        stage: &kd_capture::AppStageCapture,
        _options: CaptureOptions,
    ) -> kd_capture::Result<FrameReceiver> {
        let (sender, frames) = frame_channel();
        let frame = PatternCapturer::new(stage.pixels.0, stage.pixels.1)?.frame_at(0);
        sender.send_with_layout(frame, stage.generation);
        let sender = Arc::new(sender);
        self.state
            .lock()
            .unwrap()
            .window_frames
            .insert(0, Arc::downgrade(&sender));
        self.window_frames = Some(sender);
        self.state
            .lock()
            .unwrap()
            .steps
            .push(Step::StageCapture(stage.clone()));
        Ok(frames)
    }

    fn update_app_stage(&mut self, stage: &kd_capture::AppStageCapture) -> kd_capture::Result<()> {
        let frame = PatternCapturer::new(stage.pixels.0, stage.pixels.1)?.frame_at(0);
        self.window_frames
            .as_ref()
            .unwrap()
            .send_with_layout(frame, stage.generation);
        self.state
            .lock()
            .unwrap()
            .steps
            .push(Step::StageFilter(stage.clone()));
        Ok(())
    }
}

struct DesktopEncoders {
    state: State,
}

#[async_trait(?Send)]
impl EncoderFactory for DesktopEncoders {
    fn available(&self) -> &[CodecKind] {
        &[CodecKind::Vp8]
    }

    async fn app_stage_limit(&self, _: CodecKind) -> Option<(u32, u32)> {
        Some((640, 480))
    }

    fn create(
        &self,
        kind: CodecKind,
        mut config: EncoderConfig,
    ) -> kd_codec::Result<Box<dyn VideoEncoder>> {
        let size = (config.width, config.height);
        config.threads = 1;
        let encoder = kd_codec::create_encoder(kind, config)?;
        Ok(Box::new(DesktopEncoder(encoder, self.state.clone(), size)))
    }
}

struct DesktopEncoder(Box<dyn VideoEncoder>, State, (u32, u32));

impl VideoEncoder for DesktopEncoder {
    fn encode(
        &mut self,
        frame: &RawFrame<'_>,
        force: bool,
    ) -> kd_codec::Result<Vec<EncodedPacket>> {
        let result = self.0.encode(frame, force);
        let mut state = self.1.lock().unwrap();
        if self.2 == (320, 180) {
            state.physical_frames_encoded += 1;
            state.physical_keyframes_requested += usize::from(force);
        } else {
            *state.other_frames_encoded.entry(self.2).or_default() += 1;
        }
        result
    }

    fn set_bitrate(&mut self, kbps: u32) -> kd_codec::Result<()> {
        self.0.set_bitrate(kbps)
    }

    fn set_framerate(&mut self, fps: u32) -> kd_codec::Result<()> {
        self.1.lock().unwrap().encoder_fps.insert(self.2, fps);
        self.0.set_framerate(fps)
    }

    fn request_keyframe(&mut self) {
        self.0.request_keyframe();
    }
}

struct Lab {
    state: State,
    collaboration: CollaborationHost,
    control: HostCollaborationHandle,
    input_details: (bool, bool),
    legacy_window_visibility: bool,
    window_choice: (bool, bool),
    single_display: (bool, bool),
    stage: (bool, bool),
    encode_failures: Option<EncodeFailures>,
    clipboards: Option<(Arc<FakeClipboard>, Arc<FakeClipboard>)>,
    trusted: bool,
    #[cfg(feature = "assist")]
    system: Option<Arc<ScreenLockBackend>>,
}

struct Peer {
    viewer: ViewerHandle,
    panel: HostHandle,
    participant: u64,
    input: Arc<Mutex<Vec<Action>>>,
    features: Option<FeatureHandle>,
    host_control: MessageSender,
    viewer_control: MessageSender,
    host_task: JoinHandle<kd_session::Result<kd_session::runtime::SessionEnd>>,
    viewer_task: JoinHandle<kd_session::Result<kd_session::runtime::SessionEnd>>,
}

#[derive(Default)]
struct AppCapabilities {
    windows: (bool, bool),
    multiple: (bool, bool),
    matching: bool,
}

impl Lab {
    fn new() -> Self {
        let (collaboration, control) = CollaborationHost::new();
        let runner = collaboration.clone();
        tokio::task::spawn_local(async move { runner.run().await });
        Self {
            state: Arc::default(),
            collaboration,
            control,
            input_details: (false, false),
            legacy_window_visibility: false,
            window_choice: (false, false),
            single_display: (false, false),
            stage: (false, false),
            encode_failures: None,
            clipboards: None,
            trusted: false,
            #[cfg(feature = "assist")]
            system: None,
        }
    }

    async fn join(&self, name: &str, supported: bool, input: bool, multi: bool) -> Peer {
        self.join_platform(name, supported, input, multi, Platform::Windows)
            .await
    }

    async fn join_platform(
        &self,
        name: &str,
        supported: bool,
        input: bool,
        multi: bool,
        platform: Platform,
    ) -> Peer {
        self.join_with_seamless(name, supported, input, multi, platform, (false, false))
            .await
    }

    async fn join_with_seamless(
        &self,
        name: &str,
        supported: bool,
        input: bool,
        multi: bool,
        platform: Platform,
        seamless: (bool, bool),
    ) -> Peer {
        self.join_with_app_features(
            name,
            supported,
            input,
            multi,
            platform,
            AppCapabilities {
                windows: seamless,
                ..Default::default()
            },
        )
        .await
    }

    async fn join_with_app_features(
        &self,
        name: &str,
        supported: bool,
        input: bool,
        multi: bool,
        platform: Platform,
        capabilities: AppCapabilities,
    ) -> Peer {
        let mut links = pair(MemoryOptions::default()).await;
        let actions = Arc::default();
        let mut resources = resources(Arc::clone(&actions), 320, 180);
        resources.capturer = Box::new(Displays::new(self.state.clone()));
        resources.encoders = Box::new(DesktopEncoders {
            state: self.state.clone(),
        });
        if let Some(faults) = &self.encode_failures {
            resources.encoders = faults.wrap(resources.encoders);
        }
        let mut host = host_hello(&*resources.encoders);
        host.platform = Platform::Macos as i32;
        if multi {
            advertise_multi_display(&mut host);
        }
        if capabilities.matching {
            advertise_match_window(&mut host);
        }
        advertise_app_view(&mut host);
        advertise_app_view_notifications(&mut host);
        if self.input_details.0 {
            advertise_app_view_input_details(&mut host);
        }
        if capabilities.multiple.0 {
            advertise_app_view_multi(&mut host);
        }
        if capabilities.windows.0 {
            advertise_app_view_windows(&mut host);
            advertise_app_view_window_visibility(&mut host);
        }
        if self.single_display.0 {
            advertise_app_view_single_display(&mut host);
        }
        host.app_view_window_choice &= self.window_choice.0;
        host.app_view_stage &= self.stage.0;
        if self.legacy_window_visibility {
            host.app_view_window_presence = false;
            host.app_view_window_subscription = false;
        }
        let mut grants = if input {
            vec![Permission::View, Permission::Input]
        } else {
            vec![Permission::View]
        };
        if self.clipboards.is_some() {
            grants.extend([
                Permission::ClipboardRead,
                Permission::ClipboardWrite,
                Permission::FileRead,
                Permission::FileWrite,
            ]);
        }
        let policy = policy(input);
        #[cfg(feature = "assist")]
        if self.system.is_some() {
            grants.push(Permission::Privacy);
        }
        policy.lock().unwrap().permissions = grants.clone();
        let mut viewer = viewer_hello(&grants);
        viewer.platform = platform as i32;
        if matches!(platform, Platform::Macos | Platform::Windows) {
            advertise_app_view_window_visibility(&mut viewer);
        }
        if capabilities.matching {
            advertise_match_window(&mut viewer);
        }
        if self.single_display.1 {
            advertise_app_view_single_display(&mut viewer);
        }
        if matches!(platform, Platform::Android | Platform::Ios) {
            let features = &mut viewer.capabilities.as_mut().unwrap().features;
            features.retain(|&feature| feature != Feature::MultiDisplay as i32);
        }
        viewer.app_view = supported;
        viewer.app_view_input_details = supported && self.input_details.1;
        viewer.app_view_windows &= capabilities.windows.1;
        viewer.app_view_window_choice &= self.window_choice.1;
        viewer.app_view_stage &= self.stage.1;
        viewer.app_view_multi &= capabilities.multiple.1;
        viewer.capabilities.as_mut().unwrap().codecs = vec![wire::Codec::Vp8 as i32];
        let host_ui = HostUi::default();
        let viewer_ui = ViewerUi::default();
        let (accepted, connected) = tokio::join!(
            links.host.authenticate_host(host, policy, &host_ui),
            links
                .viewer
                .authenticate_viewer(viewer, &viewer_ui, &mut links.viewer_cache),
        );
        accepted.unwrap();
        connected.unwrap();
        let host_control = links.host.control_sender();
        let viewer_control = links.viewer.control_sender();
        let (host, panel) = HostSession::new(links.host, resources, Box::new(host_ui)).unwrap();
        let host = host
            .with_collaboration(self.collaboration.clone(), name.into())
            .with_app_view(Box::new(Backend(
                self.state.clone(),
                Cell::default(),
                actions.clone(),
            )));
        let host = if capabilities.matching {
            host.with_match_window(Box::new(Matching(self.state.clone())))
        } else {
            host
        };
        let host = if self.trusted {
            host.with_disconnect_others()
        } else {
            host
        };
        let (viewer, handle, _) = ViewerSession::new(links.viewer).unwrap();
        let mut host_options = FeatureOptions::default();
        let mut viewer_options = FeatureOptions::default();
        let attach_features = self.clipboards.is_some() || self.legacy_window_visibility;
        if let Some((host_clipboard, viewer_clipboard)) = &self.clipboards {
            host_options.clipboard = Some(host_clipboard.clone());
            viewer_options.clipboard = Some(viewer_clipboard.clone());
        }
        #[cfg(feature = "assist")]
        let attach_features = if let Some(system) = self
            .system
            .clone()
            .or_else(|| attach_features.then(|| Arc::new(ScreenLockBackend::unlocked())))
        {
            host_options.system = system;
            true
        } else {
            false
        };
        let (host, viewer, features) = if attach_features {
            let (host, _) = host.with_features(host_options);
            let (viewer, features) = viewer.with_features(viewer_options);
            (host, viewer, Some(features))
        } else {
            (host, viewer, None)
        };
        let host_task = tokio::task::spawn_local(host.run());
        let viewer_task = tokio::task::spawn_local(viewer.run());
        let mut presence = handle.collaboration().unwrap().changes();
        let mut state = presence.latest();
        let participant = loop {
            if let Some(id) = state.self_id {
                break id;
            }
            state = presence.changed().await.unwrap();
        };
        Peer {
            viewer: handle,
            panel,
            participant,
            input: actions,
            features,
            host_control,
            viewer_control,
            host_task,
            viewer_task,
        }
    }

    async fn transfer(&self, peer: &Peer) {
        self.control
            .control(0, HostControl::Transfer(peer.participant))
            .await
            .unwrap();
        let mut state = peer.viewer.collaboration().unwrap().changes();
        while state.latest().holder_id != Some(peer.participant) {
            state.changed().await.unwrap();
        }
    }
}

#[cfg(feature = "assist")]
struct ScreenLockBackend {
    locked: watch::Sender<bool>,
    changes: watch::Sender<()>,
    privacy_leases: Arc<()>,
}

#[cfg(feature = "assist")]
impl ScreenLockBackend {
    fn unlocked() -> Self {
        Self {
            locked: watch::Sender::new(false),
            changes: watch::Sender::new(()),
            privacy_leases: Arc::new(()),
        }
    }
}

#[cfg(feature = "assist")]
impl kd_assist::system::SystemBackend for ScreenLockBackend {
    fn power(&self, _: kd_assist::system::PowerAction) -> kd_assist::Result<()> {
        Err(kd_assist::Error::Unsupported("test power backend"))
    }

    fn privacy(
        &self,
        block_input: bool,
    ) -> kd_assist::Result<Box<dyn kd_assist::system::PrivacyGuard>> {
        struct Guard {
            _lease: Arc<()>,
        }
        impl kd_assist::system::PrivacyGuard for Guard {}
        assert!(!block_input);
        Ok(Box::new(Guard {
            _lease: self.privacy_leases.clone(),
        }))
    }

    fn macos_screen_locked(&self) -> Option<bool> {
        Some(*self.locked.borrow())
    }

    fn macos_screen_lock_changes(&self) -> Option<watch::Receiver<()>> {
        Some(self.changes.subscribe())
    }
}

impl Peer {
    async fn start(&self) -> AppViewDisplay {
        assert_eq!(
            self.viewer.list_app_view_apps().await.unwrap()[0].id,
            APP_ID
        );
        self.viewer.start_app_view(APP_ID, MODE).await.unwrap()
    }

    async fn frame(&self, display: &AppViewDisplay) {
        let mut frames = self.viewer.frames_for_display(display.id);
        tokio::select! {
            () = async {
                loop {
                    let frame = frames.recv().await.expect("display frame stream closed");
                    if (frame.pixels.width, frame.pixels.height) == (display.width, display.height) {
                        break;
                    }
                }
            } => {},
            end = self.viewer.ended() => {
                panic!("session ended while waiting for a frame from display {}: {end:?}", display.id);
            }
        }
    }

    async fn close(self) {
        self.viewer.close(CloseReason::Normal).await.unwrap();
        self.host_task.await.unwrap().unwrap();
        self.viewer_task.await.unwrap().unwrap();
    }
}

async fn app_lab(exercise: impl Future<Output = ()>) {
    // Fill the process-wide decoder cache before any exercise starts its deadline.
    viewer_hello(&[Permission::View]);
    tokio::time::timeout(Duration::from_secs(25), LocalSet::new().run_until(exercise))
        .await
        .expect("application view exercise timed out");
}

async fn next_caret(events: &mut broadcast::Receiver<SessionEvent>) -> wire::AppViewCaret {
    loop {
        if let SessionEvent::AppViewCaret(caret) = events.recv().await.unwrap() {
            return caret;
        }
    }
}

#[test]
fn application_input_details_use_their_assigned_wire_fields() {
    use prost::Message;

    let hello = wire::Hello {
        app_view_input_details: true,
        ..Default::default()
    };
    assert_eq!(hello.encode_to_vec(), [0xd0, 0x36, 1]);
    for (payload, tag) in [
        (Payload::AppViewCaret(wire::AppViewCaret::default()), 0xa2),
        (Payload::AppViewFiles(wire::AppViewFiles::default()), 0xaa),
    ] {
        assert_eq!(
            wire::SessionMessage {
                payload: Some(payload)
            }
            .encode_to_vec(),
            [tag, 0x36, 0]
        );
    }
}

#[tokio::test]
async fn caret_uses_stage_pixels_or_the_parent_window_stream_with_backing_scale() {
    app_lab(async {
        for seamless in [false, true] {
            let mut lab = Lab::new();
            lab.input_details = (true, true);
            {
                let mut desk = lab.state.lock().unwrap();
                desk.stage_origin = Some(LogicalPoint {
                    x: -400.0,
                    y: 120.0,
                });
                desk.windows = vec![
                    window_at(41, -385.0, 144.0, 120.0, 90.0),
                    window_at(42, -380.0, 149.0, 60.0, 20.0),
                ];
                desk.parents
                    .insert(42, (41, wire::AppViewWindowKind::Popup));
            }
            let peer = lab
                .join_with_seamless(
                    "owner",
                    true,
                    true,
                    true,
                    Platform::Windows,
                    (seamless, seamless),
                )
                .await;
            let mut events = peer.viewer.subscribe();
            peer.viewer.list_app_view_apps().await.unwrap();
            let size = MatchWindowSize {
                hi_dpi: true,
                ..MODE
            };
            let app = if seamless {
                peer.viewer
                    .start_app_view_windows(APP_ID, size)
                    .await
                    .unwrap()
            } else {
                peer.viewer.start_app_view(APP_ID, size).await.unwrap()
            };
            assert_eq!(app.seamless, seamless);
            let expected_display = if seamless {
                peer.viewer
                    .app_view_windows_changes()
                    .wait_for(Option::is_some)
                    .await
                    .unwrap()
                    .as_ref()
                    .unwrap()
                    .windows
                    .iter()
                    .find(|window| window.window_id == 41)
                    .unwrap()
                    .stream_id
                    .unwrap()
            } else {
                app.id
            };
            {
                let mut desk = lab.state.lock().unwrap();
                desk.foreground = Some(application(PID));
                desk.caret.sample = Some((
                    42,
                    LogicalPoint {
                        x: -374.5,
                        y: 155.25,
                    },
                    (1.5, 12.5),
                ));
                desk.caret.changed = true;
            }
            // The root window starts 24 points below the stage origin.
            let (x, y) = if seamless { (21.0, 22.5) } else { (51.0, 70.5) };
            assert_eq!(
                next_caret(&mut events).await,
                wire::AppViewCaret {
                    app_view_id: app.app_view_id,
                    display_id: expected_display,
                    window_id: 42,
                    rect: Some(wire::AppViewCaretRect {
                        x,
                        y,
                        width: 3.0,
                        height: 25.0
                    }),
                }
            );
            peer.close().await;
        }
    })
    .await;
}

#[tokio::test]
async fn caret_sampling_respects_the_rate_limit_and_only_clears_a_previous_caret_once() {
    app_lab(async {
        let mut lab = Lab::new();
        lab.input_details = (true, true);
        let peer = lab.join("owner", true, true, true).await;
        let mut events = peer.viewer.subscribe();
        peer.start().await;
        let mut reads = {
            let mut desk = lab.state.lock().unwrap();
            desk.foreground = Some(application(PID));
            desk.caret.continuous = true;
            desk.caret.reads.subscribe()
        };
        {
            let samples = reads.wait_for(|samples| samples.len() >= 6).await.unwrap();
            // Thirty gaps of at least 34 ms keep 31 samples out of any one-second interval.
            assert!(
                samples
                    .windows(2)
                    .all(|pair| pair[1] - pair[0] >= Duration::from_millis(34))
            );
        }
        lab.state.lock().unwrap().caret.sample =
            Some((41, LogicalPoint { x: 40.0, y: 50.0 }, (0.0, 16.0)));
        // No empty caret should precede the first visible one.
        assert!(next_caret(&mut events).await.rect.is_some());
        lab.state.lock().unwrap().caret.sample = None;
        assert_eq!(next_caret(&mut events).await, wire::AppViewCaret::default());
        let after_clear = reads.borrow().len();
        reads
            .wait_for(|samples| samples.len() >= after_clear + 4)
            .await
            .unwrap();
        lab.state.lock().unwrap().caret.sample =
            Some((41, LogicalPoint { x: 45.0, y: 50.0 }, (0.0, 16.0)));
        // Any duplicate clear would arrive before the next visible caret.
        assert_eq!(next_caret(&mut events).await.rect.unwrap().x, 45.0);
        peer.close().await;
    })
    .await;
}

#[tokio::test]
async fn legacy_hello_ignores_unnegotiated_caret_and_files_in_both_directions() {
    app_lab(async {
        for details in [(true, false), (false, true)] {
            let mut lab = Lab::new();
            lab.input_details = details;
            lab.clipboards = Some((Arc::default(), Arc::default()));
            let peer = lab.join("owner", true, true, true).await;
            let app = peer.start().await;
            let mut events = peer.viewer.subscribe();
            {
                let mut desk = lab.state.lock().unwrap();
                desk.foreground = Some(application(PID));
                desk.caret.continuous = true;
                desk.caret.sample = Some((41, LogicalPoint { x: 40.0, y: 50.0 }, (0.0, 16.0)));
            }
            #[cfg(feature = "files")]
            {
                let features = peer.features.as_ref().unwrap();
                assert_eq!(features.app_view_file_permissions(), (false, false));
                assert!(matches!(
                    features.finish_app_view_files(1).await,
                    Err(Error::Unsupported(_))
                ));
            }
            let caret = Payload::AppViewCaret(wire::AppViewCaret {
                app_view_id: app.app_view_id,
                display_id: app.id,
                window_id: 41,
                rect: Some(wire::AppViewCaretRect {
                    x: 40.0,
                    y: 50.0,
                    width: 0.0,
                    height: 16.0,
                }),
            });
            let files = |id, action: wire::AppViewFilesAction| {
                Payload::AppViewFiles(wire::AppViewFiles {
                    id,
                    display_id: app.id,
                    action: action as i32,
                    files: vec![wire::AppViewFile {
                        name: "example.txt".into(),
                        size: 3,
                        ..Default::default()
                    }],
                    ..Default::default()
                })
            };
            for (sender, selection) in [
                (
                    &peer.host_control,
                    files(1, wire::AppViewFilesAction::Offer),
                ),
                (
                    &peer.viewer_control,
                    files(2, wire::AppViewFilesAction::Upload),
                ),
            ] {
                for payload in [caret.clone(), selection] {
                    sender
                        .send_wait(wire::SessionMessage {
                            payload: Some(payload),
                        })
                        .await
                        .unwrap();
                }
            }
            // The ordinary control reply follows the injected messages on both streams.
            assert_eq!(
                peer.viewer.list_app_view_apps().await.unwrap()[0].id,
                APP_ID
            );
            while let Ok(event) = events.try_recv() {
                assert!(!matches!(
                    event,
                    SessionEvent::AppViewCaret(_) | SessionEvent::AppViewFiles(_)
                ));
            }
            assert!(
                tokio::time::timeout(Duration::from_millis(100), next_caret(&mut events))
                    .await
                    .is_err()
            );
            assert!(lab.state.lock().unwrap().caret.reads.borrow().is_empty());
            peer.close().await;
        }
    })
    .await;
}

#[cfg(feature = "clipboard")]
#[tokio::test]
async fn single_window_and_seamless_sessions_sync_png_and_tiff_pixels_as_images() {
    use image::{DynamicImage, ImageFormat, Rgba, RgbaImage};
    use kd_clipboard::ClipboardContent;
    use std::{io::Cursor, sync::atomic::Ordering};

    app_lab(async {
        for seamless in [false, true] {
            let mut lab = Lab::new();
            let (host, viewer): (Arc<FakeClipboard>, Arc<FakeClipboard>) = Default::default();
            lab.clipboards = Some((host.clone(), viewer.clone()));
            lab.input_details = (true, true);
            lab.state.lock().unwrap().windows = vec![window_at(41, 40.0, 25.0, 200.0, 120.0)];
            let peer = lab
                .join_with_seamless(
                    "owner",
                    true,
                    true,
                    true,
                    Platform::Windows,
                    (seamless, seamless),
                )
                .await;
            let app = if seamless {
                open_seamless(&peer).await
            } else {
                peer.start().await
            };
            assert_eq!(app.seamless, seamless);
            peer.features
                .as_ref()
                .unwrap()
                .set_clipboard_enabled(true)
                .await
                .unwrap();
            wait_for(|| {
                host.watchers.load(Ordering::SeqCst) > 0
                    && viewer.watchers.load(Ordering::SeqCst) > 0
            })
            .await;

            for (source, destination, format, red) in [
                (&host, &viewer, ImageFormat::Tiff, 121),
                (&viewer, &host, ImageFormat::Png, 47),
            ] {
                let pixels =
                    RgbaImage::from_fn(3, 2, |x, y| Rgba([red, x as u8 * 80, y as u8 * 120, 150]));
                let mut encoded = Cursor::new(Vec::new());
                DynamicImage::ImageRgba8(pixels.clone())
                    .write_to(&mut encoded, format)
                    .unwrap();
                let png = if format == ImageFormat::Tiff {
                    kd_clipboard::formats::tiff_to_png(encoded.get_ref()).unwrap()
                } else {
                    encoded.into_inner()
                };
                source.external(vec![ClipboardContent::Image(png.clone())], None);
                wait_for(|| destination.contents() == [ClipboardContent::Image(png.clone())]).await;
                let contents = destination.contents();
                let [ClipboardContent::Image(received)] = contents.as_slice() else {
                    panic!("expected image")
                };
                assert_eq!(
                    image::load_from_memory_with_format(received, ImageFormat::Png)
                        .unwrap()
                        .into_rgba8(),
                    pixels
                );
            }
            peer.close().await;
        }
    })
    .await;
}

#[tokio::test]
async fn app_view_is_negotiated_only_when_both_peers_advertise_it() {
    app_lab(async {
        for (host_support, viewer_support) in [(true, true), (true, false), (false, true)] {
            let mut links = pair(MemoryOptions::default()).await;
            let resources = resources(Arc::default(), 320, 180);
            let mut host = host_hello(&*resources.encoders);
            host.platform = Platform::Macos as i32;
            if host_support {
                advertise_app_view(&mut host);
            }
            let mut viewer = viewer_hello(&[Permission::View]);
            viewer.platform = Platform::Windows as i32;
            viewer.app_view = false;
            if viewer_support {
                advertise_app_view(&mut viewer);
            }

            let host_ui = HostUi::default();
            let viewer_ui = ViewerUi::default();
            let (accepted, connected) = tokio::join!(
                links.host.authenticate_host(host, policy(false), &host_ui),
                links
                    .viewer
                    .authenticate_viewer(viewer, &viewer_ui, &mut links.viewer_cache),
            );
            accepted.unwrap();
            connected.unwrap();
            for link in [&links.host, &links.viewer] {
                let ready = link.ready().unwrap();
                assert!(ready.permissions.contains(&Permission::View));
                assert_eq!(
                    ready.negotiated.features.contains(&Feature::AppView),
                    host_support && viewer_support,
                    "host support: {host_support}, viewer support: {viewer_support}"
                );
            }
        }
    })
    .await;
}

#[tokio::test]
async fn app_view_activity_reaches_only_its_owner_and_stops_when_view_is_revoked() {
    app_lab(async {
        let lab = Lab::new();
        lab.state.lock().unwrap().activity.insert(
            PID,
            TestActivity {
                badge: "7".into(),
                ..Default::default()
            },
        );
        let owner = lab.join("owner", true, true, true).await;
        let other = lab.join("observer", true, false, true).await;
        lab.transfer(&owner).await;
        let mut owner_events = owner.viewer.subscribe();
        let mut other_events = other.viewer.subscribe();
        assert_eq!(lab.state.lock().unwrap().activity[&PID].reads, 0);

        owner.start().await;
        let mut notification_seen = false;
        let mut badge_seen = false;
        while !notification_seen || !badge_seen {
            match owner_events.recv().await.unwrap() {
                SessionEvent::AppViewNotification(notification) => {
                    assert_eq!(notification.app_name, "Browser");
                    assert_eq!(notification.title, "Application message");
                    assert_eq!(notification.body, "Example preview");
                    assert_eq!(notification.timestamp_ms, 1_800_000_000_000);
                    assert_eq!(notification.sequence, 1);
                    notification_seen = true;
                }
                SessionEvent::AppViewBadge(badge) => {
                    assert_eq!(badge.text, "7");
                    badge_seen = true;
                }
                _ => {}
            }
        }
        lab.state
            .lock()
            .unwrap()
            .activity
            .get_mut(&PID)
            .unwrap()
            .badge
            .clear();
        loop {
            match owner_events.recv().await.unwrap() {
                SessionEvent::AppViewBadge(badge) => {
                    assert!(badge.text.is_empty());
                    break;
                }
                SessionEvent::AppViewNotification(_) => panic!("duplicate notification"),
                _ => {}
            }
        }
        owner.panel.set_permissions(Vec::new()).await.unwrap();
        let mut app = owner.viewer.app_view_changes();
        app.wait_for(|s| s.display.is_none()).await.unwrap();
        let reads = lab.state.lock().unwrap().activity[&PID].reads;
        tokio::time::sleep(Duration::from_millis(600)).await;
        assert_eq!(lab.state.lock().unwrap().activity[&PID].reads, reads);
        for events in [&mut owner_events, &mut other_events] {
            while let Ok(event) = events.try_recv() {
                assert!(!matches!(
                    event,
                    SessionEvent::AppViewNotification(_) | SessionEvent::AppViewBadge(_)
                ));
            }
        }
        other.close().await;
        owner.close().await;
    })
    .await;
}

#[tokio::test]
async fn app_view_recovers_then_ends_with_a_reason_after_persistent_encode_failure() {
    app_lab(async {
        for (seamless, stage) in [(false, false), (true, false), (true, true)] {
            let deadline = Duration::from_secs(5);
            let faults = EncodeFailures::default();
            let mut lab = Lab::new();
            lab.encode_failures = Some(faults.clone());
            lab.stage = (stage, stage);
            lab.window_choice = (stage, stage);
            lab.state.lock().unwrap().windows = vec![window_at(41, 40.0, 30.0, 200.0, 120.0)];
            let peer = lab
                .join_with_seamless(
                    "owner",
                    true,
                    true,
                    true,
                    Platform::Windows,
                    (seamless, seamless),
                )
                .await;
            let viewer = &peer.viewer;
            let desktop = viewer.wait_displays().await.unwrap().displays[0].id;
            viewer.subscribe_displays(vec![desktop]).await.unwrap();
            let stream = if seamless {
                viewer.list_app_view_apps().await.unwrap();
                if stage {
                    viewer.start_app_view_selected(APP_ID, MODE, true, None).await.unwrap();
                } else {
                    viewer.start_app_view_windows(APP_ID, MODE).await.unwrap();
                }
                let mut changes = viewer.app_view_windows_changes();
                let inventory = changes.wait_for(Option::is_some).await.unwrap();
                let window = &inventory.as_ref().unwrap().windows[0];
                assert_eq!(window.stage_crop.is_some(), stage);
                window.stream_id.unwrap()
            } else {
                peer.start().await.id
            };
            let mut frames = viewer.frames_for_display(stream);
            let first = tokio::time::timeout(deadline, frames.recv())
                .await
                .unwrap_or_else(|_| panic!("no initial app picture (seamless={seamless}, stage={stage})"))
                .unwrap();
            let size = (first.pixels.width, first.pixels.height);
            let submit_window_frame = |index| {
                if seamless {
                    let state = lab.state.lock().unwrap();
                    let window_id = if stage { 0 } else { 41 };
                    let sender = state.window_frames[&window_id].upgrade().unwrap();
                    let frame = PatternCapturer::new(size.0, size.1).unwrap().frame_at(index);
                    assert!(sender.send_with_layout(frame, first.layout_generation));
                }
            };
            faults.timeout_next(size);
            submit_window_frame(1);
            let recovered = tokio::time::timeout(deadline, faults.recovered_keyframe(&mut frames))
                .await
                .unwrap_or_else(|_| panic!("no recovery keyframe (seamless={seamless}, stage={stage}, counts={:?})", faults.counts()));
            assert!(recovered > first.pixels.pts);
            assert_eq!(faults.counts(), (1, 1));
            assert_eq!(viewer.subscribed_displays(), [desktop, stream]);

            let mut events = viewer.subscribe();
            peer.host_control
                .send(wire::SessionMessage {
                    payload: Some(Payload::DisplayStreamFailure(wire::DisplayStreamFailure {
                        display_id: stream,
                        status: wire::DisplayStreamStatus::CaptureFailed.into(),
                    })),
                })
                .await
                .unwrap();
            tokio::time::timeout(deadline, async {
                while !matches!(events.recv().await.unwrap(), SessionEvent::DisplayStreamFailed(failure)
                    if failure.display_id == stream && failure.status() == wire::DisplayStreamStatus::CaptureFailed)
                {}
            })
            .await
            .expect("no app display failure event");
            assert_eq!(frames.latest().unwrap().pixels.pts, recovered);

            faults.fail_every_frame(size);
            submit_window_frame(2);
            let mut state = viewer.app_view_changes();
            tokio::time::timeout(deadline, state.wait_for(|state| {
                    state.display.is_none()
                        && state.end_reason == End::Failed
                        && state.failure == Some(Status::CaptureFailed)
                }))
            .await
            .unwrap_or_else(|_| panic!("app view did not end (seamless={seamless}, stage={stage}, counts={:?})", faults.counts()))
            .unwrap();
            assert_eq!(faults.counts(), (4, 3));
            assert_eq!(viewer.subscribed_displays(), [desktop]);
            assert!(viewer.frames_for_display(desktop).latest().is_some());
            peer.close().await;
        }
    })
    .await;
}

#[tokio::test]
async fn app_views_keep_the_desktop_subscription_and_encoder() {
    app_lab(async {
        for seamless in [false, true] {
            let lab = Lab::new();
            lab.state.lock().unwrap().windows = vec![window_at(41, 40.0, 30.0, 200.0, 120.0)];
            let peer = lab
                .join_with_seamless("owner", true, true, true, Platform::Macos, (true, true))
                .await;
            let physical = peer.viewer.wait_displays().await.unwrap().displays[0].id;
            peer.viewer
                .subscribe_displays(vec![physical])
                .await
                .unwrap();
            let mut desktop_frames = peer.viewer.frames_for_display(physical);
            desktop_frames.recv().await.unwrap();
            let keyframes = lab.state.lock().unwrap().physical_keyframes_requested;
            assert!(keyframes > 0);

            let stream = if seamless {
                assert_eq!(
                    peer.viewer.list_app_view_apps().await.unwrap()[0].id,
                    APP_ID
                );
                peer.viewer
                    .start_app_view_windows(APP_ID, MODE)
                    .await
                    .unwrap();
                peer.viewer
                    .app_view_windows_changes()
                    .wait_for(Option::is_some)
                    .await
                    .unwrap()
                    .as_ref()
                    .unwrap()
                    .windows[0]
                    .stream_id
                    .unwrap()
            } else {
                peer.start().await.id
            };
            peer.viewer.frames_for_display(stream).recv().await.unwrap();
            assert_eq!(peer.viewer.subscribed_displays(), [physical, stream]);
            let before_end = desktop_frames.recv().await.unwrap().pixels.pts;
            peer.viewer.end_app_view().await.unwrap();
            assert_eq!(peer.viewer.subscribed_displays(), [physical]);
            assert!(desktop_frames.recv().await.unwrap().pixels.pts > before_end);
            {
                let desktop = lab.state.lock().unwrap();
                assert_eq!(desktop.physical_captures, 1);
                assert_eq!(desktop.physical_capture_starts, 1);
                assert_eq!(desktop.physical_keyframes_requested, keyframes);
            }
            peer.close().await;
        }
    })
    .await;
}

#[tokio::test]
async fn selected_window_catalog_and_live_additions_are_scoped_to_the_view() {
    app_lab(async {
        let mut lab = Lab::new();
        lab.window_choice = (true, true);
        lab.state.lock().unwrap().windows = (41..=43)
            .map(|id| window_at(id, 40.0, 30.0, 200.0, 120.0))
            .collect();
        let peer = seamless_peer(&lab).await;
        let viewer = &peer.viewer;
        let desktop = viewer.wait_displays().await.unwrap().displays[0].id;
        viewer.subscribe_displays(vec![desktop]).await.unwrap();
        let mut state = viewer.app_view_changes();
        assert!(state.borrow().window_choice_supported);
        viewer.list_app_view_apps().await.unwrap();
        let catalog = viewer.list_app_view_choices(APP_ID).await.unwrap();
        assert_eq!(
            catalog
                .windows
                .iter()
                .map(|window| window.window_id)
                .collect::<Vec<_>>(),
            [41, 42, 43],
        );
        assert!(catalog.can_open_new_window);
        assert!(catalog.windows[0].frontmost);

        let select = |window_ids| wire::AppViewWindowSelection {
            window_ids,
            new_window: false,
        };
        assert!(matches!(
            viewer
                .start_app_view_selected(APP_ID, MODE, true, Some(select(vec![42, 42])))
                .await,
            Err(Error::AppView(Status::InvalidRequest))
        ));
        assert!(matches!(
            viewer
                .start_app_view_selected(APP_ID, MODE, true, Some(select(vec![999])))
                .await,
            Err(Error::AppView(Status::WindowNotFound))
        ));
        let view = viewer
            .start_app_view_selected(APP_ID, MODE, true, Some(select(vec![42])))
            .await
            .unwrap();
        let scope = view.app_view_id;
        let mut windows = viewer.app_view_windows_changes();
        let snapshot = windows
            .wait_for(Option::is_some)
            .await
            .unwrap()
            .clone()
            .unwrap();
        assert_eq!(snapshot.windows.len(), 1);
        assert_eq!(snapshot.windows[0].window_id, 42);
        let stream = snapshot.windows[0].stream_id.unwrap();
        assert_eq!(viewer.subscribed_displays(), [desktop, stream]);
        let other = |state: &kd_session::runtime::AppViewState| {
            state.window_catalogs.get(&scope).map(|catalog| {
                catalog
                    .windows
                    .iter()
                    .map(|window| window.window_id)
                    .collect::<Vec<_>>()
            })
        };
        state
            .wait_for(|state| other(state).as_deref() == Some(&[41, 43]))
            .await
            .unwrap();
        {
            let mut host = lab.state.lock().unwrap();
            host.windows[0].title = "Renamed".into();
            host.windows.push(window_at(44, 40.0, 30.0, 200.0, 120.0));
            host.publish_windows();
        }
        state
            .wait_for(|state| {
                state.window_catalogs[&scope]
                    .windows
                    .iter()
                    .any(|window| window.window_id == 41 && window.title == "Renamed")
            })
            .await
            .unwrap();
        assert_eq!(other(&state.borrow()).unwrap(), [41, 43, 44]);
        viewer
            .open_app_view_windows(scope, select(vec![43]))
            .await
            .unwrap();
        viewer
            .open_app_view_windows(
                scope,
                wire::AppViewWindowSelection {
                    new_window: true,
                    ..Default::default()
                },
            )
            .await
            .unwrap();
        let selected = windows
            .wait_for(|list| list.as_ref().is_some_and(|list| list.windows.len() == 3))
            .await
            .unwrap()
            .clone()
            .unwrap();
        assert_eq!(
            selected
                .windows
                .iter()
                .map(|window| window.window_id)
                .collect::<Vec<_>>(),
            [42, 43, 45]
        );
        assert_eq!(other(&state.borrow()).unwrap(), [41, 44]);
        let streams = selected
            .windows
            .iter()
            .filter_map(|window| window.stream_id)
            .collect();
        viewer.subscribe_displays(streams).await.unwrap();
        viewer.end_app_view_for(scope).await.unwrap();
        assert!(
            viewer.subscribed_displays().is_empty(),
            "the desktop was hidden"
        );
        assert!(state.borrow().window_catalogs.is_empty());
        peer.close().await;
    })
    .await;
}

#[tokio::test]
async fn either_legacy_peer_still_opens_the_entire_application() {
    app_lab(async {
        for capabilities in [(true, false), (false, true)] {
            let mut lab = Lab::new();
            lab.window_choice = capabilities;
            lab.state.lock().unwrap().windows = (41..=43)
                .map(|id| window_at(id, 40.0, 30.0, 200.0, 120.0))
                .collect();
            let peer = seamless_peer(&lab).await;
            assert!(
                !peer
                    .viewer
                    .app_view_changes()
                    .borrow()
                    .window_choice_supported
            );
            assert!(matches!(
                peer.viewer.list_app_view_choices(APP_ID).await,
                Err(Error::AppView(Status::Unsupported))
            ));
            let app = open_seamless(&peer).await;
            let mut windows = peer.viewer.app_view_windows_changes();
            assert_eq!(
                windows
                    .wait_for(Option::is_some)
                    .await
                    .unwrap()
                    .as_ref()
                    .unwrap()
                    .windows
                    .len(),
                3
            );
            peer.viewer.end_app_view_for(app.app_view_id).await.unwrap();
            peer.close().await;
        }
    })
    .await;
}

#[tokio::test]
async fn a_phone_shows_an_application_in_place_of_the_desktop_and_switches_its_windows() {
    app_lab(async {
        // The limit has room for the phone turned on its side.
        const UPRIGHT: MatchWindowSize = MatchWindowSize {
            width: 352,
            height: 480,
            max_width: 640,
            max_height: 640,
            hi_dpi: false,
        };
        let mut lab = Lab::new();
        lab.window_choice = (true, true);
        lab.single_display = (true, true);
        for platform in [Platform::Android, Platform::Ios] {
            lab.state.lock().unwrap().windows = (40..=42)
                .map(|id| window_at(id, 40.0, 30.0, 200.0, 120.0))
                .collect();
            let peer = lab
                .join_platform("phone", false, true, true, platform)
                .await;
            let viewer = &peer.viewer;
            let desktop = viewer.wait_displays().await.unwrap().displays[0].id;
            viewer.select_display(desktop).await.unwrap();
            viewer.frames_for_display(desktop).recv().await.unwrap();
            let state = viewer.app_view_changes();
            {
                let state = state.borrow();
                assert!(state.supported && state.window_choice_supported);
                assert!(!state.windows_supported && !state.multi_supported);
            }
            viewer.list_app_view_apps().await.unwrap();

            let app = viewer
                .start_app_view_selected(APP_ID, UPRIGHT, false, None)
                .await
                .unwrap();
            assert!(!app.seamless);
            assert_eq!(viewer.subscribed_displays(), [app.id]);
            peer.frame(&app).await;
            let mapping = state.borrow().key_mapping.unwrap();
            assert!(!mapping.applies, "phones send the Mac modifiers themselves");

            // While the phone shows another session, only the picture stops.
            let mut frames = viewer.frames_for_display(app.id);
            viewer.set_video_paused(true).await.unwrap();
            while tokio::time::timeout(Duration::from_millis(200), frames.recv())
                .await
                .is_ok()
            {}
            assert_eq!(viewer.subscribed_displays(), [app.id]);
            assert!(state.borrow().display.is_some());
            viewer.set_video_paused(false).await.unwrap();
            let frame = frames.recv().await.unwrap();
            assert_eq!(
                (frame.pixels.width, frame.pixels.height),
                (app.width, app.height)
            );

            // Turning the phone keeps the display and replaces its shape.
            let turned = viewer
                .resize_app_view(MatchWindowSize {
                    width: UPRIGHT.height,
                    height: UPRIGHT.width,
                    ..UPRIGHT
                })
                .await
                .unwrap();
            assert_eq!(turned.id, app.id);
            peer.frame(&turned).await;

            let choices = viewer.list_app_view_choices(APP_ID).await.unwrap();
            assert_eq!(choices.windows.len(), 3);
            viewer
                .open_app_view_windows(
                    app.app_view_id,
                    wire::AppViewWindowSelection {
                        window_ids: vec![42],
                        new_window: false,
                    },
                )
                .await
                .unwrap();
            assert!(
                lab.state.lock().unwrap().views[&PID]
                    .selected
                    .as_ref()
                    .unwrap()
                    .contains(&42)
            );

            // An application with a wide minimum size makes the host enlarge the display.
            let grown = MatchWindowSize {
                width: UPRIGHT.width + 64,
                height: UPRIGHT.height + 64,
                ..UPRIGHT
            };
            lab.state.lock().unwrap().stage_growth = Some(grown);
            let mut changes = viewer.app_view_changes();
            changes
                .wait_for(|state| {
                    state
                        .display
                        .as_ref()
                        .is_some_and(|display| display.width == grown.width)
                })
                .await
                .unwrap();
            let grown = changes.borrow().display.clone().unwrap();
            peer.frame(&grown).await;

            assert!(changes.borrow().quit_application_supported);
            viewer
                .operate_app_view_window(wire::AppViewWindowOperation {
                    action: wire::AppViewWindowAction::QuitApplication as i32,
                    ..Default::default()
                })
                .await
                .unwrap();
            assert!(
                lab.state
                    .lock()
                    .unwrap()
                    .steps
                    .contains(&Step::QuitRequested(PID))
            );

            if platform == Platform::Android {
                viewer.end_app_view().await.unwrap();
                assert_eq!(viewer.subscribed_displays(), [desktop]);
                peer.close().await;
            } else {
                // Losing the connection gives the windows back as well.
                peer.viewer_task.abort();
                peer.host_task.await.unwrap().unwrap();
            }
            let mut host = lab.state.lock().unwrap();
            assert!(host.views.is_empty());
            assert!(
                host.steps
                    .iter()
                    .any(|step| matches!(step, Step::Restored(_)))
            );
            host.steps.clear();
        }
    })
    .await;
}

#[tokio::test]
async fn a_failed_resize_restores_the_desktop_and_tells_the_phone_why() {
    app_lab(async {
        let mut lab = Lab::new();
        lab.window_choice = (true, true);
        lab.single_display = (true, true);
        lab.state.lock().unwrap().windows = vec![window_at(40, 40.0, 30.0, 200.0, 120.0)];
        let peer = lab
            .join_platform("phone", false, true, true, Platform::Android)
            .await;
        let viewer = &peer.viewer;
        let desktop = viewer.wait_displays().await.unwrap().displays[0].id;
        viewer.select_display(desktop).await.unwrap();
        viewer.frames_for_display(desktop).recv().await.unwrap();
        viewer.list_app_view_apps().await.unwrap();

        // The phone turns, or the host enlarges the display for a wide window.
        for requested in [true, false] {
            let app = viewer
                .start_app_view_selected(APP_ID, MODE, false, None)
                .await
                .unwrap();
            peer.frame(&app).await;
            let mut changes = viewer.app_view_changes();
            {
                let mut host = lab.state.lock().unwrap();
                host.steps.clear();
                host.fail_resize = true;
                host.stage_growth = (!requested).then_some(MODE);
            }
            if requested {
                assert!(matches!(
                    viewer.resize_app_view(MODE).await,
                    Err(Error::AppView(Status::CreationFailed))
                ));
            }
            let ended = changes
                .wait_for(|state| state.display.is_none())
                .await
                .unwrap()
                .clone();
            assert_eq!(ended.end_reason, End::Failed);
            assert_eq!(ended.failure, Some(Status::CreationFailed));
            assert_eq!(viewer.subscribed_displays(), [desktop]);
            viewer.frames_for_display(desktop).recv().await.unwrap();
            let mut host = lab.state.lock().unwrap();
            assert!(host.views.is_empty());
            assert!(
                host.steps
                    .iter()
                    .any(|step| matches!(step, Step::Restored(_)))
            );
            host.fail_resize = false;
        }
        peer.close().await;
    })
    .await;
}

#[tokio::test]
async fn an_older_peer_leaves_application_views_unavailable_to_a_phone() {
    app_lab(async {
        for single_display in [(false, true), (true, false)] {
            let mut lab = Lab::new();
            lab.single_display = single_display;
            let peer = lab
                .join_platform("phone", false, true, true, Platform::Android)
                .await;
            assert!(matches!(
                peer.viewer.list_app_view_choices(APP_ID).await,
                Err(Error::AppView(Status::Unsupported))
            ));
            peer.viewer
                .send_input(Payload::MouseMove(wire::MouseMove {
                    display_id: peer.viewer.wait_displays().await.unwrap().displays[0].id,
                    x: 1,
                    y: 1,
                }))
                .await
                .unwrap();
            assert!(lab.state.lock().unwrap().steps.is_empty());
            peer.close().await;
        }
    })
    .await;
}

#[tokio::test]
async fn a_phone_follows_the_caret_without_file_drag_support() {
    app_lab(async {
        let mut lab = Lab::new();
        lab.input_details = (true, false);
        lab.window_choice = (true, true);
        lab.single_display = (true, true);
        lab.state.lock().unwrap().windows = vec![window_at(41, 40.0, 30.0, 200.0, 120.0)];
        let peer = lab
            .join_platform("phone", false, true, true, Platform::Ios)
            .await;
        let mut events = peer.viewer.subscribe();
        peer.viewer.list_app_view_apps().await.unwrap();
        let app = peer
            .viewer
            .start_app_view_selected(APP_ID, MODE, false, None)
            .await
            .unwrap();
        {
            let mut desk = lab.state.lock().unwrap();
            desk.foreground = Some(application(PID));
            desk.caret.sample = Some((41, LogicalPoint { x: 60.0, y: 50.0 }, (2.0, 16.0)));
            desk.caret.changed = true;
        }
        let caret = next_caret(&mut events).await;
        assert_eq!((caret.display_id, caret.window_id), (app.id, 41));
        assert_eq!(caret.rect.unwrap().height, 16.0);
        peer.close().await;
    })
    .await;
}

#[tokio::test]
async fn opens_resizes_and_rebuilds_a_filtered_app_display_and_uses_live_pointer_origin() {
    app_lab(async {
        let lab = Lab::new();
        let peer = lab.join("owner", true, true, true).await;
        let original = peer.viewer.wait_displays().await.unwrap().displays[0].id;
        peer.viewer
            .subscribe_displays(vec![original])
            .await
            .unwrap();
        let display = peer.start().await;
        assert_eq!(peer.viewer.subscribed_displays(), [original, display.id]);
        let inventory = peer.viewer.wait_displays().await.unwrap();
        let app = inventory
            .displays
            .iter()
            .find(|item| item.id == display.id)
            .unwrap();
        assert_eq!(app.kind(), wire::DisplayKind::AppView);
        assert_eq!(app.name, "Browser");
        assert!(!app.primary);
        peer.frame(&display).await;

        let changed = peer
            .viewer
            .resize_app_view(MatchWindowSize {
                width: 384,
                height: 256,
                ..MODE
            })
            .await
            .unwrap();
        assert_eq!(changed.id, display.id);
        peer.frame(&changed).await;
        let rebuilt = peer
            .viewer
            .resize_app_view(MatchWindowSize {
                width: 800,
                height: 600,
                max_width: 1024,
                max_height: 768,
                hi_dpi: true,
            })
            .await
            .unwrap();
        assert_ne!(rebuilt.id, display.id);
        assert!(rebuilt.hi_dpi);
        assert_eq!(peer.viewer.subscribed_displays(), [original, rebuilt.id]);
        peer.frame(&rebuilt).await;
        lab.state
            .lock()
            .unwrap()
            .primary_app()
            .info
            .as_mut()
            .unwrap()
            .position_points = LogicalPoint { x: -900.0, y: 40.0 };
        peer.viewer
            .send_input(Payload::MouseMove(wire::MouseMove {
                display_id: rebuilt.id,
                x: 20,
                y: 30,
            }))
            .await
            .unwrap();
        wait_for(|| {
            peer.input
                .lock()
                .unwrap()
                .contains(&Action::MoveGlobal(-890.0, 55.0))
        })
        .await;

        peer.viewer.end_app_view().await.unwrap();
        assert_eq!(
            peer.viewer.app_view_changes().borrow().end_reason,
            End::Requested
        );
        assert_eq!(peer.viewer.subscribed_displays(), [original]);
        assert_eq!(
            lab.state.lock().unwrap().steps,
            [
                Step::Created(1),
                Step::CaptureStarted(1),
                Step::CaptureStopped(1),
                Step::Resized(1),
                Step::CaptureStarted(1),
                Step::CaptureStopped(1),
                Step::Rebuilt(2),
                Step::CaptureStarted(2),
                Step::CaptureStopped(2),
                Step::Restored(2),
                Step::Destroyed(2),
            ]
        );
        assert_eq!(lab.state.lock().unwrap().panel.last(), Some(&None));
        peer.close().await;
    })
    .await;
}

#[tokio::test]
async fn enforces_occupancy_and_control_and_shares_only_filtered_capture_with_negotiated_viewers() {
    app_lab(async {
        let lab = Lab::new();
        let owner = lab.join("owner", true, true, true).await;
        let first = owner.start().await;
        let other = lab.join("next", true, true, true).await;
        other.viewer.list_app_view_apps().await.unwrap();
        assert!(matches!(
            other.viewer.start_app_view(APP_ID, MODE).await,
            Err(Error::AppView(Status::Occupied))
        ));
        assert_eq!(
            other
                .viewer
                .app_view_changes()
                .borrow()
                .occupant_participant_id,
            Some(owner.participant)
        );
        assert!(matches!(
            other.viewer.take_over_app_view(APP_ID, MODE).await,
            Err(Error::AppView(Status::ControlRequired))
        ));
        let list = other.viewer.wait_displays().await.unwrap();
        let shared_id = list
            .displays
            .iter()
            .find(|display| display.kind() == wire::DisplayKind::AppView)
            .unwrap()
            .id;
        other
            .viewer
            .subscribe_displays(vec![shared_id])
            .await
            .unwrap();
        other
            .frame(&AppViewDisplay {
                id: shared_id,
                ..first
            })
            .await;
        assert_eq!(
            lab.state.lock().unwrap().steps,
            [Step::Created(1), Step::CaptureStarted(1)]
        );

        let legacy = lab.join("legacy", false, true, true).await;
        assert!(matches!(
            legacy.viewer.list_app_view_apps().await,
            Err(Error::AppView(Status::Unsupported))
        ));
        assert!(
            legacy
                .viewer
                .wait_displays()
                .await
                .unwrap()
                .displays
                .iter()
                .all(|display| display.kind() != wire::DisplayKind::AppView)
        );
        legacy.close().await;

        lab.transfer(&other).await;
        assert!(matches!(
            other.viewer.take_over_app_view(99, MODE).await,
            Err(Error::AppView(Status::AppNotFound))
        ));
        let (enumeration, release) = TestEnumeration::blocked();
        let mut progress = enumeration.progress.subscribe();
        lab.state.lock().unwrap().app_enumeration = Some(enumeration);
        let mut events = other.viewer.subscribe();
        let viewer = other.viewer.clone();
        let takeover =
            tokio::task::spawn_local(async move { viewer.take_over_app_view(APP_ID, MODE).await });
        progress
            .wait_for(|progress| progress.attempts == 1)
            .await
            .unwrap();
        // Deliver the removal of the old shared display while its replacement is pending.
        let mut displays = list;
        displays.displays.retain(|display| display.id != shared_id);
        other
            .host_control
            .send_wait(wire::SessionMessage {
                payload: Some(Payload::DisplayList(displays)),
            })
            .await
            .unwrap();
        while !matches!(
            events.recv().await.unwrap(),
            SessionEvent::Displays(displays) if displays.displays.iter().all(|display| display.id != shared_id)
        ) {}
        assert!(other.viewer.subscribed_displays().is_empty());
        lab.state.lock().unwrap().app_enumeration = None;
        release.send(()).unwrap();
        let replacement = takeover.await.unwrap().unwrap();
        let ended = owner
            .viewer
            .app_view_changes()
            .wait_for(|state| state.end_reason == End::TakenOver)
            .await
            .unwrap()
            .clone();
        assert!(ended.display.is_none());
        assert_eq!(ended.taken_over_by_participant_id, Some(other.participant));
        other.viewer.list_app_view_apps().await.unwrap();
        other.frame(&replacement).await;
        let steps = lab.state.lock().unwrap().steps.clone();
        assert_eq!(
            steps,
            [
                Step::Created(1),
                Step::CaptureStarted(1),
                Step::CaptureStopped(1),
                Step::Restored(1),
                Step::Destroyed(1),
                Step::Created(2),
                Step::CaptureStarted(2),
            ]
        );
        other.close().await;
        assert!(lab.state.lock().unwrap().views.is_empty());
        owner.close().await;
    })
    .await;
}

#[tokio::test]
async fn app_exit_panel_end_and_capture_failure_restore_the_desktop() {
    app_lab(async {
        let lab = Lab::new();
        let peer = lab.join("owner", true, true, false).await;
        let first = peer.start().await;
        peer.frame(&first).await;
        lab.state
            .lock()
            .unwrap()
            .primary_app()
            .exited
            .send_replace(true);
        peer.viewer
            .app_view_changes()
            .wait_for(|state| state.end_reason == End::AppExited)
            .await
            .unwrap();
        assert!(lab.state.lock().unwrap().views.is_empty());

        let second = peer.start().await;
        peer.frame(&second).await;
        peer.panel.end_app_view().await.unwrap();
        peer.viewer
            .app_view_changes()
            .wait_for(|state| state.end_reason == End::HostEnded)
            .await
            .unwrap();
        assert!(lab.state.lock().unwrap().views.is_empty());

        lab.state.lock().unwrap().fail_capture = true;
        assert!(matches!(
            peer.viewer.start_app_view(APP_ID, MODE).await,
            Err(Error::AppView(Status::CaptureFailed))
        ));
        assert!(lab.state.lock().unwrap().views.is_empty());
        peer.close().await;
    })
    .await;
}

#[tokio::test]
async fn twenty_second_app_enumeration_keeps_desktop_video_and_heartbeats_live() {
    viewer_hello(&[Permission::View]);
    tokio::time::timeout(
        Duration::from_secs(40),
        LocalSet::new().run_until(async {
            let lab = Lab::new();
            let peer = lab.join("owner", true, true, true).await;
            let desktop = peer.viewer.wait_displays().await.unwrap().displays[0].id;
            peer.viewer.subscribe_displays(vec![desktop]).await.unwrap();
            let mut frames = peer.viewer.frames_for_display(desktop);
            let mut previous_pts = frames.recv().await.unwrap().pixels.pts;
            peer.viewer.list_app_view_apps().await.unwrap();
            let (enumeration, release) = TestEnumeration::blocked();
            let mut enumeration_progress = enumeration.progress.subscribe();
            lab.state.lock().unwrap().app_enumeration = Some(enumeration.clone());
            let viewer = peer.viewer.clone();
            let opening =
                tokio::task::spawn_local(async move { viewer.start_app_view(APP_ID, MODE).await });
            enumeration_progress
                .wait_for(|progress| progress.attempts == 1)
                .await
                .unwrap();
            let generation = peer.viewer.take_diagnostics().unwrap().path_generation;
            for elapsed in [4, 8, 12, 16, 20] {
                let checkpoint = Instant::now();
                peer.viewer.take_diagnostics().unwrap();
                // Exercise the session timers while the capture worker is gated. Resume
                // before waiting for the OS-thread capture and encoder.
                tokio::time::pause();
                tokio::time::advance(Duration::from_secs(4)).await;
                tokio::time::resume();
                let mut received_frame = false;
                let mut replied = false;
                let progress = tokio::time::timeout(Duration::from_secs(3), async {
                    while !received_frame || !replied {
                        let frame = frames.recv().await.expect("desktop frame stream closed");
                        assert_eq!(frame.path_generation, generation);
                        if frame.decoded_at >= checkpoint && frame.pixels.pts > previous_pts {
                            previous_pts = frame.pixels.pts;
                            received_frame = true;
                        }
                        let diagnostics = peer.viewer.take_diagnostics().unwrap();
                        assert_eq!(diagnostics.path_generation, generation);
                        // Completed waits are drained by the first read. Both reads include
                        // a pending heartbeat, and no session task can run between them.
                        replied |= !diagnostics.heartbeat_max.is_zero()
                            && peer.viewer.take_diagnostics().unwrap().heartbeat_max.is_zero();
                    }
                })
                .await;
                assert!(
                    progress.is_ok(),
                    "enumeration checkpoint at {elapsed}s: desktop frame={received_frame}, heartbeat reply={replied}, session={:?}",
                    peer.viewer.end()
                );
                assert_eq!(enumeration_progress.borrow().completed, 0);
                assert!(!opening.is_finished());
            }
            release.send(()).unwrap();
            let display = opening.await.unwrap().unwrap();
            peer.frame(&display).await;
            assert_eq!(enumeration_progress.borrow().completed, 1);
            assert_eq!(
                peer.viewer.take_diagnostics().unwrap().path_generation,
                generation
            );
            peer.close().await;
        }),
    )
    .await
    .expect("application enumeration exercise timed out");
}

#[tokio::test]
async fn closing_app_view_cancels_enumeration_retries() {
    app_lab(async {
        let lab = Lab::new();
        let enumeration = TestEnumeration::new(
            Duration::from_millis(250),
            Err(CaptureError::Timeout("enumerating capture content")),
        );
        let mut progress = enumeration.progress.subscribe();
        lab.state.lock().unwrap().app_enumeration = Some(enumeration.clone());
        let peer = lab.join("owner", true, true, false).await;
        peer.start().await;
        progress
            .wait_for(|progress| progress.attempts >= 2)
            .await
            .unwrap();
        peer.viewer.end_app_view().await.unwrap();
        assert!(lab.state.lock().unwrap().views.is_empty());
        let stopped = *progress.borrow_and_update();
        assert_eq!(stopped.attempts, stopped.completed);
        assert!(
            tokio::time::timeout(Duration::from_millis(800), progress.changed())
                .await
                .is_err(),
            "enumeration continued after closing the application"
        );
        peer.close().await;
    })
    .await;
}

#[tokio::test]
async fn app_display_delivers_its_first_frame_after_repeated_enumeration_timeouts() {
    app_lab(async {
        let lab = Lab::new();
        let peer = multi_app_peer(&lab, "owner", (true, true)).await;
        let first = peer.start().await;
        let mut other_frames = peer.viewer.frames_for_display(first.id);
        let previous_pts = other_frames.recv().await.unwrap().pixels.pts;
        let enumeration = TestEnumeration::new(
            Duration::from_millis(200),
            Err(CaptureError::Timeout("enumerating capture content")),
        );
        let mut progress = enumeration.progress.subscribe();
        lab.state.lock().unwrap().app_enumeration = Some(enumeration.clone());
        let display = peer.viewer.start_app_view(SECOND_APP, MODE).await.unwrap();
        progress
            .wait_for(|progress| progress.completed >= 2)
            .await
            .unwrap();
        while other_frames.recv().await.unwrap().pixels.pts <= previous_pts {}
        lab.state.lock().unwrap().app_enumeration.take();
        peer.frame(&display).await;
        assert_eq!(peer.viewer.subscribed_displays(), [first.id, display.id]);
        peer.close().await;
    })
    .await;
}

#[cfg(feature = "assist")]
#[tokio::test]
async fn app_view_keeps_its_display_and_privacy_leases_through_screen_lock() {
    app_lab(async {
        let mut lab = Lab::new();
        let system = Arc::new(ScreenLockBackend::unlocked());
        lab.system = Some(system.clone());
        for multi in [false, true] {
            let peer = lab.join("owner", true, true, multi).await;
            let guest = lab.join("guest", true, true, multi).await;
            lab.transfer(&peer).await;
            let peer_features = peer.features.as_ref().unwrap();
            let guest_features = guest.features.as_ref().unwrap();
            let display = peer.start().await;
            peer.frame(&display).await;
            peer.viewer
                .focus_app_view_display(Some(display.id))
                .await
                .unwrap();
            peer_features.set_privacy(true, false).await.unwrap();
            guest_features.set_privacy(true, false).await.unwrap();
            assert_eq!(Arc::strong_count(&system.privacy_leases), 3);

            let mut events = peer.viewer.subscribe();
            system.locked.send_replace(true);
            system.changes.send_modify(|_| {});
            while !matches!(
                events.recv().await.unwrap(),
                SessionEvent::MacosScreenLocked(Some(true))
            ) {}
            assert_eq!(peer.viewer.macos_screen_locked(), Some(true));

            let info = lab.state.lock().unwrap().primary_app().info.take().unwrap();
            peer.input.lock().unwrap().clear();
            key(&peer.viewer, 4, wire::KeyState::Down).await;
            key(&peer.viewer, 4, wire::KeyState::Up).await;
            // The focus acknowledgement is ordered behind the keys on the input channel.
            peer.viewer
                .focus_app_view_display(Some(display.id))
                .await
                .unwrap();
            assert!(peer.input.lock().unwrap().is_empty());
            guest.close().await;
            assert_eq!(Arc::strong_count(&system.privacy_leases), 2);

            let mut availability = lab.state.lock().unwrap().availability_checked.subscribe();
            availability.changed().await.unwrap();
            assert_eq!(
                peer.viewer.app_view_changes().borrow().display.as_ref(),
                Some(&display)
            );

            let (native_id, mut recovery) = {
                let mut state = lab.state.lock().unwrap();
                state.primary_app().info = Some(info);
                state.fail_capture = true;
                (state.next_id, state.app_capture_result.subscribe())
            };
            let mut events = peer.viewer.subscribe();
            system.locked.send_replace(false);
            // Polling must recover even if macOS did not deliver the unlock notification.
            while !matches!(
                events.recv().await.unwrap(),
                SessionEvent::MacosScreenLocked(Some(false))
            ) {}
            recovery
                .wait_for(|&result| result == Some((native_id, false)))
                .await
                .unwrap();
            assert!(
                lab.state
                    .lock()
                    .unwrap()
                    .steps
                    .contains(&Step::CaptureStopped(native_id))
            );
            assert_eq!(
                peer.viewer.app_view_changes().borrow().display.as_ref(),
                Some(&display)
            );
            lab.state.lock().unwrap().fail_capture = false;
            recovery
                .wait_for(|&result| result == Some((native_id, true)))
                .await
                .unwrap();
            assert_eq!(
                lab.state
                    .lock()
                    .unwrap()
                    .steps
                    .iter()
                    .filter(|step| **step == Step::CaptureStarted(native_id))
                    .count(),
                2
            );
            key(&peer.viewer, 4, wire::KeyState::Down).await;
            key(&peer.viewer, 4, wire::KeyState::Up).await;
            peer.viewer
                .focus_app_view_display(Some(display.id))
                .await
                .unwrap();
            let usage = kd_input::HidUsage::keyboard(4);
            assert_eq!(
                peer.input.lock().unwrap().as_slice(),
                [Action::Key(usage, true), Action::Key(usage, false)]
            );
            peer_features.set_privacy(false, false).await.unwrap();
            assert_eq!(Arc::strong_count(&system.privacy_leases), 1);
            peer.close().await;
        }
    })
    .await;
}

#[tokio::test]
async fn checks_grants_host_setting_and_os_permissions_before_start() {
    app_lab(async {
        let lab = Lab::new();
        let readonly = lab.join("readonly", true, false, true).await;
        readonly.viewer.list_app_view_apps().await.unwrap();
        assert!(matches!(readonly.viewer.start_app_view(APP_ID, MODE).await, Err(Error::AppView(Status::InputDenied))));
        readonly.close().await;

        let peer = lab.join("owner", true, true, true).await;
        peer.viewer.list_app_view_apps().await.unwrap();
        for failure in [Status::Disabled, Status::ScreenRecordingDenied, Status::AccessibilityDenied] {
            lab.state.lock().unwrap().unavailable = Some(failure);
            assert!(matches!(peer.viewer.start_app_view(APP_ID, MODE).await, Err(Error::AppView(status)) if status == failure));
        }
        assert!(lab.state.lock().unwrap().steps.is_empty());
        peer.close().await;
    }).await;
}

const EDITOR: u32 = 50;
const TERMINAL: u32 = 51;
const AUTH: u32 = 52;

fn application(pid: u32) -> DesktopApplication {
    let name = match pid {
        EDITOR => "Editor",
        TERMINAL => "Terminal",
        AUTH => "SecurityAgent",
        PID => "Browser",
        SECOND_PID => "Editor sample",
        87 => "Notes sample",
        88 => "Terminal sample",
        pid if pid == std::process::id() => "Host",
        _ => "Notification Center",
    };
    DesktopApplication {
        pid,
        name: name.into(),
    }
}

fn visible_window(id: u64, pid: u32, layer: i32, x: f64) -> DesktopWindow {
    DesktopWindow {
        id,
        title: format!("Window {id}"),
        owner: application(pid),
        layer,
        visible: true,
        origin: LogicalPoint { x, y: 0.0 },
        size: (352.0, 240.0),
    }
}

fn notification_window(id: u64) -> DesktopWindow {
    let mut window = visible_window(id, 90, 8, 0.0);
    window.owner.name = "UserNotificationCenter".into();
    window.size = (260.0, 348.0);
    window
}

async fn next_notice(events: &mut broadcast::Receiver<SessionEvent>) -> AppViewNotice {
    loop {
        if let SessionEvent::AppViewNotice(notice) = events.recv().await.unwrap() {
            return notice;
        }
    }
}

async fn button(viewer: &ViewerHandle, state: wire::KeyState) {
    viewer
        .send_input(Payload::MouseButton(wire::MouseButton {
            button: wire::MouseButtonKind::Left as i32,
            state: state as i32,
        }))
        .await
        .unwrap();
}

async fn key(viewer: &ViewerHandle, usage_code: u32, state: wire::KeyState) {
    viewer
        .send_input(Payload::KeyEvent(wire::KeyEvent {
            usage_code,
            state: state as i32,
            mode: wire::KeyMode::Mapped as i32,
            ..Default::default()
        }))
        .await
        .unwrap();
}

async fn text(viewer: &ViewerHandle, text: &str) {
    viewer
        .send_input(Payload::TextInput(wire::TextInput { text: text.into() }))
        .await
        .unwrap();
}

#[tokio::test]
async fn baseline_notification_blocks_only_if_it_keeps_focus_after_activation() {
    use kd_input::MouseButton::Left;
    use wire::KeyState::{Down, Up};

    app_lab(async {
        let lab = Lab::new();
        let mut old_notification = notification_window(36);
        old_notification.layer = 1000;
        old_notification.origin.y = 50.0;
        {
            let mut desktop = lab.state.lock().unwrap();
            desktop.windows = vec![
                old_notification.clone(),
                visible_window(37, EDITOR, 0, 0.0),
                visible_window(38, PID, 0, -352.0),
            ];
            desktop.hit_follows_foreground = true;
        }
        let peer = lab.join("owner", true, true, true).await;
        let main = peer.viewer.wait_displays().await.unwrap().displays[0].id;
        let mut events = peer.viewer.subscribe();
        let app = peer.start().await;
        let focus = || peer.viewer.focus_app_view_display(Some(app.id));
        focus().await.unwrap();
        for (x, committed) in [(-320.0, "Hello"), (0.0, "中文")] {
            {
                let mut desktop = lab.state.lock().unwrap();
                desktop.windows[0].origin.x = x;
                desktop.foreground = Some(application(EDITOR));
                desktop.activations.clear();
            }
            peer.input.lock().unwrap().clear();
            peer.viewer
                .send_input(Payload::MouseMove(wire::MouseMove {
                    display_id: app.id,
                    x: 10,
                    y: 10,
                }))
                .await
                .unwrap();
            button(&peer.viewer, Down).await;
            button(&peer.viewer, Up).await;
            text(&peer.viewer, committed).await;
            let committed = Action::Text(committed.into());
            wait_for(|| peer.input.lock().unwrap().contains(&committed)).await;
            assert!(peer.input.lock().unwrap().ends_with(&[
                Action::Button(Left, true),
                Action::Button(Left, false),
                committed,
            ]));
            assert_eq!(lab.state.lock().unwrap().activations, [PID]);
        }
        assert!(
            tokio::time::timeout(Duration::from_millis(650), next_notice(&mut events))
                .await
                .is_err()
        );

        {
            let mut desktop = lab.state.lock().unwrap();
            desktop.foreground = Some(old_notification.owner);
            desktop.activation_stalled = true;
            desktop.activations.clear();
        }
        peer.input.lock().unwrap().clear();
        button(&peer.viewer, Down).await;
        button(&peer.viewer, Up).await;
        let notice = next_notice(&mut events).await;
        assert_eq!(notice.kind, AppViewNoticeKind::SystemWindow);
        assert_eq!(notice.owner, "UserNotificationCenter");
        assert_eq!(notice.display_id, Some(main));
        text(&peer.viewer, "blocked").await;
        focus().await.unwrap();
        assert!(peer.input.lock().unwrap().is_empty());
        assert_eq!(lab.state.lock().unwrap().activations, [PID; 6]);
        assert!(
            tokio::time::timeout(Duration::from_millis(650), next_notice(&mut events))
                .await
                .is_err()
        );

        lab.state.lock().unwrap().activation_stalled = false;
        text(&peer.viewer, "恢复").await;
        wait_for(|| {
            peer.input
                .lock()
                .unwrap()
                .contains(&Action::Text("恢复".into()))
        })
        .await;
        peer.close().await;
    })
    .await;
}

#[tokio::test]
async fn single_window_retries_activation_before_hit_testing_and_committing_text() {
    use kd_input::MouseButton::Left;
    use wire::KeyState::{Down, Up};

    app_lab(async {
        let lab = Lab::new();
        let peer = lab.join("owner", true, true, true).await;
        let app = peer.start().await;
        peer.viewer
            .focus_app_view_display(Some(app.id))
            .await
            .unwrap();
        peer.input.lock().unwrap().clear();
        {
            let mut desktop = lab.state.lock().unwrap();
            desktop.activations.clear();
            desktop.foreground = Some(application(EDITOR));
            desktop.activation_failures = 1;
            desktop.hit_follows_foreground = true;
        }
        peer.viewer
            .send_input(Payload::MouseMove(wire::MouseMove {
                display_id: app.id,
                x: 10,
                y: 10,
            }))
            .await
            .unwrap();
        button(&peer.viewer, Down).await;
        button(&peer.viewer, Up).await;
        wait_for(|| {
            peer.input
                .lock()
                .unwrap()
                .contains(&Action::Button(Left, false))
        })
        .await;
        assert!(
            peer.input
                .lock()
                .unwrap()
                .contains(&Action::Button(Left, true))
        );
        {
            let mut desktop = lab.state.lock().unwrap();
            assert_eq!(desktop.activations, [PID, PID]);
            desktop.activations.clear();
            desktop.foreground = Some(application(EDITOR));
            desktop.activation_failures = 1;
        }
        text(&peer.viewer, "中文").await;
        wait_for(|| {
            peer.input
                .lock()
                .unwrap()
                .contains(&Action::Text("中文".into()))
        })
        .await;
        assert_eq!(lab.state.lock().unwrap().activations, [PID, PID]);
        peer.close().await;
    })
    .await;
}

#[tokio::test]
async fn filters_covered_clicks_and_wheel_steps_and_keeps_button_edges_paired() {
    use kd_input::{MouseButton::Left, ScrollUnit};

    app_lab(async {
        let lab = Lab::new();
        let peer = lab.join("owner", true, true, true).await;
        let mut events = peer.viewer.subscribe();
        let app = peer.start().await;
        peer.viewer
            .focus_app_view_display(Some(app.id))
            .await
            .unwrap();
        {
            let mut desktop = lab.state.lock().unwrap();
            desktop.hit = Some(EDITOR);
            desktop.windows = vec![
                visible_window(10, EDITOR, i32::MAX - 18, 0.0),
                visible_window(11, PID, 0, 0.0),
            ];
        }
        peer.input.lock().unwrap().clear();
        peer.viewer
            .send_input(Payload::MouseMove(wire::MouseMove {
                display_id: app.id,
                x: 10,
                y: 10,
            }))
            .await
            .unwrap();
        button(&peer.viewer, wire::KeyState::Down).await;
        let wheel = Payload::MouseWheel(wire::MouseWheel {
            delta_y: 1.0,
            unit: wire::WheelUnit::Line as i32,
            ..Default::default()
        });
        peer.viewer.send_input(wheel.clone()).await.unwrap();
        peer.viewer
            .focus_app_view_display(Some(app.id))
            .await
            .unwrap();

        let blocked = next_notice(&mut events).await;
        assert_eq!(blocked.kind, AppViewNoticeKind::InputBlocked);
        assert_eq!(blocked.owner, "Editor");
        assert_eq!(blocked.display_id, Some(app.id));
        assert_eq!(
            *peer.input.lock().unwrap(),
            [Action::MoveGlobal(10.0, 10.0)]
        );

        // The listed overlay remains, but AX now hits the target through it.
        // The blocked press still has no matching injected release.
        lab.state.lock().unwrap().hit = Some(PID);
        button(&peer.viewer, wire::KeyState::Up).await;
        peer.viewer.send_input(wheel).await.unwrap();
        peer.viewer
            .focus_app_view_display(Some(app.id))
            .await
            .unwrap();
        assert_eq!(
            *peer.input.lock().unwrap(),
            [
                Action::MoveGlobal(10.0, 10.0),
                Action::Wheel(0.0, -1.0, ScrollUnit::Line)
            ]
        );

        // Recheck the up independently. An already-injected down is cancelled at its owner.
        button(&peer.viewer, wire::KeyState::Down).await;
        peer.viewer
            .focus_app_view_display(Some(app.id))
            .await
            .unwrap();
        lab.state.lock().unwrap().hit = Some(EDITOR);
        button(&peer.viewer, wire::KeyState::Up).await;
        peer.viewer
            .focus_app_view_display(Some(app.id))
            .await
            .unwrap();
        assert!(
            peer.input
                .lock()
                .unwrap()
                .ends_with(&[Action::Button(Left, true), Action::CancelButton(Left, PID)])
        );

        // When AX fails, the press and release still use the app screen's live geometry.
        {
            let mut desktop = lab.state.lock().unwrap();
            desktop.hit = None;
            desktop
                .primary_app()
                .info
                .as_mut()
                .unwrap()
                .position_points
                .x = -500.0;
            desktop.windows = vec![visible_window(11, PID, 0, -500.0)];
        }
        button(&peer.viewer, wire::KeyState::Down).await;
        button(&peer.viewer, wire::KeyState::Up).await;
        peer.viewer
            .focus_app_view_display(Some(app.id))
            .await
            .unwrap();
        assert!(peer.input.lock().unwrap().ends_with(&[
            Action::MoveGlobal(-490.0, 10.0),
            Action::Button(Left, true),
            Action::Button(Left, false)
        ]));
        if cfg!(target_os = "macos") {
            use kd_input::HidUsage;
            peer.input.lock().unwrap().clear();
            key(&peer.viewer, 0xe0, wire::KeyState::Down).await;
            button(&peer.viewer, wire::KeyState::Down).await;
            button(&peer.viewer, wire::KeyState::Up).await;
            key(&peer.viewer, 0xe0, wire::KeyState::Up).await;
            peer.viewer
                .focus_app_view_display(Some(app.id))
                .await
                .unwrap();
            let cmd = HidUsage::keyboard(0xe3);
            assert_eq!(
                *peer.input.lock().unwrap(),
                [
                    Action::Key(cmd, true),
                    Action::Button(Left, true),
                    Action::Button(Left, false),
                    Action::Key(cmd, false)
                ]
            );
        }
        peer.close().await;
    })
    .await;
}

#[tokio::test]
async fn remembers_foreground_by_display_and_guards_keys_and_committed_text() {
    app_lab(async {
        let lab = Lab::new();
        {
            let mut desktop = lab.state.lock().unwrap();
            desktop.second_screen = true;
            desktop.foreground = Some(application(EDITOR));
        }
        let peer = lab.join("owner", true, true, true).await;
        let displays = peer.viewer.wait_displays().await.unwrap().displays;
        let (main, second) = (displays[0].id, displays[1].id);
        let mut events = peer.viewer.subscribe();
        peer.viewer
            .focus_app_view_display(Some(main))
            .await
            .unwrap();
        assert!(lab.state.lock().unwrap().activations.is_empty());
        let app = peer.start().await;
        peer.viewer
            .focus_app_view_display(Some(second))
            .await
            .unwrap();
        lab.state.lock().unwrap().foreground = Some(application(TERMINAL));
        peer.viewer
            .focus_app_view_display(Some(app.id))
            .await
            .unwrap();
        assert_eq!(lab.state.lock().unwrap().foreground, Some(application(PID)));
        peer.viewer
            .focus_app_view_display(Some(main))
            .await
            .unwrap();
        assert_eq!(
            lab.state.lock().unwrap().foreground,
            Some(application(EDITOR))
        );
        peer.viewer
            .focus_app_view_display(Some(second))
            .await
            .unwrap();
        assert_eq!(
            lab.state.lock().unwrap().foreground,
            Some(application(TERMINAL))
        );
        peer.viewer.focus_app_view_display(None).await.unwrap();
        assert_eq!(
            lab.state.lock().unwrap().foreground,
            Some(application(TERMINAL))
        );

        peer.viewer
            .focus_app_view_display(Some(app.id))
            .await
            .unwrap();
        {
            let mut desktop = lab.state.lock().unwrap();
            desktop.foreground = Some(application(std::process::id()));
            desktop.windows = vec![visible_window(20, TERMINAL, i32::MAX - 18, 0.0)];
        }
        assert!(
            tokio::time::timeout(Duration::from_millis(1600), next_notice(&mut events))
                .await
                .is_err()
        );
        text(&peer.viewer, "你好").await;
        peer.viewer
            .focus_app_view_display(Some(app.id))
            .await
            .unwrap();
        assert_eq!(lab.state.lock().unwrap().foreground, Some(application(PID)));
        assert!(
            peer.input
                .lock()
                .unwrap()
                .contains(&Action::Text("你好".into()))
        );
        let foreground_changed_at = Instant::now();
        lab.state.lock().unwrap().foreground = Some(application(EDITOR));
        let changed = next_notice(&mut events).await;
        assert_eq!(changed.kind, AppViewNoticeKind::ForegroundChanged);
        assert_eq!(changed.owner, "Editor");
        assert!(foreground_changed_at.elapsed() >= Duration::from_secs(1));
        assert!(
            tokio::time::timeout(Duration::from_millis(650), next_notice(&mut events))
                .await
                .is_err()
        );

        {
            let mut desktop = lab.state.lock().unwrap();
            desktop.foreground = Some(application(AUTH));
            desktop.windows = vec![visible_window(21, AUTH, 1000, 0.0)];
            desktop.activations.clear();
            desktop.activation_stalled = true;
        }
        peer.input.lock().unwrap().clear();
        key(&peer.viewer, 0x04, wire::KeyState::Down).await;
        key(&peer.viewer, 0x04, wire::KeyState::Up).await;
        text(&peer.viewer, "blocked").await;
        peer.viewer
            .focus_app_view_display(Some(app.id))
            .await
            .unwrap();
        let activations = lab.state.lock().unwrap().activations.clone();
        assert!(!activations.is_empty() && activations.iter().all(|pid| *pid == PID));
        assert!(
            !peer
                .input
                .lock()
                .unwrap()
                .iter()
                .any(|action| matches!(action, Action::Key(..) | Action::Text(..)))
        );
        let system = next_notice(&mut events).await;
        assert_eq!(system.kind, AppViewNoticeKind::SystemWindow);
        assert_eq!(system.owner, "SecurityAgent");
        assert_eq!(system.display_id, Some(main));
        assert!(system.seq > changed.seq);

        peer.viewer.focus_app_view_display(None).await.unwrap();
        assert_eq!(
            lab.state.lock().unwrap().foreground,
            Some(application(AUTH))
        );

        // A sandboxed file panel can sit in front while the workspace still reports the app.
        {
            let mut desktop = lab.state.lock().unwrap();
            let mut file_panel = visible_window(22, 53, 0, 0.0);
            file_panel.owner.name = "Open and Save Panel Service".into();
            desktop.foreground = Some(application(PID));
            desktop.keyboard_focus = Some(file_panel.owner.clone());
            desktop.windows = vec![file_panel, visible_window(23, PID, 0, 0.0)];
        }
        peer.viewer
            .focus_app_view_display(Some(app.id))
            .await
            .unwrap();
        text(&peer.viewer, "file dialog blocked").await;
        peer.viewer
            .focus_app_view_display(Some(main))
            .await
            .unwrap();
        assert_eq!(lab.state.lock().unwrap().foreground, Some(application(PID)));
        assert!(
            !peer
                .input
                .lock()
                .unwrap()
                .contains(&Action::Text("file dialog blocked".into()))
        );
        let panel = loop {
            let notice = next_notice(&mut events).await;
            if notice.owner == "Open and Save Panel Service" {
                break notice;
            }
        };
        assert_eq!(panel.kind, AppViewNoticeKind::SystemWindow);
        peer.close().await;
    })
    .await;
}

#[tokio::test]
async fn desktop_typing_never_reaches_another_controllers_hidden_application() {
    app_lab(async {
        let lab = Lab::new();
        let owner = lab.join("Workstation", true, true, true).await;
        owner.start().await;
        let other = lab.join("Phone", false, true, true).await;
        lab.transfer(&other).await;
        {
            let mut desktop = lab.state.lock().unwrap();
            desktop.foreground = Some(application(PID));
            desktop.windows = vec![
                visible_window(30, PID, 0, -100.0),
                visible_window(31, EDITOR, 0, 0.0),
            ];
        }
        let typed = async |code: u32, value: &str| {
            other.input.lock().unwrap().clear();
            key(&other.viewer, code, wire::KeyState::Down).await;
            key(&other.viewer, code, wire::KeyState::Up).await;
            text(&other.viewer, value).await;
            // The wheel over the desktop still works, and marks the end of this batch.
            other
                .viewer
                .send_input(Payload::MouseWheel(wire::MouseWheel {
                    delta_y: 1.0,
                    unit: wire::WheelUnit::Line as i32,
                    ..Default::default()
                }))
                .await
                .unwrap();
            loop {
                let actions = other.input.lock().unwrap().clone();
                if actions
                    .iter()
                    .any(|action| matches!(action, Action::Wheel(..)))
                {
                    break actions
                        .into_iter()
                        .filter(|action| matches!(action, Action::Key(..) | Action::Text(_)))
                        .count();
                }
                tokio::task::yield_now().await;
            }
        };
        assert_eq!(typed(0x04, "hidden").await, 0);

        // A window of the same application on the shared desktop accepts typing.
        lab.state.lock().unwrap().windows[0].origin.x = 0.0;
        assert_eq!(typed(0x05, "visible").await, 3);

        // So does any other application.
        {
            let mut desktop = lab.state.lock().unwrap();
            desktop.windows[0].origin.x = -100.0;
            desktop.foreground = Some(application(EDITOR));
        }
        assert_eq!(typed(0x06, "editor").await, 3);
        other.close().await;
        owner.close().await;
    })
    .await;
}

#[tokio::test]
async fn a_trusted_controller_sees_what_others_use_and_ends_their_session() {
    app_lab(async {
        let mut lab = Lab::new();
        let owner = lab.join("Workstation", true, true, true).await;
        owner.start().await;
        let guest = lab.join("Guest", false, true, true).await;
        lab.trusted = true;
        let phone = lab.join("Phone", false, true, true).await;
        let (requests, mut requested) = tokio::sync::mpsc::unbounded_channel();
        lab.collaboration
            .on_disconnect(move |session, by| requests.send((session.to_owned(), by)).is_ok());

        let mut changes = phone.viewer.collaboration().unwrap().changes();
        let mut state = changes.latest();
        let used = loop {
            let used = state
                .participants
                .iter()
                .find(|other| other.id == owner.participant);
            if let Some(used) = used.filter(|used| !used.app_views.is_empty()) {
                break used.clone();
            }
            state = changes.changed().await.unwrap();
        };
        assert_eq!(state.can_disconnect, Some(true));
        assert_eq!(used.app_views, ["Browser"]);
        assert!(!used.window_match);
        for peer in [&owner, &guest] {
            let state = peer.viewer.collaboration().unwrap().changes().latest();
            assert_eq!(state.can_disconnect, Some(false));
            assert!(
                state
                    .participants
                    .iter()
                    .all(|other| other.app_views.is_empty())
            );
        }

        // The operator's lock does not protect it from a trusted controller.
        lab.transfer(&owner).await;
        let control = owner.viewer.collaboration().unwrap();
        control.set_locked(true).await.unwrap();
        for peer in [&owner, &guest] {
            let denied = peer
                .viewer
                .collaboration()
                .unwrap()
                .disconnect(phone.participant)
                .await;
            assert!(matches!(denied, Err(kd_session::Error::PermissionDenied)));
        }
        let access = phone.viewer.collaboration().unwrap();
        for unavailable in [phone.participant, 0] {
            assert!(access.disconnect(unavailable).await.is_err());
        }
        assert!(access.disconnect(999).await.is_err());
        assert!(requested.try_recv().is_err());
        access.disconnect(owner.participant).await.unwrap();
        let (session, by) = requested.recv().await.unwrap();
        assert_eq!(
            (session.as_str(), by.as_str()),
            ("Workstation", "Viewer One")
        );

        owner.panel.disconnect_by(by.clone()).await.unwrap();
        let end = kd_session::runtime::SessionEnd::DisconnectedBy(by);
        assert_eq!(owner.viewer.ended().await, end);
        assert_eq!(owner.host_task.await.unwrap().unwrap(), end);
        assert_eq!(owner.viewer_task.await.unwrap().unwrap(), end);
        while changes.latest().participants.len() > 3 {
            changes.changed().await.unwrap();
        }
        assert!(lab.state.lock().unwrap().views.is_empty());
        phone.close().await;
        guest.close().await;
    })
    .await;
}

#[tokio::test]
async fn polls_all_displays_and_delivers_each_system_window_once() {
    app_lab(async {
        let lab = Lab::new();
        let old_notification = notification_window(29);
        let hidden_notification = notification_window(35);
        {
            let mut desktop = lab.state.lock().unwrap();
            desktop.windows = vec![old_notification.clone(), notification_window(30)];
            desktop.hidden_windows = vec![hidden_notification.clone()];
        }
        let peer = lab.join("owner", true, true, false).await;
        let main = peer.viewer.wait_displays().await.unwrap().displays[0].id;
        let mut events = peer.viewer.subscribe();
        let app = peer.start().await;
        let mut small_banner = notification_window(32);
        small_banner.size.1 = 55.0;
        lab.state.lock().unwrap().windows = vec![
            old_notification,
            hidden_notification,
            // A different owner may use a window number present in the baseline.
            visible_window(30, AUTH, 1000, 0.0),
            visible_window(31, AUTH, 1000, -352.0),
            small_banner,
            visible_window(33, EDITOR, i32::MAX - 18, 0.0),
        ];
        let first = next_notice(&mut events).await;
        let second = next_notice(&mut events).await;
        assert_eq!(first.kind, AppViewNoticeKind::SystemWindow);
        assert_eq!(second.kind, AppViewNoticeKind::SystemWindow);
        assert_eq!(first.display_id, Some(main), "{first:?}");
        assert_eq!(second.display_id, Some(app.id), "{first:?}, {second:?}");
        assert_eq!(second.seq, first.seq + 1);

        lab.state
            .lock()
            .unwrap()
            .windows
            .push(notification_window(34));
        let third = next_notice(&mut events).await;
        assert_eq!(third.kind, AppViewNoticeKind::SystemWindow);
        assert_eq!(third.owner, "UserNotificationCenter");
        assert_eq!(third.seq, second.seq + 1);
        assert_eq!(third.display_id, Some(main));

        peer.viewer
            .resize_app_view(MatchWindowSize { width: 384, ..MODE })
            .await
            .unwrap_or_else(|error| {
                panic!("resize failed: {error:?}, session={:?}", peer.viewer.end())
            });
        // Earlier windows precede the new one in the same snapshot.
        let mut new_window = visible_window(36, AUTH, 1000, 0.0);
        new_window.owner.name = "AuthorizationHost".into();
        lab.state.lock().unwrap().windows.push(new_window);
        let after_resize = next_notice(&mut events).await;
        assert_eq!(after_resize.kind, AppViewNoticeKind::SystemWindow);
        assert_eq!(after_resize.owner, "AuthorizationHost");
        assert_eq!(after_resize.seq, third.seq + 1);

        peer.viewer.end_app_view().await.unwrap();
        peer.start().await;
        let mut new_window = visible_window(37, AUTH, 1000, 0.0);
        new_window.owner.name = "Open and Save Panel Service".into();
        lab.state.lock().unwrap().windows.push(new_window);
        let after_restart = next_notice(&mut events).await;
        assert_eq!(after_restart.kind, AppViewNoticeKind::SystemWindow);
        assert_eq!(after_restart.owner, "Open and Save Panel Service");
        assert_eq!(after_restart.seq, after_resize.seq + 1);
        peer.close().await;
    })
    .await;
}

#[tokio::test]
async fn single_window_click_keeps_the_menu_bar_in_capture_coordinates() {
    use kd_input::MouseButton::Left;

    app_lab(async {
        let lab = Lab::new();
        let peer = lab.join("owner", true, true, true).await;
        peer.viewer.list_app_view_apps().await.unwrap();
        let app = peer
            .viewer
            .start_app_view(
                APP_ID,
                MatchWindowSize {
                    width: 800,
                    height: 600,
                    max_width: 800,
                    max_height: 600,
                    hi_dpi: false,
                },
            )
            .await
            .unwrap();
        peer.viewer
            .focus_app_view_display(Some(app.id))
            .await
            .unwrap();
        let mut window = window_at(41, 3648.0, 30.0, 800.0, 570.0);
        {
            let mut desktop = lab.state.lock().unwrap();
            desktop.primary_app().info.as_mut().unwrap().position_points =
                LogicalPoint { x: 3648.0, y: 0.0 };
            desktop.windows = vec![window.clone()];
            desktop.hit = Some(PID);
        }
        peer.input.lock().unwrap().clear();
        peer.viewer
            .send_input(Payload::MouseMove(wire::MouseMove {
                display_id: app.id,
                x: 400,
                y: 318,
            }))
            .await
            .unwrap();
        wait_for(|| {
            peer.input
                .lock()
                .unwrap()
                .contains(&Action::MoveGlobal(4048.0, 318.0))
        })
        .await;

        // Shift the display and its window after motion, before the button arrives.
        window.origin.y -= 40.0;
        {
            let mut desktop = lab.state.lock().unwrap();
            desktop
                .primary_app()
                .info
                .as_mut()
                .unwrap()
                .position_points
                .y -= 40.0;
            desktop.windows[0] = window.clone();
        }
        button(&peer.viewer, wire::KeyState::Down).await;
        button(&peer.viewer, wire::KeyState::Up).await;
        wait_for(|| {
            peer.input
                .lock()
                .unwrap()
                .contains(&Action::Button(Left, false))
        })
        .await;
        let actions = peer.input.lock().unwrap().clone();
        let [
            Action::MoveGlobal(x, y),
            Action::Button(Left, true),
            Action::Button(Left, false),
        ] = &actions[actions.len() - 3..]
        else {
            panic!("unexpected click actions: {actions:?}");
        };
        assert_eq!((*x, *y), (4048.0, 278.0));
        assert_eq!((*x - window.origin.x, *y - window.origin.y), (400.0, 288.0));
        assert_eq!(window.size.1 - (*y - window.origin.y), 282.0);
        peer.close().await;
    })
    .await;
}

#[tokio::test]
async fn host_mapping_lives_for_this_app_run_and_focus_switch_releases_inputs() {
    use kd_input::HidUsage;
    let hid = HidUsage::keyboard;

    app_lab(async {
        let lab = Lab::new();
        let peer = lab.join("owner", true, true, true).await;
        let main = peer.viewer.wait_displays().await.unwrap().displays[0].id;
        let app = peer.start().await;
        let mapping = peer.viewer.app_view_changes().borrow().key_mapping.unwrap();
        assert!(mapping.default && mapping.enabled);
        assert_eq!(mapping.applies, cfg!(target_os = "macos"));
        peer.viewer
            .focus_app_view_display(Some(app.id))
            .await
            .unwrap();
        peer.input.lock().unwrap().clear();
        key(&peer.viewer, 0xe0, wire::KeyState::Down).await;
        key(&peer.viewer, 0x04, wire::KeyState::Down).await;
        key(&peer.viewer, 0x04, wire::KeyState::Up).await;
        peer.viewer.focus_app_view_display(None).await.unwrap();
        let actual_modifier = if mapping.applies { 0xe3 } else { 0xe0 };
        assert_eq!(
            *peer.input.lock().unwrap(),
            [
                Action::Key(hid(actual_modifier), true),
                Action::Key(hid(4), true),
                Action::Key(hid(4), false),
                Action::Release
            ]
        );
        key(&peer.viewer, 0xe0, wire::KeyState::Up).await;
        peer.viewer
            .focus_app_view_display(Some(main))
            .await
            .unwrap();
        assert!(
            !peer
                .input
                .lock()
                .unwrap()
                .contains(&Action::Key(hid(actual_modifier), false))
        );

        let changed = peer.viewer.set_app_view_key_mapping(false).await.unwrap();
        assert!(!changed.enabled && changed.default);
        let resized = peer
            .viewer
            .resize_app_view(MatchWindowSize { width: 384, ..MODE })
            .await
            .unwrap();
        assert_eq!(resized.id, app.id);
        assert!(
            !peer
                .viewer
                .app_view_changes()
                .borrow()
                .key_mapping
                .unwrap()
                .enabled
        );
        peer.viewer.end_app_view().await.unwrap();
        assert!(
            peer.viewer
                .app_view_changes()
                .borrow()
                .key_mapping
                .is_none()
        );
        peer.start().await;
        assert!(
            peer.viewer
                .app_view_changes()
                .borrow()
                .key_mapping
                .unwrap()
                .enabled
        );
        peer.close().await;

        let mac = lab
            .join_platform("mac", true, true, false, Platform::Macos)
            .await;
        mac.start().await;
        assert!(
            !mac.viewer
                .app_view_changes()
                .borrow()
                .key_mapping
                .unwrap()
                .applies
        );
        mac.close().await;
    })
    .await;
}

#[tokio::test]
async fn local_recovery_completes_the_application_session() {
    app_lab(async {
        let lab = Lab::new();
        let peer = lab.join("owner", true, true, false).await;
        peer.start().await;
        lab.state
            .lock()
            .unwrap()
            .primary_app()
            .restored
            .send_replace(true);
        peer.viewer
            .app_view_changes()
            .wait_for(|state| state.end_reason == End::HostEnded)
            .await
            .unwrap();
        assert!(lab.state.lock().unwrap().views.is_empty());
        peer.close().await;
    })
    .await;
}

#[tokio::test]
async fn still_windows_survive_missing_stage_geometry_and_recovery_is_per_app() {
    app_lab(async {
        let lab = Lab::new();
        let mut second_window = window_at(42, 50.0, 30.0, 200.0, 120.0);
        second_window.owner = application(SECOND_PID);
        lab.state.lock().unwrap().windows =
            vec![window_at(41, 40.0, 25.0, 200.0, 120.0), second_window];
        let peer = multi_app_peer(&lab, "Owner", (true, true)).await;
        let viewer = &peer.viewer;
        viewer.list_app_view_apps().await.unwrap();
        let first = viewer.start_app_view_windows(APP_ID, MODE).await.unwrap();
        let second = viewer
            .start_app_view_windows(SECOND_APP, MODE)
            .await
            .unwrap();
        let mut lists = viewer.app_view_window_lists();
        let (first_stream, second_stream) = {
            let lists = lists
                .wait_for(|lists| {
                    [first.app_view_id, second.app_view_id].iter().all(|id| {
                        lists.get(id).is_some_and(|layout| {
                            layout
                                .windows
                                .iter()
                                .any(|window| window.stream_id.is_some())
                        })
                    })
                })
                .await
                .unwrap();
            let stream = |id| lists[&id].windows[0].stream_id.unwrap();
            (stream(first.app_view_id), stream(second.app_view_id))
        };
        let mut first_frames = viewer.frames_for_display(first_stream);
        let mut second_frames = viewer.frames_for_display(second_stream);
        first_frames.recv().await.unwrap();
        let before = second_frames.recv().await.unwrap();
        // Both fake capturers leave their channels open after their one static frame.
        // The host layout tick also sees a transient gap in the first stage's properties.
        lab.state.lock().unwrap().primary_app().info = None;
        tokio::time::sleep(Duration::from_millis(1250)).await;

        let mut state = viewer.app_view_changes();
        assert_eq!(
            state.borrow().views[&first.app_view_id].display.as_ref(),
            Some(&first)
        );
        assert_eq!(
            state.borrow().views[&second.app_view_id].display.as_ref(),
            Some(&second)
        );
        lab.state
            .lock()
            .unwrap()
            .primary_app()
            .restored
            .send_replace(true);
        state
            .wait_for(|state| state.views[&first.app_view_id].end_reason == End::HostEnded)
            .await
            .unwrap();
        assert_eq!(
            state.borrow().views[&second.app_view_id].display.as_ref(),
            Some(&second)
        );
        viewer
            .report_app_view_window_visibility(42, second_stream, false)
            .await
            .unwrap();
        viewer
            .report_app_view_window_visibility(42, second_stream, true)
            .await
            .unwrap();
        assert!(second_frames.recv().await.unwrap().pixels.pts > before.pixels.pts);
        peer.close().await;
    })
    .await;
}

#[tokio::test]
async fn stage_growth_republishes_the_replacement_and_resumes_capture_without_a_request() {
    app_lab(async {
        let mut lab = Lab::new();
        lab.stage = (true, true);
        lab.window_choice = (true, true);
        lab.state.lock().unwrap().windows = vec![window_at(41, 40.0, 25.0, 200.0, 120.0)];
        let peer = multi_app_peer(&lab, "Owner", (true, true)).await;
        let viewer = &peer.viewer;
        viewer.list_app_view_apps().await.unwrap();
        let app = viewer
            .start_app_view_selected(
                APP_ID,
                MODE,
                true,
                Some(wire::AppViewWindowSelection {
                    window_ids: vec![41],
                    new_window: false,
                }),
            )
            .await
            .unwrap();
        let mut lists = viewer.app_view_window_lists();
        let crop = |lists: &std::collections::BTreeMap<u64, wire::AppViewWindows>| {
            let window = lists.get(&app.app_view_id)?.windows.first()?;
            Some((window.stream_id?, window.stage_crop?.layout_generation))
        };
        let (stream, generation) =
            crop(&lists.wait_for(|lists| crop(lists).is_some()).await.unwrap()).unwrap();
        let mut frames = viewer.frames_for_display(stream);
        frames.recv().await.unwrap();

        let size = MatchWindowSize {
            width: MODE.width + 64,
            ..MODE
        };
        lab.state.lock().unwrap().stage_growth = Some(size);
        let mut state = viewer.app_view_changes();
        state
            .wait_for(|state| {
                state
                    .views
                    .get(&app.app_view_id)
                    .and_then(|view| view.display.as_ref())
                    .is_some_and(|display| display.id != app.id && display.width == size.width)
            })
            .await
            .unwrap();
        let (stream, replacement_generation) = crop(
            &lists
                .wait_for(|lists| crop(lists).is_some_and(|(_, current)| current > generation))
                .await
                .unwrap(),
        )
        .unwrap();
        let mut frames = viewer.frames_for_display(stream);
        while frames.recv().await.unwrap().layout_generation != replacement_generation {}
        assert_eq!(
            lab.state
                .lock()
                .unwrap()
                .steps
                .iter()
                .filter(|step| matches!(step, Step::Rebuilt(_)))
                .count(),
            1
        );
        viewer.end_app_view_for(app.app_view_id).await.unwrap();
        peer.close().await;
    })
    .await;
}

async fn seamless_peer(lab: &Lab) -> Peer {
    lab.join_with_seamless("owner", true, true, true, Platform::Windows, (true, true))
        .await
}

async fn open_seamless(peer: &Peer) -> AppViewDisplay {
    assert_eq!(
        peer.viewer.list_app_view_apps().await.unwrap()[0].id,
        APP_ID
    );
    peer.viewer
        .start_app_view_windows(APP_ID, MODE)
        .await
        .unwrap()
}

async fn select_app_windows(peer: &Peer, app_view_id: u64, windows: Vec<u64>, subscribed: bool) {
    peer.viewer_control
        .send_wait(wire::SessionMessage {
            payload: Some(Payload::SubscribeDisplays(wire::SubscribeDisplays {
                app_view_windows: Some(wire::AppViewWindowSubscription {
                    app_view_id,
                    window_ids: windows,
                    subscribed,
                }),
                ..Default::default()
            })),
        })
        .await
        .unwrap();
    // The list round trip follows the subscription update on Control.
    peer.viewer.list_app_view_apps().await.unwrap();
}

#[tokio::test]
async fn closed_local_windows_release_and_rejoin_video_during_window_matching() {
    app_lab(async {
        let lab = Lab::new();
        lab.state.lock().unwrap().windows = vec![window_at(41, 40.0, 30.0, 200.0, 120.0)];
        let peer = lab
            .join_with_app_features(
                "owner",
                true,
                true,
                true,
                Platform::Windows,
                AppCapabilities {
                    windows: (true, true),
                    multiple: (true, true),
                    matching: true,
                },
            )
            .await;
        let viewer = &peer.viewer;
        let desktop = viewer.wait_displays().await.unwrap().displays[0].id;
        viewer.subscribe_displays(vec![desktop]).await.unwrap();
        let matched = viewer.start_match_window(MATCH_MODE).await.unwrap();
        let app = open_seamless(&peer).await;
        let mut windows = viewer.app_view_windows_changes();
        let old_stream = windows
            .wait_for(Option::is_some)
            .await
            .unwrap()
            .as_ref()
            .unwrap()
            .windows[0]
            .stream_id
            .unwrap();
        assert_eq!(viewer.subscribed_displays(), [matched.id, old_stream]);
        viewer.frames_for_display(old_stream).recv().await.unwrap();
        viewer.subscribe_displays(vec![matched.id]).await.unwrap();
        viewer.list_app_view_apps().await.unwrap();
        assert_eq!(viewer.subscribed_displays(), [matched.id, old_stream]);

        select_app_windows(&peer, app.app_view_id, vec![41], false).await;
        assert_eq!(viewer.subscribed_displays(), [matched.id]);
        assert_eq!(
            windows.borrow().as_ref().unwrap().windows[0].stream_id,
            None
        );
        peer.viewer_control
            .send_wait(wire::SessionMessage {
                payload: Some(Payload::SubscribeDisplays(wire::SubscribeDisplays {
                    display_ids: vec![matched.id, old_stream],
                    ..Default::default()
                })),
            })
            .await
            .unwrap();
        viewer.list_app_view_apps().await.unwrap();
        assert_eq!(viewer.subscribed_displays(), [matched.id]);
        assert_eq!(lab.state.lock().unwrap().windows.len(), 1);

        {
            let mut desktop = lab.state.lock().unwrap();
            desktop
                .windows
                .push(window_at(42, 54.0, 35.0, 180.0, 110.0));
            desktop.publish_windows();
        }
        let new_stream = windows
            .wait_for(|s| s.as_ref().is_some_and(|s| s.windows.len() == 2))
            .await
            .unwrap()
            .as_ref()
            .unwrap()
            .windows[1]
            .stream_id
            .unwrap();
        assert_eq!(viewer.subscribed_displays(), [matched.id, new_stream]);
        viewer.frames_for_display(new_stream).recv().await.unwrap();

        select_app_windows(&peer, app.app_view_id, vec![41], true).await;
        let reopened = windows.borrow().as_ref().unwrap().windows[0]
            .stream_id
            .unwrap();
        assert_ne!(reopened, old_stream);
        assert_eq!(
            viewer.subscribed_displays(),
            [matched.id, new_stream, reopened]
        );
        viewer.frames_for_display(reopened).recv().await.unwrap();

        select_app_windows(&peer, app.app_view_id, vec![41, 42], false).await;
        viewer.end_app_view_for(app.app_view_id).await.unwrap();
        {
            let state = lab.state.lock().unwrap();
            assert_eq!(state.windows.len(), 2);
            assert!(
                state
                    .steps
                    .iter()
                    .any(|step| matches!(step, Step::Restored(_)))
            );
            assert!(
                state
                    .steps
                    .iter()
                    .all(|step| !matches!(step, Step::Closed(_) | Step::QuitRequested(_)))
            );
        }
        assert_eq!(viewer.subscribed_displays(), [matched.id]);
        peer.close().await;
    })
    .await;
}

#[tokio::test]
async fn legacy_host_restores_closed_stream_but_only_sends_hidden_video() {
    app_lab(async {
        let mut lab = Lab::new();
        lab.legacy_window_visibility = true;
        lab.state.lock().unwrap().windows = vec![window_at(41, 40.0, 30.0, 200.0, 120.0)];
        let peer = lab
            .join_with_app_features(
                "owner",
                true,
                true,
                true,
                Platform::Windows,
                AppCapabilities {
                    windows: (true, true),
                    multiple: (true, true),
                    matching: true,
                },
            )
            .await;
        let viewer = &peer.viewer;
        let features = peer.features.as_ref().unwrap();
        let desktop = viewer.wait_displays().await.unwrap().displays[0].id;
        viewer.subscribe_displays(vec![desktop]).await.unwrap();
        let matched = viewer.start_match_window(MATCH_MODE).await.unwrap();
        let app = open_seamless(&peer).await;
        let mut windows = viewer.app_view_windows_changes();
        let window = windows
            .wait_for(Option::is_some)
            .await
            .unwrap()
            .as_ref()
            .unwrap()
            .windows[0]
            .clone();
        let stream = window.stream_id.unwrap();
        let size = (window.capture_width_px, window.capture_height_px);
        let mut frames = viewer.frames_for_display(stream);
        let frame = frames.recv().await.unwrap();
        assert_eq!((frame.pixels.width, frame.pixels.height), size);
        wait_for(|| viewer.stats().display_frame_sizes.get(&stream) == Some(&size)).await;

        let set_subscribed = |subscribed| {
            features.set_app_view_windows_subscribed(wire::AppViewWindowSubscription {
                app_view_id: app.app_view_id,
                window_ids: vec![41],
                subscribed,
            })
        };
        set_subscribed(false).await.unwrap();
        viewer.list_app_view_apps().await.unwrap();
        assert_eq!(viewer.subscribed_displays(), [matched.id, stream]);
        wait_for(|| lab.state.lock().unwrap().encoder_fps.get(&size) == Some(&1)).await;
        assert!(frames.latest().is_none());
        wait_for(|| !viewer.stats().display_frame_sizes.contains_key(&stream)).await;
        let count = {
            let state = lab.state.lock().unwrap();
            state.window_frames[&41]
                .upgrade()
                .unwrap()
                .send(PatternCapturer::new(size.0, size.1).unwrap().frame_at(5));
            state.other_frames_encoded[&size]
        };
        wait_for(|| lab.state.lock().unwrap().other_frames_encoded[&size] > count).await;
        assert!(
            tokio::time::timeout(Duration::from_millis(250), frames.recv())
                .await
                .is_err()
        );

        set_subscribed(true).await.unwrap();
        features
            .report_app_view_window_presence(41, stream, wire::AppViewWindowPresence::Foreground)
            .await
            .unwrap();
        frames.recv().await.unwrap();
        wait_for(|| lab.state.lock().unwrap().encoder_fps[&size] > 1).await;
        peer.close().await;
    })
    .await;
}

#[tokio::test]
async fn normal_quit_keeps_the_view_open_for_its_save_dialog() {
    app_lab(async {
        let lab = Lab::new();
        lab.state.lock().unwrap().windows = vec![
            window_at(41, 40.0, 30.0, 200.0, 120.0),
            window_at(42, 60.0, 35.0, 220.0, 140.0),
        ];
        let peer = seamless_peer(&lab).await;
        let view = open_seamless(&peer).await;
        let mut windows = peer.viewer.app_view_windows_changes();
        windows.wait_for(Option::is_some).await.unwrap();
        assert!(
            peer.viewer
                .app_view_changes()
                .borrow()
                .quit_application_supported
        );
        // The save sheet belongs to a document that the controller closed locally.
        lab.state
            .lock()
            .unwrap()
            .parents
            .insert(43, (41, wire::AppViewWindowKind::Sheet));
        select_app_windows(&peer, view.app_view_id, vec![41], false).await;
        let confirmation = peer
            .viewer
            .operate_app_view_window(wire::AppViewWindowOperation {
                action: wire::AppViewWindowAction::QuitApplication as i32,
                ..Default::default()
            })
            .await
            .unwrap();
        assert!(confirmation.is_none());
        {
            let state = lab.state.lock().unwrap();
            assert!(state.steps.contains(&Step::QuitRequested(PID)));
            assert_eq!(state.windows.len(), 3);
        }
        let dialog = windows
            .wait_for(|s| s.as_ref().is_some_and(|s| s.windows.len() == 3))
            .await
            .unwrap()
            .as_ref()
            .unwrap()
            .windows[2]
            .clone();
        assert_eq!(dialog.kind(), wire::AppViewWindowKind::Dialog);
        assert_eq!(dialog.parent_window_id, None);
        let dialog_stream = dialog.stream_id.unwrap();
        peer.viewer
            .frames_for_display(dialog_stream)
            .recv()
            .await
            .unwrap();
        while !peer.viewer.stats().display_fps.contains_key(&dialog_stream) {
            tokio::time::sleep(Duration::from_millis(20)).await;
        }
        peer.viewer
            .focus_app_view_display(Some(dialog_stream))
            .await
            .unwrap();
        assert!(
            lab.state
                .lock()
                .unwrap()
                .window_activations
                .contains(&(41, false))
        );
        assert!(peer.viewer.app_view_changes().borrow().display.is_some());
        lab.state.lock().unwrap().views[&PID]
            .exited
            .send_replace(true);
        let ended = peer
            .viewer
            .app_view_changes()
            .wait_for(|state| state.end_reason == wire::AppViewEndReason::AppExited)
            .await
            .unwrap()
            .display
            .is_none();
        assert!(ended);
        peer.close().await;
    })
    .await;
}

impl Drop for Lease {
    fn drop(&mut self) {
        self.restore().unwrap();
    }
}

async fn verify_app_view_during_match(seamless: bool) {
    app_lab(async {
        let lab = Lab::new();
        lab.state.lock().unwrap().windows = vec![
            window_at(41, 40.0, 30.0, 200.0, 120.0),
            window_at(42, 70.0, 40.0, 220.0, 132.0),
        ];
        let peer = lab
            .join_with_app_features(
                "owner",
                true,
                true,
                true,
                Platform::Windows,
                AppCapabilities {
                    windows: (true, true),
                    multiple: (true, true),
                    matching: true,
                },
            )
            .await;
        let viewer = &peer.viewer;
        let desktop = viewer.wait_displays().await.unwrap().displays[0].id;
        viewer.subscribe_displays(vec![desktop]).await.unwrap();
        let matched = viewer.start_match_window(MATCH_MODE).await.unwrap();
        let mut match_frames = viewer.frames_for_display(matched.id);
        let first_match = match_frames.recv().await.unwrap();
        assert_eq!(
            (first_match.pixels.width, first_match.pixels.height),
            (MATCH_MODE.width, MATCH_MODE.height)
        );

        // Hold back the first app frame while the desktop view refreshes its subscription.
        let enumeration = TestEnumeration::new(
            Duration::from_millis(200),
            Err(CaptureError::Timeout("enumerating capture content")),
        );
        lab.state.lock().unwrap().app_enumeration = Some(enumeration);
        let app = if seamless {
            open_seamless(&peer).await
        } else {
            peer.start().await
        };
        assert_eq!(app.seamless, seamless);
        let app_streams: Vec<_> = if seamless {
            let mut windows = viewer.app_view_windows_changes();
            let snapshot = windows.wait_for(Option::is_some).await.unwrap();
            let windows = &snapshot.as_ref().unwrap().windows;
            assert_eq!(windows.len(), 2);
            windows
                .iter()
                .map(|w| (w.stream_id.unwrap(), w.width_px, w.height_px))
                .collect()
        } else {
            vec![(app.id, app.width, app.height)]
        };
        let expected: Vec<_> = std::iter::once(matched.id)
            .chain(app_streams.iter().map(|&(id, _, _)| id))
            .collect();
        assert_eq!(viewer.subscribed_displays(), expected);

        if seamless {
            viewer.subscribe_displays(vec![matched.id]).await.unwrap();
        } else {
            viewer.select_display(matched.id).await.unwrap();
        }
        // A round trip on Control ensures the host has handled the earlier display request.
        viewer.list_app_view_apps().await.unwrap();
        assert_eq!(viewer.subscribed_displays(), expected);
        let waiting_for_app = match_frames.recv().await.unwrap();
        assert!(waiting_for_app.pixels.pts > first_match.pixels.pts);

        lab.state.lock().unwrap().app_enumeration = None;
        for (id, width, height) in app_streams {
            let frame = viewer.frames_for_display(id).recv().await.unwrap();
            assert_eq!((frame.pixels.width, frame.pixels.height), (width, height));
        }
        let during_app = match_frames.recv().await.unwrap();
        assert!(during_app.pixels.pts > waiting_for_app.pixels.pts);

        viewer.end_app_view_for(app.app_view_id).await.unwrap();
        assert_eq!(viewer.subscribed_displays(), [matched.id]);
        assert_eq!(
            viewer.match_window_changes().borrow().display,
            Some(matched)
        );
        let after_close = match_frames.recv().await.unwrap();
        let next = match_frames.recv().await.unwrap();
        assert!(next.pixels.pts > after_close.pixels.pts);
        assert_eq!(lab.state.lock().unwrap().match_captures, 1);
        peer.close().await;
    })
    .await;
}

#[tokio::test]
async fn seamless_app_delivers_first_frames_during_window_matching() {
    verify_app_view_during_match(true).await;
}

#[tokio::test]
async fn whole_app_delivers_first_frame_during_window_matching() {
    verify_app_view_during_match(false).await;
}

fn window_at(id: u64, x: f64, y: f64, width: f64, height: f64) -> DesktopWindow {
    let mut window = visible_window(id, PID, 0, x);
    window.origin.y = y;
    window.size = (width, height);
    window
}

#[tokio::test]
async fn six_stage_windows_use_one_capture_and_decoder_and_keep_window_local_input() {
    app_lab(async {
        let mut lab = Lab::new();
        lab.stage = (true, true);
        lab.window_choice = (true, true);
        lab.state.lock().unwrap().windows = (0..6)
            .map(|i| {
                window_at(
                    41 + i,
                    12.0 + 100.0 * (i % 3) as f64,
                    26.0 + 95.0 * (i / 3) as f64,
                    90.0,
                    80.0,
                )
            })
            .collect();
        let peer = lab
            .join_with_seamless("viewer", true, true, true, Platform::Windows, (true, true))
            .await;
        let viewer = &peer.viewer;
        viewer.wait_displays().await.unwrap();
        viewer.list_app_view_apps().await.unwrap();
        let ids: Vec<_> = (41..47).collect();
        viewer
            .start_app_view_selected(
                APP_ID,
                MODE,
                true,
                Some(wire::AppViewWindowSelection {
                    window_ids: ids.clone(),
                    new_window: false,
                }),
            )
            .await
            .unwrap();
        let mut windows = viewer.app_view_windows_changes();
        let first = windows
            .wait_for(Option::is_some)
            .await
            .unwrap()
            .clone()
            .unwrap();
        assert_eq!(first.windows.len(), 6);
        let stream = first.windows[0].stream_id.unwrap();
        assert!(
            first
                .windows
                .iter()
                .all(|window| window.stream_id == Some(stream))
        );
        let generation = first.windows[0]
            .stage_crop
            .as_ref()
            .unwrap()
            .layout_generation;
        let mut frames = viewer
            .take_diagnostics()
            .unwrap()
            .video_presentation
            .unwrap()
            .for_display(stream);
        let frame = frames.recv().await.unwrap();
        assert_eq!(frame.layout_generation, generation);
        let mut resources = viewer.video_decoder_resources();
        assert_eq!(resources.borrow().get(&stream), Some(&1));
        assert_eq!(
            lab.state
                .lock()
                .unwrap()
                .steps
                .iter()
                .filter(|step| matches!(step, Step::StageCapture(_)))
                .count(),
            1
        );
        assert!(
            !lab.state
                .lock()
                .unwrap()
                .steps
                .iter()
                .any(|step| matches!(step, Step::WindowCapture(_)))
        );
        viewer.focus_app_view_display(Some(stream)).await.unwrap();
        viewer
            .send_app_stage_pointer(
                45,
                wire::AppViewPointer {
                    position: Some(wire::MouseMove {
                        display_id: stream,
                        x: 16,
                        y: 32,
                    }),
                    action: None,
                },
            )
            .await
            .unwrap();
        wait_for(|| {
            peer.input
                .lock()
                .unwrap()
                .contains(&Action::MoveGlobal(128.0, 153.0))
        })
        .await;

        use wire::AppViewWindowPresence as Presence;
        let report_presence = |window_id, presence: Presence| {
            peer.viewer_control.send(wire::SessionMessage {
                payload: Some(Payload::AppViewWindowVisibility(
                    wire::AppViewWindowVisibility {
                        window_id,
                        stream_id: stream,
                        visible: presence != Presence::Hidden,
                        presence: presence as i32,
                    },
                )),
            })
        };
        for id in ids.iter().copied() {
            report_presence(id, Presence::Hidden).await.unwrap();
        }
        for (reports, expected) in [
            (None, 1),
            (Some((41, Presence::Background)), 15),
            (Some((42, Presence::Foreground)), 60),
        ] {
            if let Some((window, presence)) = reports {
                report_presence(window, presence).await.unwrap();
            }
            wait_for(|| {
                lab.state
                    .lock()
                    .unwrap()
                    .steps
                    .iter()
                    .rev()
                    .find_map(|step| {
                        if let Step::StageFilter(stage) = step {
                            Some(stage.fps)
                        } else {
                            None
                        }
                    })
                    == Some(expected)
            })
            .await;
        }

        // A popup and its parent keep their stream and use its new frame even when
        // the capture's dimensions and synthetic pixels have not changed.
        {
            let mut state = lab.state.lock().unwrap();
            state
                .parents
                .insert(49, (41, wire::AppViewWindowKind::Popup));
            state.windows.push(window_at(49, 24.0, 32.0, 36.0, 24.0));
            state.publish_windows();
        }
        let popup = windows
            .wait_for(|snapshot| {
                snapshot
                    .as_ref()
                    .is_some_and(|list| list.windows.iter().any(|window| window.window_id == 49))
            })
            .await
            .unwrap()
            .clone()
            .unwrap();
        let crop = popup
            .windows
            .iter()
            .find(|window| window.window_id == 49)
            .unwrap()
            .stage_crop
            .as_ref()
            .unwrap();
        assert_eq!(crop.layout_generation, generation + 1);
        assert_eq!((crop.x, crop.y, crop.width, crop.height), (24, 32, 36, 24));
        loop {
            if frames.recv().await.unwrap().layout_generation == generation + 1 {
                break;
            }
        }
        select_app_windows(&peer, first.app_view_id, vec![41], false).await;
        let reduced = windows.borrow().clone().unwrap();
        let closed = reduced.windows.iter().find(|w| w.window_id == 41).unwrap();
        assert_eq!(closed.stream_id, None);
        assert_eq!(closed.stage_crop, None);
        assert_eq!(resources.borrow().get(&stream), Some(&1));

        select_app_windows(&peer, first.app_view_id, vec![41], true).await;
        let reopened = windows.borrow().clone().unwrap();
        let reopened = reopened.windows.iter().find(|w| w.window_id == 41).unwrap();
        assert_eq!(reopened.stream_id, Some(stream));
        assert_eq!(
            (reopened.x_points, reopened.y_points),
            (closed.x_points, closed.y_points)
        );
        let crop = reopened.stage_crop.as_ref().unwrap();
        loop {
            let frame = frames.recv().await.unwrap();
            if frame.layout_generation == crop.layout_generation {
                assert_eq!(frame.stage_layout().unwrap().crops.get(&41), Some(crop));
                break;
            }
        }
        assert_eq!(resources.borrow().get(&stream), Some(&1));
        assert_eq!(
            lab.state
                .lock()
                .unwrap()
                .steps
                .iter()
                .filter(|step| matches!(step, Step::StageCapture(_)))
                .count(),
            1
        );

        select_app_windows(&peer, first.app_view_id, ids, false).await;
        resources
            .wait_for(|active| !active.contains_key(&stream))
            .await
            .unwrap();
        wait_for(|| frames.latest().is_none()).await;
        assert!(!viewer.subscribed_displays().contains(&stream));
        peer.close().await;
    })
    .await;
}

#[tokio::test]
async fn stage_overflow_and_either_older_peer_use_independent_window_streams() {
    for stage in [(true, true), (true, false), (false, true)] {
        app_lab(async move {
            let mut lab = Lab::new();
            lab.stage = stage;
            lab.window_choice = (true, true);
            lab.state.lock().unwrap().windows = vec![
                window_at(41, 16.0, 26.0, 90.0, 80.0),
                window_at(42, 116.0, 26.0, 90.0, 80.0),
                window_at(43, 82.0, 44.0, 55.0, 60.0),
            ];
            let peer = lab
                .join_with_seamless("viewer", true, true, true, Platform::Windows, (true, true))
                .await;
            peer.viewer.list_app_view_apps().await.unwrap();
            peer.viewer
                .start_app_view_selected(
                    APP_ID,
                    MODE,
                    true,
                    Some(wire::AppViewWindowSelection {
                        window_ids: vec![41, 42, 43],
                        new_window: false,
                    }),
                )
                .await
                .unwrap();
            let mut windows = peer.viewer.app_view_windows_changes();
            let list = windows
                .wait_for(Option::is_some)
                .await
                .unwrap()
                .clone()
                .unwrap();
            let ids: HashSet<_> = list
                .windows
                .iter()
                .map(|window| window.stream_id.unwrap())
                .collect();
            if stage == (true, true) {
                assert_eq!(ids.len(), 2);
                assert!(
                    list.windows[..2]
                        .iter()
                        .all(|window| window.stage_crop.is_some())
                );
                assert!(list.windows[2].stage_crop.is_none());
            } else {
                assert_eq!(ids.len(), 3);
                assert!(
                    list.windows
                        .iter()
                        .all(|window| window.stage_crop.is_none())
                );
            }
            for id in ids {
                peer.viewer.frames_for_display(id).recv().await.unwrap();
            }
            peer.close().await;
        })
        .await;
    }
}

async fn operate(
    peer: &Peer,
    id: u64,
    action: wire::AppViewWindowAction,
    width_px: u32,
    height_px: u32,
) -> Option<wire::AppViewWindow> {
    peer.viewer
        .operate_app_view_window(wire::AppViewWindowOperation {
            window_id: id,
            action: action as i32,
            width_px,
            height_px,
        })
        .await
        .unwrap()
}

#[tokio::test]
async fn negotiates_seamless_and_falls_back_in_both_legacy_directions() {
    app_lab(async {
        for support in [(true, true), (true, false), (false, true)] {
            let lab = Lab::new();
            lab.state
                .lock()
                .unwrap()
                .windows
                .push(window_at(41, 0.0, 10.0, 200.0, 120.0));
            let peer = lab
                .join_with_seamless("owner", true, true, true, Platform::Windows, support)
                .await;
            let view = open_seamless(&peer).await;
            let expected = support.0 && support.1;
            assert_eq!(view.seamless, expected);
            assert_eq!(
                peer.viewer.app_view_changes().borrow().windows_supported,
                expected
            );
            if expected {
                let mut windows = peer.viewer.app_view_windows_changes();
                let snapshot = windows
                    .wait_for(Option::is_some)
                    .await
                    .unwrap()
                    .clone()
                    .unwrap();
                assert_eq!(snapshot.icon_png, [137, 80, 78, 71]);
                let root = &snapshot.windows[0];
                let stream = root.stream_id.unwrap();
                assert_eq!((root.capture_width_px, root.capture_height_px), (200, 120));
                assert!(peer.viewer.subscribed_displays().contains(&stream));
                assert!(!peer.viewer.subscribed_displays().contains(&view.id));
                let frame = peer.viewer.frames_for_display(stream).recv().await.unwrap();
                assert_eq!((frame.pixels.width, frame.pixels.height), (200, 120));
            } else {
                assert!(peer.viewer.app_view_windows_changes().borrow().is_none());
                peer.frame(&view).await;
            }
            peer.close().await;
        }
    })
    .await;
}

#[tokio::test]
async fn seamless_capture_starts_at_the_observed_frame_and_follows_moves() {
    app_lab(async {
        let lab = Lab::new();
        let placed = LogicalPoint { x: 112.0, y: 74.0 };
        let moved = LogicalPoint { x: 70.0, y: 92.0 };
        lab.state.lock().unwrap().windows = vec![window_at(41, placed.x, placed.y, 200.0, 120.0)];
        let peer = seamless_peer(&lab).await;
        assert!(open_seamless(&peer).await.seamless);
        let mut windows = peer.viewer.app_view_windows_changes();
        let stream_id = windows
            .wait_for(Option::is_some)
            .await
            .unwrap()
            .as_ref()
            .unwrap()
            .windows[0]
            .stream_id
            .unwrap();
        let mut filter = {
            let mut desktop = lab.state.lock().unwrap();
            desktop.windows[0].origin = moved;
            desktop.publish_windows();
            desktop.window_filter_origin.subscribe()
        };
        let snapshot = windows
            .wait_for(|snapshot| {
                snapshot
                    .as_ref()
                    .is_some_and(|s| s.windows[0].x_points == moved.x)
            })
            .await
            .unwrap()
            .clone()
            .unwrap();
        assert_eq!(snapshot.windows[0].stream_id, Some(stream_id));
        assert_eq!(snapshot.windows[0].y_points, moved.y);
        filter
            .wait_for(|&origin| origin == Some(moved))
            .await
            .unwrap();
        let regions: Vec<_> = lab
            .state
            .lock()
            .unwrap()
            .steps
            .iter()
            .filter_map(|step| match step {
                Step::WindowCapture(region) => Some((true, region.origin, region.pixels)),
                Step::WindowFilter(region) => Some((false, region.origin, region.pixels)),
                _ => None,
            })
            .collect();
        assert_eq!(
            regions,
            [(true, placed, (200, 120)), (false, moved, (200, 120))]
        );
        peer.close().await;
    })
    .await;
}

#[tokio::test]
async fn popup_pixels_can_decode_before_the_window_inventory_changes() {
    app_lab(async {
        let lab = Lab::new();
        lab.state.lock().unwrap().windows = vec![window_at(41, 40.0, 25.0, 200.0, 120.0)];
        let peer = seamless_peer(&lab).await;
        let mut frames = peer.viewer.decoded_video_frames();
        assert!(open_seamless(&peer).await.seamless);
        let mut windows = peer.viewer.app_view_windows_changes();
        let stream = windows
            .wait_for(Option::is_some)
            .await
            .unwrap()
            .as_ref()
            .unwrap()
            .windows[0]
            .stream_id
            .unwrap();
        while frames.recv().await.unwrap().display_id != stream {}

        let mut frame = PatternCapturer::new(200, 120).unwrap().frame_at(1);
        let mut data = frame.data.to_vec();
        for row in data.chunks_exact_mut(frame.stride).skip(30).take(24) {
            for (x, pixel) in row.chunks_exact_mut(4).enumerate().skip(40).take(120) {
                let color = if x < 100 {
                    [255, 0, 255, 255]
                } else {
                    [0, 255, 0, 255]
                };
                pixel.copy_from_slice(&color);
            }
        }
        frame.data = data.into();
        frame.dirty_rects = None;
        assert!(
            lab.state.lock().unwrap().window_frames[&41]
                .upgrade()
                .unwrap()
                .send(frame)
        );
        loop {
            let frame = frames.recv().await.unwrap();
            let pixels = &frame.pixels;
            if frame.display_id == stream
                && popup_trace::in_i420(
                    pixels.width.div_ceil(2) as usize,
                    &pixels.planes[1],
                    &pixels.planes[2],
                    pixels.strides[1],
                    pixels.strides[2],
                )
            {
                break;
            }
        }
        assert_eq!(windows.borrow().as_ref().unwrap().windows.len(), 1);

        {
            let mut desktop = lab.state.lock().unwrap();
            let mut popup = window_at(42, 80.0, 55.0, 120.0, 24.0);
            popup.layer = 10;
            desktop.windows.insert(0, popup);
            desktop
                .parents
                .insert(42, (41, wire::AppViewWindowKind::Popup));
            desktop.publish_windows();
        }
        let updated = windows
            .wait_for(|list| list.as_ref().is_some_and(|list| list.windows.len() == 2))
            .await
            .unwrap();
        assert!(
            updated
                .as_ref()
                .unwrap()
                .windows
                .iter()
                .all(|w| w.stream_id == Some(stream))
        );
        assert!(
            !lab.state
                .lock()
                .unwrap()
                .steps
                .iter()
                .any(|s| matches!(s, Step::WindowFilter(_)))
        );
        drop(updated);
        peer.close().await;
    })
    .await;
}

#[tokio::test]
async fn pushes_window_changes_and_updates_the_parent_filter_without_a_new_stream() {
    use wire::AppViewWindowKind as Kind;
    app_lab(async {
        let lab = Lab::new();
        lab.state.lock().unwrap().windows = vec![window_at(41, 40.0, 25.0, 200.0, 120.0)];
        let peer = seamless_peer(&lab).await;
        assert!(open_seamless(&peer).await.seamless);
        let mut windows = peer.viewer.app_view_windows_changes();
        let initial = windows
            .wait_for(Option::is_some)
            .await
            .unwrap()
            .clone()
            .unwrap();
        let parent_stream = initial.windows[0].stream_id.unwrap();
        {
            let mut desktop = lab.state.lock().unwrap();
            desktop.windows[0].title = "Renamed".into();
            let mut popup = window_at(42, 20.0, 45.0, 60.0, 150.0);
            popup.layer = 10;
            desktop.windows.push(popup);
            desktop.windows.push(window_at(43, 5.0, 5.0, 110.0, 80.0));
            desktop.parents.insert(42, (41, Kind::Popup));
            desktop.publish_windows();
        }
        let snapshot = windows
            .wait_for(|snapshot| snapshot.as_ref().is_some_and(|s| s.windows.len() == 3))
            .await
            .unwrap()
            .clone()
            .unwrap();
        let parent = snapshot
            .windows
            .iter()
            .find(|window| window.window_id == 41)
            .unwrap();
        let popup = snapshot
            .windows
            .iter()
            .find(|window| window.window_id == 42)
            .unwrap();
        assert_eq!(parent.title, "Renamed");
        assert_eq!(parent.stream_id, Some(parent_stream));
        assert_eq!(popup.stream_id, Some(parent_stream));
        assert_eq!(popup.parent_window_id, Some(41));
        assert_eq!(
            (
                parent.capture_x_px,
                parent.capture_y_px,
                parent.capture_width_px,
                parent.capture_height_px
            ),
            (-20, 0, 220, 170)
        );
        assert!(
            lab.state
                .lock()
                .unwrap()
                .steps
                .iter()
                .any(|step| matches!(step, Step::WindowFilter(region)
            if region.windows.iter().map(|window| window.id).eq([41, 42])))
        );
        operate(&peer, 43, wire::AppViewWindowAction::Close, 0, 0).await;
        {
            let mut desktop = lab.state.lock().unwrap();
            desktop.windows.retain(|window| window.id != 42);
            desktop.publish_windows();
        }
        let snapshot = windows
            .wait_for(|snapshot| snapshot.as_ref().is_some_and(|s| s.windows.len() == 1))
            .await
            .unwrap()
            .clone()
            .unwrap();
        assert_eq!(snapshot.windows[0].stream_id, Some(parent_stream));
        assert_eq!(snapshot.windows[0].capture_width_px, 200);
        assert!(lab.state.lock().unwrap().steps.contains(&Step::Closed(43)));
        peer.viewer.end_app_view().await.unwrap();
        assert!(windows.wait_for(Option::is_none).await.is_ok());
        peer.close().await;
    })
    .await;
}

#[tokio::test]
async fn visibility_restores_a_still_window_from_cached_capture() {
    app_lab(async {
        let lab = Lab::new();
        lab.state.lock().unwrap().windows = vec![window_at(41, 40.0, 25.0, 200.0, 120.0)];
        let peer = seamless_peer(&lab).await;
        assert!(open_seamless(&peer).await.seamless);
        let mut windows = peer.viewer.app_view_windows_changes();
        let stream = windows
            .wait_for(Option::is_some)
            .await
            .unwrap()
            .as_ref()
            .unwrap()
            .windows[0]
            .stream_id
            .unwrap();
        let mut frames = peer.viewer.frames_for_display(stream);
        let mut previous_pts = frames.recv().await.unwrap().pixels.pts;
        // A startup keyframe request can race the first decoded frame.
        while let Ok(Some(frame)) =
            tokio::time::timeout(Duration::from_millis(350), frames.recv()).await
        {
            previous_pts = frame.pixels.pts;
        }
        peer.viewer
            .report_app_view_window_visibility(41, stream, false)
            .await
            .unwrap();
        peer.viewer_control
            .send_wait(wire::SessionMessage {
                payload: Some(Payload::AppViewWindowVisibility(
                    wire::AppViewWindowVisibility {
                        window_id: 42,
                        stream_id: stream,
                        visible: true,
                        presence: 0,
                    },
                )),
            })
            .await
            .unwrap();
        // The list response establishes that both updates arrived over Control.
        peer.viewer.list_app_view_apps().await.unwrap();
        assert!(
            tokio::time::timeout(Duration::from_millis(350), frames.recv())
                .await
                .is_err()
        );
        peer.viewer
            .report_app_view_window_visibility(41, stream, true)
            .await
            .unwrap();
        let restored = frames.recv().await.unwrap();
        assert!(restored.pixels.pts > previous_pts);
        assert_eq!((restored.pixels.width, restored.pixels.height), (200, 120));
        peer.close().await;
    })
    .await;
}

#[tokio::test]
async fn seamless_capture_timeout_keeps_the_subscription_and_recovers() {
    app_lab(async {
        let lab = Lab::new();
        {
            let mut desktop = lab.state.lock().unwrap();
            desktop.windows = vec![window_at(41, 40.0, 30.0, 200.0, 120.0)];
            desktop.fail_window_capture = true;
        }
        let peer = seamless_peer(&lab).await;
        let desktop = peer.viewer.wait_displays().await.unwrap().displays[0].id;
        peer.viewer.subscribe_displays(vec![desktop]).await.unwrap();
        let mut events = peer.viewer.subscribe();
        assert!(open_seamless(&peer).await.seamless);
        let stream_id = peer
            .viewer
            .app_view_windows_changes()
            .wait_for(Option::is_some)
            .await
            .unwrap()
            .as_ref()
            .unwrap()
            .windows[0]
            .stream_id
            .unwrap();
        loop {
            if let SessionEvent::DisplayStreamFailed(failure) = events.recv().await.unwrap() {
                assert_eq!(failure.display_id, stream_id);
                assert_eq!(failure.status(), wire::DisplayStreamStatus::CaptureFailed);
                break;
            }
        }
        assert_eq!(peer.viewer.subscribed_displays(), [desktop, stream_id]);
        assert!(peer.viewer.app_view_changes().borrow().display.is_some());

        loop {
            match events.recv().await.unwrap() {
                SessionEvent::DisplayStreamRecovered { display_id } => {
                    assert_eq!(display_id, stream_id);
                    break;
                }
                SessionEvent::DisplayStreamFailed(failure) => {
                    panic!("duplicate failure: {failure:?}");
                }
                _ => {}
            }
        }
        let frame = peer
            .viewer
            .frames_for_display(stream_id)
            .recv()
            .await
            .unwrap();
        assert_eq!((frame.pixels.width, frame.pixels.height), (200, 120));
        peer.close().await;
    })
    .await;
}

#[tokio::test]
async fn seamless_capture_does_not_retry_a_missing_window() {
    app_lab(async {
        let lab = Lab::new();
        let enumeration = TestEnumeration::new(Duration::ZERO, Err(CaptureError::WindowNotFound));
        let mut progress = enumeration.progress.subscribe();
        {
            let mut desktop = lab.state.lock().unwrap();
            desktop.windows = vec![window_at(41, 40.0, 30.0, 200.0, 120.0)];
            desktop.app_enumeration = Some(enumeration.clone());
        }
        let peer = seamless_peer(&lab).await;
        let mut events = peer.viewer.subscribe();
        open_seamless(&peer).await;
        let stream_id = peer
            .viewer
            .app_view_windows_changes()
            .wait_for(Option::is_some)
            .await
            .unwrap()
            .as_ref()
            .unwrap()
            .windows[0]
            .stream_id
            .unwrap();
        loop {
            if let SessionEvent::DisplayStreamFailed(failure) = events.recv().await.unwrap() {
                assert_eq!(failure.display_id, stream_id);
                assert_eq!(failure.status(), wire::DisplayStreamStatus::CaptureFailed);
                break;
            }
        }
        assert_eq!(progress.borrow_and_update().attempts, 1);
        assert!(
            tokio::time::timeout(Duration::from_millis(1200), progress.changed())
                .await
                .is_err(),
            "capture retried a missing window"
        );
        peer.close().await;
    })
    .await;
}

#[tokio::test]
async fn reports_actual_resize_and_swaps_in_an_activated_window_at_the_stream_limit() {
    use wire::AppViewWindowAction as Action;
    app_lab(async {
        let lab = Lab::new();
        {
            let mut desktop = lab.state.lock().unwrap();
            desktop.windows = (41..=49)
                .map(|id| window_at(id, 20.0, 20.0, 180.0, 100.0))
                .collect();
            desktop.current_window = Some(41);
        }
        let peer = seamless_peer(&lab).await;
        open_seamless(&peer).await;
        let mut windows = peer.viewer.app_view_windows_changes();
        let start = windows
            .wait_for(Option::is_some)
            .await
            .unwrap()
            .clone()
            .unwrap();
        assert_eq!(start.windows.len(), 9);
        assert_eq!(
            start
                .windows
                .iter()
                .filter(|window| window.stream_id.is_some())
                .count(),
            8
        );
        assert!(
            start
                .windows
                .iter()
                .any(|window| window.window_id == 49 && window.stream_id.is_none())
        );

        let sized = operate(&peer, 41, Action::Resize, 208, 126).await.unwrap();
        assert_eq!((sized.width_px, sized.height_px), (208, 126));
        let clamped = operate(&peer, 41, Action::Resize, 300, 200).await.unwrap();
        assert_eq!((clamped.width_px, clamped.height_px), (220, 160));

        let raised = operate(&peer, 49, Action::Activate, 0, 0).await.unwrap();
        assert!(raised.active);
        assert!(raised.stream_id.is_some());
        let after = windows
            .wait_for(|s| {
                s.as_ref()
                    .is_some_and(|s| s.windows.iter().any(|w| w.window_id == 49 && w.active))
            })
            .await
            .unwrap()
            .clone()
            .unwrap();
        assert_eq!(
            after
                .windows
                .iter()
                .filter(|w| w.stream_id.is_some())
                .count(),
            8
        );
        assert!(lab.state.lock().unwrap().steps.contains(&Step::Raised(49)));
        operate(&peer, 49, Action::Close, 0, 0).await;
        let closed = windows
            .wait_for(|s| s.as_ref().is_some_and(|s| s.windows.len() == 8))
            .await
            .unwrap()
            .clone()
            .unwrap();
        assert!(closed.windows.iter().all(|w| w.stream_id.is_some()));
        peer.close().await;
    })
    .await;
}

async fn window_pointer(
    viewer: &ViewerHandle,
    stream: u64,
    x: i32,
    y: i32,
    state: Option<wire::KeyState>,
) {
    viewer
        .send_app_view_pointer(wire::AppViewPointer {
            position: Some(wire::MouseMove {
                display_id: stream,
                x,
                y,
            }),
            action: state.map(|state| {
                wire::app_view_pointer::Action::Button(wire::MouseButton {
                    button: wire::MouseButtonKind::Left as i32,
                    state: state as i32,
                })
            }),
        })
        .await
        .unwrap();
}

#[tokio::test]
async fn window_press_activates_before_injection_and_reports_activation_failure() {
    use kd_input::MouseButton::Left;
    use wire::KeyState::{Down, Up};

    struct Log(Arc<Mutex<Vec<u8>>>);
    impl std::io::Write for Log {
        fn write(&mut self, bytes: &[u8]) -> std::io::Result<usize> {
            self.0.lock().unwrap().write(bytes)
        }

        fn flush(&mut self) -> std::io::Result<()> {
            Ok(())
        }
    }

    let logs = Arc::new(Mutex::new(Vec::new()));
    let writer = logs.clone();
    let _subscriber = tracing::subscriber::set_default(
        tracing_subscriber::fmt()
            .with_ansi(false)
            .with_max_level(tracing::Level::DEBUG)
            .with_writer(move || Log(writer.clone()))
            .finish(),
    );
    app_lab(async {
        let lab = Lab::new();
        lab.state.lock().unwrap().windows = vec![
            notification_window(30),
            visible_window(40, EDITOR, 0, 800.0),
            window_at(41, 40.0, 25.0, 200.0, 120.0),
        ];
        let peer = seamless_peer(&lab).await;
        let mut events = peer.viewer.subscribe();
        assert!(open_seamless(&peer).await.seamless);
        let mut windows = peer.viewer.app_view_windows_changes();
        let stream = windows
            .wait_for(Option::is_some)
            .await
            .unwrap()
            .as_ref()
            .unwrap()
            .windows[0]
            .stream_id
            .unwrap();
        let focus = || peer.viewer.focus_app_view_display(Some(stream));
        let click = || async {
            window_pointer(&peer.viewer, stream, 12, 9, Some(Down)).await;
            window_pointer(&peer.viewer, stream, 12, 9, Some(Up)).await;
        };
        focus().await.unwrap();
        peer.input.lock().unwrap().clear();
        lab.state.lock().unwrap().window_activations.clear();

        click().await;
        wait_for(|| {
            peer.input
                .lock()
                .unwrap()
                .contains(&Action::Button(Left, false))
        })
        .await;
        let activations = lab.state.lock().unwrap().window_activations.clone();
        assert!(activations.is_empty());
        let actions = peer.input.lock().unwrap().clone();
        assert_eq!(
            actions,
            [
                Action::MoveGlobal(52.0, 34.0),
                Action::Button(Left, true),
                Action::Button(Left, false),
            ]
        );

        peer.input.lock().unwrap().clear();
        lab.state.lock().unwrap().foreground = Some(application(EDITOR));
        click().await;
        wait_for(|| {
            peer.input
                .lock()
                .unwrap()
                .contains(&Action::Button(Left, false))
        })
        .await;
        text(&peer.viewer, "Hello ").await;
        text(&peer.viewer, "中文").await;
        let chinese = Action::Text("中文".into());
        wait_for(|| peer.input.lock().unwrap().contains(&chinese)).await;
        let (activations, foreground) = {
            let desktop = lab.state.lock().unwrap();
            (
                desktop.window_activations.clone(),
                desktop.foreground.clone(),
            )
        };
        assert_eq!(activations, [(41, false)]);
        assert_eq!(foreground, Some(application(PID)));
        let actions = peer.input.lock().unwrap().clone();
        assert!(actions.ends_with(&[
            Action::Button(Left, false),
            Action::Text("Hello ".into()),
            chinese,
        ]));

        peer.input.lock().unwrap().clear();
        {
            let mut desktop = lab.state.lock().unwrap();
            desktop.foreground = Some(application(EDITOR));
            desktop.activation_stalled = true;
        }
        click().await;
        let notice = next_notice(&mut events).await;
        assert_eq!(notice.kind, AppViewNoticeKind::ForegroundChanged);
        assert_eq!(notice.owner, "Editor");
        text(&peer.viewer, "blocked").await;
        focus().await.unwrap();
        let actions = peer.input.clone();
        peer.close().await;
        let activations = lab.state.lock().unwrap().window_activations.clone();
        assert_eq!(activations, [(41, false); 7]);
        let actions = actions.lock().unwrap().clone();
        assert!(
            !actions
                .iter()
                .any(|action| matches!(action, Action::Button(..) | Action::Text(..)))
        );
    })
    .await;
    let logs = logs.lock().unwrap();
    let logged: Vec<_> = std::str::from_utf8(&logs)
        .unwrap()
        .lines()
        .filter(|line| {
            line.contains("activation_failed") && line.contains("app view input blocked")
        })
        .collect();
    assert_eq!(logged.len(), 2, "{logged:?}");
    for (line, event) in logged.iter().zip(["button_down", "text"]) {
        assert!(
            line.contains("DEBUG")
                && line.contains("foreground_pid=50")
                && line.contains("attempts=3")
                && line.contains(event),
            "{line}"
        );
    }
}

#[tokio::test]
async fn filters_and_maps_window_input_and_restores_the_origin_after_app_moves() {
    use kd_input::MouseButton::Left;
    use wire::KeyState::{Down, Up};
    app_lab(async {
        let lab = Lab::new();
        let original = LogicalPoint { x: 28.0, y: 24.0 };
        lab.state.lock().unwrap().windows =
            vec![window_at(41, original.x, original.y, 200.0, 120.0)];
        let peer = seamless_peer(&lab).await;
        open_seamless(&peer).await;
        let mut windows = peer.viewer.app_view_windows_changes();
        let stream = windows
            .wait_for(Option::is_some)
            .await
            .unwrap()
            .as_ref()
            .unwrap()
            .windows[0]
            .stream_id
            .unwrap();
        let mut events = peer.viewer.subscribe();
        peer.viewer
            .focus_app_view_display(Some(stream))
            .await
            .unwrap();
        peer.input.lock().unwrap().clear();

        let probe = wire::MouseMove {
            display_id: stream,
            x: 12,
            y: 9,
        };
        lab.state.lock().unwrap().native_titlebar = true;
        assert!(peer.viewer.probe_app_view_drag(probe).await.unwrap());
        assert!(peer.input.lock().unwrap().is_empty());
        {
            let mut desktop = lab.state.lock().unwrap();
            desktop.native_titlebar = false;
            desktop.hit = Some(EDITOR);
        }
        assert!(!peer.viewer.probe_app_view_drag(probe).await.unwrap());
        window_pointer(&peer.viewer, stream, 12, 9, Some(Down)).await;
        assert_eq!(
            next_notice(&mut events).await.kind,
            AppViewNoticeKind::InputBlocked
        );
        lab.state.lock().unwrap().hit = Some(PID);
        window_pointer(&peer.viewer, stream, 12, 9, Some(Up)).await;
        peer.viewer
            .focus_app_view_display(Some(stream))
            .await
            .unwrap();
        assert!(peer.input.lock().unwrap().is_empty());

        if cfg!(target_os = "macos") {
            key(&peer.viewer, 0xe0, Down).await;
            key(&peer.viewer, 0x06, Down).await;
            key(&peer.viewer, 0x06, Up).await;
            key(&peer.viewer, 0xe0, Up).await;
            peer.viewer
                .focus_app_view_display(Some(stream))
                .await
                .unwrap();
            assert!(
                peer.input
                    .lock()
                    .unwrap()
                    .contains(&Action::Key(kd_input::HidUsage::keyboard(0xe3), true))
            );
        }

        peer.input.lock().unwrap().clear();
        window_pointer(&peer.viewer, stream, 12, 9, Some(Down)).await;
        peer.viewer
            .focus_app_view_display(Some(stream))
            .await
            .unwrap();
        assert!(
            peer.input
                .lock()
                .unwrap()
                .contains(&Action::Button(Left, true))
        );
        window_pointer(&peer.viewer, stream, 47, 24, None).await;
        {
            let mut desktop = lab.state.lock().unwrap();
            desktop.windows[0].origin.x += 35.0;
            desktop.windows[0].origin.y += 15.0;
            desktop.publish_windows();
        }
        window_pointer(&peer.viewer, stream, 47, 24, Some(Up)).await;
        loop {
            assert!(!matches!(
                events.try_recv(),
                Ok(SessionEvent::AppViewDrag(_))
            ));
            if lab
                .state
                .lock()
                .unwrap()
                .steps
                .contains(&Step::ResetOrigin(41, original))
            {
                break;
            }
            tokio::time::sleep(Duration::from_millis(5)).await;
        }
        assert_eq!(lab.state.lock().unwrap().windows[0].origin, original);
        let actions = peer.input.lock().unwrap().clone();
        assert!(actions.contains(&Action::MoveGlobal(75.0, 48.0)));
        assert!(actions.contains(&Action::Button(Left, false)));
        peer.close().await;
    })
    .await;
}

async fn multi_app_peer(lab: &Lab, name: &str, multiple: (bool, bool)) -> Peer {
    lab.join_with_app_features(
        name,
        true,
        true,
        true,
        Platform::Windows,
        AppCapabilities {
            windows: (true, true),
            multiple,
            ..Default::default()
        },
    )
    .await
}

#[tokio::test]
async fn visibility_restores_a_window_alongside_an_app_display() {
    app_lab(async {
        let lab = Lab::new();
        lab.state.lock().unwrap().windows = vec![window_at(41, 40.0, 25.0, 200.0, 120.0)];
        let peer = multi_app_peer(&lab, "Owner", (true, true)).await;
        let viewer = &peer.viewer;
        viewer.list_app_view_apps().await.unwrap();
        let stage = viewer.start_app_view(SECOND_APP, MODE).await.unwrap();
        let app = viewer.start_app_view_windows(APP_ID, MODE).await.unwrap();
        let mut lists = viewer.app_view_window_lists();
        let stream = lists
            .wait_for(|lists| lists.contains_key(&app.app_view_id))
            .await
            .unwrap()[&app.app_view_id]
            .windows[0]
            .stream_id
            .unwrap();
        assert_eq!(
            viewer.app_view_changes().borrow().display.as_ref(),
            Some(&stage)
        );
        let mut frames = viewer.frames_for_display(stream);
        let mut previous_pts = frames.recv().await.unwrap().pixels.pts;
        while let Ok(Some(frame)) =
            tokio::time::timeout(Duration::from_millis(350), frames.recv()).await
        {
            previous_pts = frame.pixels.pts;
        }
        viewer
            .report_app_view_window_visibility(41, stream, false)
            .await
            .unwrap();
        viewer.list_app_view_apps().await.unwrap();
        viewer
            .report_app_view_window_visibility(41, stream, true)
            .await
            .unwrap();
        let restored = tokio::time::timeout(Duration::from_secs(2), frames.recv())
            .await
            .expect("the restored window should send a cached frame")
            .unwrap();
        assert!(restored.pixels.pts > previous_pts);
        peer.frame(&stage).await;
        peer.close().await;
    })
    .await;
}

#[tokio::test]
async fn multi_app_caret_follows_focus_and_requires_matching_window_metadata() {
    app_lab(async {
        let mut lab = Lab::new();
        lab.input_details = (true, true);
        lab.state.lock().unwrap().windows = vec![
            window_at(41, 40.0, 25.0, 200.0, 120.0),
            visible_window(51, SECOND_PID, 0, 60.0),
        ];
        let peer = multi_app_peer(&lab, "Owner", (true, true)).await;
        let viewer = &peer.viewer;
        let mut events = viewer.subscribe();
        viewer.list_app_view_apps().await.unwrap();
        let first = viewer.start_app_view_windows(APP_ID, MODE).await.unwrap();
        let second = viewer
            .start_app_view_windows(SECOND_APP, MODE)
            .await
            .unwrap();
        let mut lists = viewer.app_view_window_lists();
        let [first_stream, second_stream] = {
            let lists = lists.wait_for(|lists| lists.len() == 2).await.unwrap();
            [first.app_view_id, second.app_view_id]
                .map(|id| lists[&id].windows[0].stream_id.unwrap())
        };

        viewer
            .focus_app_view_display(Some(first_stream))
            .await
            .unwrap();
        {
            let mut desktop = lab.state.lock().unwrap();
            desktop.caret.sample = Some((41, LogicalPoint { x: 56.0, y: 42.0 }, (1.0, 16.0)));
            desktop.caret.changed = true;
        }
        let caret = next_caret(&mut events).await;
        assert_eq!(
            (caret.app_view_id, caret.display_id, caret.window_id),
            (first.app_view_id, first_stream, 41)
        );
        let rect = caret.rect.unwrap();
        assert_eq!((rect.x, rect.y), (16.0, 17.0));

        viewer
            .focus_app_view_display(Some(second_stream))
            .await
            .unwrap();
        {
            let mut desktop = lab.state.lock().unwrap();
            desktop.caret.sample = Some((51, LogicalPoint { x: 72.0, y: 24.0 }, (1.0, 16.0)));
            desktop.caret.changed = true;
        }
        assert_eq!(
            next_caret(&mut events).await,
            wire::AppViewCaret {
                app_view_id: first.app_view_id,
                ..Default::default()
            }
        );
        let caret = next_caret(&mut events).await;
        assert_eq!(
            (caret.app_view_id, caret.display_id, caret.window_id),
            (second.app_view_id, second_stream, 51)
        );
        let rect = caret.rect.as_ref().unwrap();
        assert_eq!((rect.x, rect.y), (12.0, 24.0));

        for wrong in [
            wire::AppViewCaret {
                app_view_id: first.app_view_id,
                ..caret
            },
            wire::AppViewCaret {
                window_id: 41,
                ..caret
            },
            wire::AppViewCaret {
                display_id: first_stream,
                ..caret
            },
        ] {
            peer.host_control
                .send_wait(wire::SessionMessage {
                    payload: Some(Payload::AppViewCaret(wrong)),
                })
                .await
                .unwrap();
        }
        viewer.list_app_view_apps().await.unwrap();
        while let Ok(event) = events.try_recv() {
            assert!(
                !matches!(event, SessionEvent::AppViewCaret(_)),
                "accepted a mismatched caret"
            );
        }
        peer.close().await;
    })
    .await;
}

#[cfg(feature = "files")]
#[tokio::test]
async fn file_offers_require_a_current_application_display() {
    use wire::AppViewFilesAction as FileAction;

    app_lab(async {
        let mut lab = Lab::new();
        lab.input_details = (true, true);
        lab.clipboards = Some((Arc::default(), Arc::default()));
        lab.state.lock().unwrap().windows = vec![window_at(41, 40.0, 25.0, 200.0, 120.0)];
        let peer = multi_app_peer(&lab, "Owner", (true, true)).await;
        let viewer = &peer.viewer;
        let desktop = viewer.wait_displays().await.unwrap().displays[0].id;
        let mut events = viewer.subscribe();
        viewer.list_app_view_apps().await.unwrap();
        let stage = viewer.start_app_view(SECOND_APP, MODE).await.unwrap();
        let app = viewer.start_app_view_windows(APP_ID, MODE).await.unwrap();
        let mut lists = viewer.app_view_window_lists();
        let stream = lists
            .wait_for(|lists| lists.contains_key(&app.app_view_id))
            .await
            .unwrap()[&app.app_view_id]
            .windows[0]
            .stream_id
            .unwrap();

        for (id, display_id) in [(1, stage.id), (3, stream), (5, desktop), (7, app.id)] {
            peer.host_control
                .send_wait(wire::SessionMessage {
                    payload: Some(Payload::AppViewFiles(wire::AppViewFiles {
                        id,
                        display_id,
                        action: FileAction::Offer as i32,
                        files: vec![wire::AppViewFile {
                            name: "example.txt".into(),
                            size: 1,
                            ..Default::default()
                        }],
                        ..Default::default()
                    })),
                })
                .await
                .unwrap();
        }
        viewer.list_app_view_apps().await.unwrap();
        let mut accepted = Vec::new();
        while let Ok(event) = events.try_recv() {
            if let SessionEvent::AppViewFiles(selection) = event {
                accepted.push((selection.id, selection.display_id));
            }
        }
        assert_eq!(accepted, [(1, stage.id), (3, stream)]);
        peer.close().await;
    })
    .await;
}

#[tokio::test]
async fn notifications_and_badges_keep_their_application_when_one_view_closes() {
    app_lab(async {
        let lab = Lab::new();
        for (pid, badge) in [(PID, "7"), (SECOND_PID, "12")] {
            lab.state.lock().unwrap().activity.insert(
                pid,
                TestActivity {
                    badge: badge.into(),
                    ..Default::default()
                },
            );
        }
        let peer = multi_app_peer(&lab, "Owner", (true, true)).await;
        let viewer = &peer.viewer;
        let mut events = viewer.subscribe();
        viewer.list_app_view_apps().await.unwrap();
        let first = viewer.start_app_view(APP_ID, MODE).await.unwrap();
        let second = viewer.start_app_view(SECOND_APP, MODE).await.unwrap();
        let mut notifications = HashMap::new();
        let mut badges = HashMap::new();
        while notifications.len() < 2 || badges.len() < 2 {
            match events.recv().await.unwrap() {
                SessionEvent::AppViewNotification(notice) => {
                    assert!(
                        notifications
                            .insert(notice.app_view_id, (notice.app_name, notice.sequence))
                            .is_none()
                    );
                }
                SessionEvent::AppViewBadge(badge) => {
                    badges.insert(badge.app_view_id, badge.text);
                }
                _ => {}
            }
        }
        assert_eq!(badges[&first.app_view_id], "7");
        assert_eq!(badges[&second.app_view_id], "12");
        assert_eq!(notifications[&first.app_view_id].0, first.app_name);
        assert_eq!(notifications[&second.app_view_id].0, second.app_name);
        assert_ne!(
            notifications[&first.app_view_id].1,
            notifications[&second.app_view_id].1
        );

        viewer.end_app_view_for(first.app_view_id).await.unwrap();
        lab.state
            .lock()
            .unwrap()
            .activity
            .get_mut(&SECOND_PID)
            .unwrap()
            .badge = "13".into();
        loop {
            match events.recv().await.unwrap() {
                SessionEvent::AppViewBadge(badge) => {
                    assert_eq!(
                        (badge.app_view_id, badge.text.as_str()),
                        (second.app_view_id, "13")
                    );
                    break;
                }
                SessionEvent::AppViewNotification(_) => panic!("duplicate notification"),
                _ => {}
            }
        }
        peer.close().await;
    })
    .await;
}

#[tokio::test]
async fn two_apps_share_one_connection_but_other_sessions_stay_occupied() {
    app_lab(async {
        let lab = Lab::new();
        let owner = multi_app_peer(&lab, "Owner", (true, true)).await;
        let other = multi_app_peer(&lab, "Other", (true, true)).await;
        lab.transfer(&owner).await;
        let viewer = &owner.viewer;
        assert!(viewer.app_view_changes().borrow().multi_supported);
        assert_eq!(viewer.list_app_view_apps().await.unwrap()[1].id, SECOND_APP);
        other.viewer.list_app_view_apps().await.unwrap();
        let desktop = viewer.wait_displays().await.unwrap().displays[0].id;
        viewer.subscribe_displays(vec![desktop]).await.unwrap();

        let first = viewer.start_app_view(APP_ID, MODE).await.unwrap();
        assert_eq!(viewer.subscribed_displays(), [desktop, first.id]);
        let second = viewer.start_app_view(SECOND_APP, MODE).await.unwrap();
        assert_eq!(viewer.subscribed_displays(), [desktop, first.id, second.id]);
        assert_ne!(first.app_view_id, 0);
        assert_ne!(first.app_view_id, second.app_view_id);
        assert_ne!(first.id, second.id);
        owner.frame(&first).await;
        owner.frame(&second).await;
        assert!(matches!(
            viewer.start_app_view(APP_ID, MODE).await,
            Err(Error::AppView(Status::Occupied))
        ));
        assert!(matches!(
            other.viewer.start_app_view(SECOND_APP, MODE).await,
            Err(Error::AppView(Status::Occupied))
        ));
        assert_eq!(viewer.app_view_changes().borrow().views.len(), 2);
        assert!(
            !other
                .viewer
                .wait_displays()
                .await
                .unwrap()
                .displays
                .iter()
                .any(|display| display.kind() == wire::DisplayKind::AppView)
        );

        for (view, pid, value) in [
            (&first, PID, "first application"),
            (&second, SECOND_PID, "second application"),
        ] {
            viewer.focus_app_view_display(Some(view.id)).await.unwrap();
            text(viewer, value).await;
            let action = Action::Text(value.into());
            wait_for(|| owner.input.lock().unwrap().contains(&action)).await;
            assert_eq!(
                lab.state.lock().unwrap().foreground.as_ref().unwrap().pid,
                pid
            );
        }

        viewer.end_app_view_for(first.app_view_id).await.unwrap();
        assert_eq!(viewer.subscribed_displays(), [desktop, second.id]);
        let state = viewer.app_view_changes().borrow().clone();
        assert_eq!(state.views[&first.app_view_id].end_reason, End::Requested);
        assert_eq!(
            state.views[&second.app_view_id].display.as_ref(),
            Some(&second)
        );
        owner.frame(&second).await;
        text(viewer, "second application after close").await;
        wait_for(|| {
            owner
                .input
                .lock()
                .unwrap()
                .contains(&Action::Text("second application after close".into()))
        })
        .await;
        assert_eq!(
            lab.state.lock().unwrap().foreground.as_ref().unwrap().pid,
            SECOND_PID
        );
        assert!(matches!(
            other.viewer.start_app_view(APP_ID, MODE).await,
            Err(Error::AppView(Status::Occupied))
        ));

        lab.state.lock().unwrap().views[&SECOND_PID]
            .exited
            .send_replace(true);
        viewer
            .app_view_changes()
            .wait_for(|state| state.views[&second.app_view_id].end_reason == End::AppExited)
            .await
            .unwrap();
        assert_eq!(viewer.subscribed_displays(), [desktop]);
        assert!(lab.state.lock().unwrap().views.is_empty());
        lab.transfer(&other).await;
        other.start().await;
        other.close().await;
        owner.close().await;
    })
    .await;
}

#[tokio::test]
async fn closing_one_app_preserves_the_others_stream_and_input() {
    app_lab(async {
        for first_focused in [false, true] {
            let lab = Lab::new();
            lab.state.lock().unwrap().windows = vec![
                window_at(41, 40.0, 25.0, 200.0, 120.0),
                visible_window(51, SECOND_PID, 0, 60.0),
            ];
            let peer = multi_app_peer(&lab, "Owner", (true, true)).await;
            let viewer = &peer.viewer;
            viewer.list_app_view_apps().await.unwrap();
            let first = viewer.start_app_view_windows(APP_ID, MODE).await.unwrap();
            let second = viewer
                .start_app_view_windows(SECOND_APP, MODE)
                .await
                .unwrap();
            let mut lists = viewer.app_view_window_lists();
            let [first_stream, second_stream] = {
                let windows = lists.wait_for(|lists| lists.len() == 2).await.unwrap();
                [first.app_view_id, second.app_view_id]
                    .map(|id| windows[&id].windows[0].stream_id.unwrap())
            };
            let mut frames = viewer.frames_for_display(second_stream);
            frames.recv().await.unwrap();
            viewer
                .focus_app_view_display(Some(second_stream))
                .await
                .unwrap();
            if first_focused {
                viewer
                    .focus_app_view_display(Some(first_stream))
                    .await
                    .unwrap();
            }
            peer.input.lock().unwrap().clear();

            viewer.end_app_view_for(first.app_view_id).await.unwrap();
            if first_focused {
                let restored = "restored focus";
                text(viewer, restored).await;
                wait_for(|| {
                    peer.input
                        .lock()
                        .unwrap()
                        .contains(&Action::Text(restored.into()))
                })
                .await;
            }
            viewer
                .focus_app_view_display(Some(second_stream))
                .await
                .unwrap();
            text(viewer, "after close").await;

            let expected = Action::Text("after close".into());
            wait_for(|| peer.input.lock().unwrap().contains(&expected)).await;
            if !first_focused {
                assert!(!peer.input.lock().unwrap().contains(&Action::Release));
            }
            assert_eq!(
                lab.state.lock().unwrap().foreground,
                Some(application(SECOND_PID))
            );
            {
                let remaining = lists.borrow();
                assert_eq!(remaining.len(), 1);
                assert_eq!(
                    remaining[&second.app_view_id].windows[0].stream_id,
                    Some(second_stream)
                );
            }
            {
                let mut desktop = lab.state.lock().unwrap();
                desktop
                    .windows
                    .iter_mut()
                    .find(|window| window.id == 51)
                    .unwrap()
                    .size = (200.0, 120.0);
                desktop.publish_windows();
            }
            loop {
                let frame = frames.recv().await.unwrap();
                if (frame.pixels.width, frame.pixels.height) == (200, 120) {
                    break;
                }
            }
            assert_eq!(
                lab.state
                    .lock()
                    .unwrap()
                    .steps
                    .iter()
                    .filter(|step| {
                        matches!(step, Step::WindowCapture(region) if region.windows[0].id == 51)
                    })
                    .count(),
                1
            );

            viewer.end_app_view_for(second.app_view_id).await.unwrap();
            assert!(viewer.app_view_window_lists().borrow().is_empty());
            assert!(lab.state.lock().unwrap().views.is_empty());
            let desktop = viewer.wait_displays().await.unwrap().displays[0].id;
            viewer.subscribe_displays(vec![desktop]).await.unwrap();
            viewer.frames_for_display(desktop).recv().await.unwrap();
            let desktop_text = Action::Text("back on the desktop".into());
            text(viewer, "back on the desktop").await;
            wait_for(|| peer.input.lock().unwrap().contains(&desktop_text)).await;
            peer.close().await;
        }
    })
    .await;
}

#[tokio::test]
async fn window_stream_budget_is_shared_and_returns_to_the_remaining_app() {
    app_lab(async {
        let lab = Lab::new();
        let peer = multi_app_peer(&lab, "Owner", (true, true)).await;
        let viewer = &peer.viewer;
        {
            let mut desktop = lab.state.lock().unwrap();
            for (pid, start) in [(PID, 101), (SECOND_PID, 201)] {
                for id in start..start + 6 {
                    let mut window = visible_window(id, pid, 0, 10.0);
                    window.size = (160.0, 100.0);
                    desktop.windows.push(window);
                }
            }
        }
        viewer.list_app_view_apps().await.unwrap();
        let first = viewer.start_app_view_windows(APP_ID, MODE).await.unwrap();
        let second = viewer
            .start_app_view_windows(SECOND_APP, MODE)
            .await
            .unwrap();
        let mut lists = viewer.app_view_window_lists();
        lists.wait_for(|lists| lists.len() == 2).await.unwrap();
        let count = |snapshot: &wire::AppViewWindows| {
            snapshot
                .windows
                .iter()
                .filter(|window| window.stream_id.is_some())
                .count()
        };
        for id in [first.app_view_id, second.app_view_id] {
            let current = lists.borrow();
            assert_eq!(current[&id].windows.len(), 6);
            assert_eq!(count(&current[&id]), 4);
            assert!(current[&id].stream_limit_reached);
        }

        let [first_stream, second_stream] = [first.app_view_id, second.app_view_id].map(|id| {
            lists.borrow()[&id]
                .windows
                .iter()
                .find_map(|window| window.stream_id)
                .unwrap()
        });
        viewer
            .focus_app_view_display(Some(first_stream))
            .await
            .unwrap();
        peer.input.lock().unwrap().clear();
        window_pointer(viewer, second_stream, 20, 20, Some(wire::KeyState::Down)).await;
        viewer
            .focus_app_view_display(Some(first_stream))
            .await
            .unwrap();
        assert!(peer.input.lock().unwrap().is_empty());
        assert_eq!(
            lab.state.lock().unwrap().foreground.as_ref().unwrap().pid,
            PID
        );

        lab.state.lock().unwrap().views[&PID]
            .exited
            .send_replace(true);
        lists
            .wait_for(|lists| lists.len() == 1 && count(&lists[&second.app_view_id]) == 6)
            .await
            .unwrap();
        assert!(!lists.borrow()[&second.app_view_id].stream_limit_reached);
        assert_eq!(
            viewer.app_view_changes().borrow().views[&first.app_view_id].end_reason,
            End::AppExited
        );
        viewer.start_app_view_windows(APP_ID, MODE).await.unwrap();
        peer.close().await;
        assert!(lab.state.lock().unwrap().views.is_empty());
    })
    .await;
}

#[tokio::test]
async fn either_legacy_peer_keeps_the_single_application_protocol() {
    app_lab(async {
        let lab = Lab::new();
        for flags in [(true, false), (false, true)] {
            let peer = multi_app_peer(&lab, "Viewer", flags).await;
            let first = peer.start().await;
            assert_eq!(first.app_view_id, 0);
            assert!(!peer.viewer.app_view_changes().borrow().multi_supported);
            assert!(matches!(
                peer.viewer.start_app_view(SECOND_APP, MODE).await,
                Err(Error::AppView(Status::Occupied))
            ));
            assert_eq!(peer.viewer.app_view_changes().borrow().display, Some(first));
            peer.viewer.end_app_view().await.unwrap();
            peer.close().await;
        }
    })
    .await;
}
