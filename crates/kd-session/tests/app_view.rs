#![cfg(all(feature = "screen", not(any(target_os = "android", target_os = "ios"))))]

mod support;

use std::{
    cell::Cell,
    sync::{Arc, Mutex},
    time::Duration,
};

use async_trait::async_trait;
use kd_capture::{
    CaptureError, CaptureOptions, Capturer, DisplayInfo, FrameReceiver, LogicalPoint,
};
use kd_proto::v1::{
    self as wire, CloseReason, Feature, Permission, Platform, session_message::Payload,
};
use kd_session::{
    Error, HostSession, ViewerSession,
    runtime::{
        AppViewBackend, AppViewDisplay, AppViewEndReason as End, AppViewLease, AppViewReservation,
        AppViewStatus as Status, AppViewTarget, CollaborationHost, HostCollaborationHandle,
        HostControl, HostHandle, MatchWindowSize, ViewerHandle, advertise_app_view,
        advertise_multi_display, host_hello, viewer_hello,
    },
};
use kd_testkit::{MemoryOptions, pattern::PatternCapturer};
use support::{Action, HostUi, ViewerUi, pair, policy, resources, wait_for};
use tokio::{
    sync::watch,
    task::{JoinHandle, LocalSet},
};

const APP_ID: u64 = 7;
const PID: u32 = 85;
const MODE: MatchWindowSize = MatchWindowSize {
    width: 352,
    height: 240,
    max_width: 640,
    max_height: 480,
    hi_dpi: false,
};

#[derive(Debug, PartialEq, Eq)]
enum Step {
    Created(u32),
    CaptureStarted(u32),
    CaptureStopped(u32),
    Resized(u32),
    Rebuilt(u32),
    Restored(u32),
    Destroyed(u32),
}

#[derive(Default)]
struct Desktop {
    info: Option<DisplayInfo>,
    next_id: u32,
    steps: Vec<Step>,
    was_captured: Option<u32>,
    exited: Option<watch::Sender<bool>>,
    unavailable: Option<Status>,
    fail_capture: bool,
    panel: Vec<Option<AppViewDisplay>>,
}

type State = Arc<Mutex<Desktop>>;

impl Desktop {
    fn install(&mut self, size: MatchWindowSize) -> u32 {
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
        self.info = Some(info);
        self.next_id
    }
}

struct Backend(State, Cell<bool>);

#[async_trait(?Send)]
impl AppViewBackend for Backend {
    fn availability(&self) -> Status {
        self.0
            .lock()
            .unwrap()
            .unavailable
            .unwrap_or(Status::Success)
    }

    async fn list(&self) -> Result<Vec<wire::WorkspaceApp>, Status> {
        self.1.set(true);
        Ok(vec![wire::WorkspaceApp {
            id: APP_ID,
            name: "Browser".into(),
            running: true,
            launchable: true,
            icon_png: vec![137, 80, 78, 71],
            identifier: Some("com.example.browser".into()),
        }])
    }

    fn knows_app(&self, app_id: u64) -> bool {
        self.1.get() && app_id == APP_ID
    }

    async fn start(
        &self,
        app_id: u64,
        size: MatchWindowSize,
        reservation: AppViewReservation,
    ) -> Result<Box<dyn AppViewLease>, Status> {
        assert!(self.knows_app(app_id));
        let (exited, observed) = watch::channel(false);
        let id = {
            let mut desktop = self.0.lock().unwrap();
            assert!(desktop.info.is_none(), "overlapping application displays");
            let id = desktop.install(size);
            desktop.steps.push(Step::Created(id));
            desktop.exited = Some(exited);
            id
        };
        Ok(Box::new(Lease {
            state: self.0.clone(),
            size,
            id,
            observed,
            _reservation: reservation,
        }))
    }

    fn changed(&self, display: Option<AppViewDisplay>) {
        self.0.lock().unwrap().panel.push(display);
    }
}

struct Lease {
    state: State,
    size: MatchWindowSize,
    id: u32,
    observed: watch::Receiver<bool>,
    _reservation: AppViewReservation,
}

impl AppViewLease for Lease {
    fn target(&self) -> AppViewTarget {
        AppViewTarget {
            display: self.id,
            pid: PID,
            app_name: "Browser".into(),
        }
    }

    fn resize(&mut self, size: MatchWindowSize) -> Result<(), Status> {
        let mut desktop = self.state.lock().unwrap();
        assert_eq!(desktop.was_captured, None);
        if size.width > self.size.max_width
            || size.height > self.size.max_height
            || size.hi_dpi != self.size.hi_dpi
        {
            self.id = desktop.install(size);
            desktop.steps.push(Step::Rebuilt(self.id));
            self.size = size;
        } else {
            let info = desktop.info.as_mut().unwrap();
            (info.width, info.height) = (size.width, size.height);
            desktop.steps.push(Step::Resized(self.id));
        }
        Ok(())
    }

    fn exited(&self) -> watch::Receiver<bool> {
        self.observed.clone()
    }

    fn restore(&mut self) -> Result<(), Status> {
        let mut desktop = self.state.lock().unwrap();
        if desktop.info.take().is_some() {
            assert_eq!(
                desktop.was_captured, None,
                "capture must stop before restoration"
            );
            desktop
                .steps
                .extend([Step::Restored(self.id), Step::Destroyed(self.id)]);
            desktop.exited = None;
        }
        Ok(())
    }
}

impl Drop for Lease {
    fn drop(&mut self) {
        if self.state.lock().unwrap().info.is_some() {
            self.restore().unwrap();
        }
    }
}

struct Displays {
    state: State,
    pattern: PatternCapturer,
    app_capture: Option<u32>,
}

impl Displays {
    fn new(state: State) -> Self {
        Self {
            state,
            pattern: PatternCapturer::new(320, 180).unwrap(),
            app_capture: None,
        }
    }
}

impl Capturer for Displays {
    fn displays(&self) -> kd_capture::Result<Vec<DisplayInfo>> {
        PatternCapturer::new(320, 180)?.displays()
    }

    fn app_view_display_info(&self, display: u32) -> kd_capture::Result<DisplayInfo> {
        let state = self.state.lock().unwrap();
        state
            .info
            .as_ref()
            .filter(|_| state.next_id == display)
            .cloned()
            .ok_or_else(|| CaptureError::DisplayNotFound(display.to_string()))
    }

    fn independent_display_capturer(&self) -> Option<Box<dyn Capturer>> {
        Some(Box::new(Self::new(self.state.clone())))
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
        self.pattern.start(display, options)
    }

    fn start_application_on_display(
        &mut self,
        display: u32,
        pid: u32,
        options: CaptureOptions,
    ) -> kd_capture::Result<FrameReceiver> {
        assert_eq!(pid, PID);
        let info = self.app_view_display_info(display)?;
        let mut state = self.state.lock().unwrap();
        if state.fail_capture {
            return Err(CaptureError::Unsupported);
        }
        assert!(state.was_captured.replace(display).is_none());
        state.steps.push(Step::CaptureStarted(display));
        self.app_capture = Some(display);
        self.pattern = PatternCapturer::new(info.width, info.height)?;
        self.pattern.start("pattern-display", options)
    }

    fn stop(&mut self) -> kd_capture::Result<()> {
        if let Some(display) = self.app_capture.take() {
            let mut state = self.state.lock().unwrap();
            assert_eq!(state.was_captured.take(), Some(display));
            state.steps.push(Step::CaptureStopped(display));
        }
        self.pattern.stop()
    }
}

struct Lab {
    state: State,
    collaboration: CollaborationHost,
    control: HostCollaborationHandle,
}

struct Peer {
    viewer: ViewerHandle,
    panel: HostHandle,
    participant: u64,
    input: Arc<Mutex<Vec<Action>>>,
    host_task: JoinHandle<kd_session::Result<kd_session::runtime::SessionEnd>>,
    viewer_task: JoinHandle<kd_session::Result<kd_session::runtime::SessionEnd>>,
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
        }
    }

    async fn join(&self, name: &str, supported: bool, input: bool, multi: bool) -> Peer {
        let mut links = pair(MemoryOptions::default()).await;
        let actions = Arc::default();
        let mut resources = resources(Arc::clone(&actions), 320, 180);
        resources.capturer = Box::new(Displays::new(self.state.clone()));
        let mut host = host_hello(&*resources.encoders);
        host.platform = Platform::Macos as i32;
        if multi {
            advertise_multi_display(&mut host);
        }
        advertise_app_view(&mut host);
        let grants = if input {
            vec![Permission::View, Permission::Input]
        } else {
            vec![Permission::View]
        };
        let mut viewer = viewer_hello(&grants);
        viewer.platform = Platform::Windows as i32;
        advertise_app_view(&mut viewer);
        let caps = viewer.capabilities.as_mut().unwrap();
        caps.codecs = vec![wire::Codec::Vp8 as i32];
        if !supported {
            caps.features
                .retain(|&feature| feature != Feature::AppView as i32);
        }
        let host_ui = HostUi::default();
        let viewer_ui = ViewerUi::default();
        let (accepted, connected) = tokio::join!(
            links.host.authenticate_host(host, policy(input), &host_ui),
            links
                .viewer
                .authenticate_viewer(viewer, &viewer_ui, &mut links.viewer_cache),
        );
        accepted.unwrap();
        connected.unwrap();
        let (host, panel) = HostSession::new(links.host, resources, Box::new(host_ui)).unwrap();
        let host = host
            .with_collaboration(self.collaboration.clone(), name.into())
            .with_app_view(Box::new(Backend(self.state.clone(), Cell::default())));
        let (viewer, handle, _) = ViewerSession::new(links.viewer).unwrap();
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
        loop {
            let frame = frames.recv().await.unwrap();
            if (frame.pixels.width, frame.pixels.height) == (display.width, display.height) {
                break;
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
    tokio::time::timeout(Duration::from_secs(25), LocalSet::new().run_until(exercise))
        .await
        .unwrap();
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
        let shared = list
            .displays
            .iter()
            .find(|display| display.kind() == wire::DisplayKind::AppView)
            .unwrap();
        other
            .viewer
            .subscribe_displays(vec![shared.id])
            .await
            .unwrap();
        other
            .frame(&AppViewDisplay {
                id: shared.id,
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

        lab.transfer(&other).await;
        assert!(matches!(
            other.viewer.take_over_app_view(99, MODE).await,
            Err(Error::AppView(Status::AppNotFound))
        ));
        other.viewer.take_over_app_view(APP_ID, MODE).await.unwrap();
        let ended = owner
            .viewer
            .app_view_changes()
            .wait_for(|state| state.end_reason == End::TakenOver)
            .await
            .unwrap()
            .clone();
        assert!(ended.display.is_none());
        assert_eq!(ended.taken_over_by_participant_id, Some(other.participant));
        assert_eq!(
            lab.state.lock().unwrap().steps,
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
        assert!(lab.state.lock().unwrap().info.is_none());
        legacy.close().await;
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
            .exited
            .as_ref()
            .unwrap()
            .send_replace(true);
        peer.viewer
            .app_view_changes()
            .wait_for(|state| state.end_reason == End::AppExited)
            .await
            .unwrap();
        assert!(lab.state.lock().unwrap().info.is_none());

        let second = peer.start().await;
        peer.frame(&second).await;
        peer.panel.end_app_view().await.unwrap();
        peer.viewer
            .app_view_changes()
            .wait_for(|state| state.end_reason == End::HostEnded)
            .await
            .unwrap();
        assert!(lab.state.lock().unwrap().info.is_none());

        lab.state.lock().unwrap().fail_capture = true;
        assert!(matches!(
            peer.viewer.start_app_view(APP_ID, MODE).await,
            Err(Error::AppView(Status::CaptureFailed))
        ));
        assert!(lab.state.lock().unwrap().info.is_none());
        peer.close().await;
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
