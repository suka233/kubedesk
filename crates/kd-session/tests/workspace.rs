#![cfg(all(
    feature = "workspace",
    feature = "screen",
    feature = "input",
    feature = "clipboard"
))]

#[path = "support/clipboard.rs"]
mod clipboard;
mod support;

use std::{
    collections::HashMap,
    sync::{Arc, Condvar, Mutex},
    time::{Duration, Instant},
};

use kd_capture::{
    CaptureOptions, Capturer, CpuFrame, FrameReceiver, FrameSender, PixelFormat, frame_channel,
};
use kd_proto::v1::{
    self as wire, CloseReason, Feature as Capability, Permission, WorkspaceCaptureMode,
    WorkspaceOrientation, WorkspaceScreenshotDestination as Destination, WorkspaceStatus as Status,
    session_message::Payload, workspace_request::Action,
};
use kd_session::{
    HostSession, ViewerSession,
    runtime::{
        FeatureOptions, HostHandle, RegistryEncoderFactory, ViewerHandle, Workspace,
        WorkspaceDesktop, WorkspaceDisplay, WorkspaceGeometry, WorkspaceSelection,
        WorkspaceZoomPreferences, advertise_workspace, host_hello, viewer_hello,
    },
};
use kd_testkit::{MemoryOptions, pattern::PatternCapturer};
use tokio::sync::{Notify, watch};

fn window(id: u64) -> wire::WorkspaceWindow {
    wire::WorkspaceWindow {
        id,
        app_id: 1,
        title: format!("Notes {id}"),
        minimized: Some(false),
    }
}

#[derive(Default)]
struct State {
    mutations: Vec<(Capability, u64)>,
    journal: Option<u64>,
    restores: Vec<u64>,
    landscape: bool,
    zoom_levels: HashMap<u64, i32>,
    zoom_steps: Vec<(u64, i32)>,
    defer_zoom_cleanup: bool,
    virtual_active: Option<u64>,
    virtual_attempts: usize,
    virtual_stops: usize,
    deny_virtual_move: bool,
    deny_virtual_capture: bool,
    workspace_available: Option<watch::Receiver<bool>>,
    display_opened: bool,
}

const TERMINAL: &str = "com.apple.Terminal";

#[derive(Default)]
struct Preferences(Mutex<i32>);

impl WorkspaceZoomPreferences for Preferences {
    fn level(&self, app: &str) -> i32 {
        assert_eq!(app, TERMINAL);
        *self.0.lock().unwrap()
    }

    fn remember(&self, app: &str, level: i32) -> std::io::Result<()> {
        assert_eq!(app, TERMINAL);
        *self.0.lock().unwrap() = level;
        Ok(())
    }
}

impl State {
    fn zoom(&mut self, window: u64, level: i32) {
        let previous = self.zoom_levels.insert(window, level).unwrap_or_default();
        let change = level - previous;
        self.zoom_steps.extend(std::iter::repeat_n(
            (window, change.signum()),
            change.unsigned_abs() as usize,
        ));
    }
}

#[derive(Default)]
struct Stall {
    entered: Notify,
    wait: Condvar,
    released: Mutex<bool>,
}

impl Stall {
    fn block(&self) {
        self.entered.notify_one();
        let _released = self
            .wait
            .wait_while(self.released.lock().unwrap(), |released| !*released)
            .unwrap();
    }

    async fn wait_until_blocked(&self) {
        tokio::time::timeout(Duration::from_secs(8), self.entered.notified())
            .await
            .unwrap();
    }

    fn release(&self) {
        *self.released.lock().unwrap() = true;
        self.wait.notify_one();
    }
}

struct Desktop {
    state: Arc<Mutex<State>>,
    catalog_stall: Option<Arc<Stall>>,
    zoom_window: Option<u64>,
}
impl WorkspaceDesktop for Desktop {
    fn catalog(&mut self) -> Result<wire::WorkspaceCatalog, Status> {
        if let Some(stall) = &self.catalog_stall {
            stall.block();
        }
        Ok(wire::WorkspaceCatalog {
            apps: vec![wire::WorkspaceApp {
                id: 1,
                name: "Notes".into(),
                running: true,
                launchable: true,
                icon_png: vec![],
                identifier: None,
            }],
            windows: vec![window(10), window(11)],
        })
    }
    fn select(&mut self, id: u64) -> Result<WorkspaceSelection, Status> {
        self.geometry(id)?;
        Ok(WorkspaceSelection {
            window: window(id),
            capture: kd_capture::WindowTarget {
                id: id + 100,
                owner_pid: 1,
            },
        })
    }
    fn geometry(&self, id: u64) -> Result<WorkspaceGeometry, Status> {
        if !matches!(id, 10 | 11) {
            return Err(Status::WindowNotFound);
        }
        let landscape = self.state.lock().unwrap().landscape;
        Ok(WorkspaceGeometry {
            x: 10.0,
            y: 20.0,
            width: if landscape { 80.0 } else { 40.0 },
            height: if landscape { 40.0 } else { 80.0 },
        })
    }
    fn focus(&mut self, _: u64, _: bool) -> Status {
        Status::Success
    }
    fn resize(&mut self, id: u64, screen: &wire::WorkspaceScreen) -> Status {
        let mut state = self.state.lock().unwrap();
        state.journal = Some(id);
        state.landscape = screen.orientation() == WorkspaceOrientation::Landscape;
        Status::Success
    }
    fn restore(&mut self) -> Status {
        let mut state = self.state.lock().unwrap();
        if state
            .workspace_available
            .as_ref()
            .is_some_and(|available| !*available.borrow())
        {
            return Status::Unavailable;
        }
        if let Some(window) = self.zoom_window.take()
            && !state.defer_zoom_cleanup
        {
            state.zoom(window, 0);
        }
        if state.virtual_active.take().is_some() {
            state.virtual_stops += 1;
        }
        if let Some(old) = state.journal.take() {
            state.restores.push(old);
        }
        Status::Success
    }
    fn adjusted(&self, id: u64) -> bool {
        self.state.lock().unwrap().journal == Some(id)
    }
    fn app_action(&mut self, action: Capability, id: u64) -> Status {
        if id != 1 {
            return Status::AppNotFound;
        }
        self.state.lock().unwrap().mutations.push((action, id));
        Status::Success
    }
    fn close_window(&mut self, id: u64) -> Status {
        self.state
            .lock()
            .unwrap()
            .mutations
            .push((Capability::WorkspaceCloseWindow, id));
        Status::Success
    }
    fn prepare_zoom(&mut self, id: u64, allow_input: bool) -> Option<wire::WorkspaceZoomState> {
        if id != 10 {
            return None;
        }
        let mut state = self.state.lock().unwrap();
        if allow_input && self.zoom_window != Some(id) {
            state.zoom(id, 0);
            self.zoom_window = Some(id);
        }
        Some(wire::WorkspaceZoomState {
            app_identifier: TERMINAL.into(),
            input_id: 0,
            level: state.zoom_levels.get(&id).copied().unwrap_or_default(),
        })
    }

    fn zoom(
        &mut self,
        id: u64,
        level: i32,
        relative: bool,
    ) -> (Status, Option<wire::WorkspaceZoomState>) {
        let Some(mut zoom) = self.prepare_zoom(id, true) else {
            return (Status::Unsupported, None);
        };
        if relative {
            zoom.level += level;
        } else {
            zoom.level = level;
        }
        self.state.lock().unwrap().zoom(id, zoom.level);
        (Status::Success, Some(zoom))
    }

    fn move_to_virtual_display(
        &mut self,
        id: u64,
        screen: &wire::WorkspaceScreen,
    ) -> Result<WorkspaceDisplay, Status> {
        let mut state = self.state.lock().unwrap();
        state.virtual_attempts += 1;
        if state.deny_virtual_move {
            return Err(Status::Unavailable);
        }
        state.virtual_active = Some(id);
        state.journal = Some(id);
        state.landscape = screen.orientation() == WorkspaceOrientation::Landscape;
        Ok(WorkspaceDisplay {
            id: 1,
            bounds: kd_capture::Rect {
                x: 0,
                y: 0,
                width: screen.width,
                height: screen.height,
            },
        })
    }

    fn discard_virtual_display(&mut self) -> Status {
        self.restore()
    }
}

struct Capture {
    desktop: PatternCapturer,
    window: Option<FrameSender>,
    state: Arc<Mutex<State>>,
    capture_stall: Option<Arc<Stall>>,
    display_started: bool,
}

impl Capture {
    fn new(state: Arc<Mutex<State>>, capture_stall: Option<Arc<Stall>>) -> Self {
        Self {
            desktop: PatternCapturer::new(320, 180).unwrap(),
            window: None,
            state,
            capture_stall,
            display_started: false,
        }
    }
}

impl Capturer for Capture {
    fn displays(&self) -> kd_capture::Result<Vec<kd_capture::DisplayInfo>> {
        self.desktop.displays()
    }
    fn start(&mut self, id: &str, options: CaptureOptions) -> kd_capture::Result<FrameReceiver> {
        let mut state = self.state.lock().unwrap();
        if state.workspace_available.is_some()
            && std::mem::replace(&mut state.display_opened, true)
            && !self.display_started
        {
            // A cold display capture can start successfully and then wait for damage.
            let (sender, frames) = frame_channel();
            self.window = Some(sender);
            return Ok(frames);
        }
        self.display_started = true;
        drop(state);
        self.window = None;
        self.desktop.start(id, options)
    }
    fn start_window(
        &mut self,
        target: kd_capture::WindowTarget,
        _: CaptureOptions,
    ) -> kd_capture::Result<FrameReceiver> {
        assert!(matches!(target.id, 110 | 111));
        if target.id == 111
            && let Some(stall) = &self.capture_stall
        {
            stall.block();
        }
        let (sender, receiver) = frame_channel();
        let (width, height) = if self.state.lock().unwrap().landscape {
            (160, 80)
        } else {
            (80, 160)
        };
        sender.send(CpuFrame {
            width,
            height,
            stride: width as usize * 4,
            format: PixelFormat::Bgra,
            data: [25, 60, 110, 255]
                .repeat(width as usize * height as usize)
                .into(),
            timestamp: Instant::now(),
            dirty_rects: None,
        });
        self.window = Some(sender);
        Ok(receiver)
    }
    fn start_virtual_workspace(
        &mut self,
        display: u32,
        target: kd_capture::WindowTarget,
        options: CaptureOptions,
    ) -> kd_capture::Result<FrameReceiver> {
        assert_eq!(display, 1);
        {
            let state = self.state.lock().unwrap();
            assert_eq!(state.virtual_active, Some(target.id - 100));
            if state.deny_virtual_capture {
                return Err(kd_capture::CaptureError::Unsupported);
            }
        }
        self.start_window(target, options)
    }
    fn stop(&mut self) -> kd_capture::Result<()> {
        self.window = None;
        self.desktop.stop()
    }
}

fn screen(landscape: bool) -> Action {
    let (width, height, orientation) = if landscape {
        (1800, 900, WorkspaceOrientation::Landscape)
    } else {
        (900, 1800, WorkspaceOrientation::Portrait)
    };
    Action::ReportScreen(wire::WorkspaceScreen {
        width,
        height,
        scale: 2.0,
        orientation: orientation as i32,
    })
}

struct Fixture {
    host: HostSession,
    host_handle: HostHandle,
    viewer: ViewerSession,
    viewer_handle: ViewerHandle,
    frames: kd_session::runtime::FrameReceiver,
    workspace: Workspace,
    injected: Arc<Mutex<Vec<support::Action>>>,
    state: Arc<Mutex<State>>,
    clipboard: Arc<clipboard::FakeClipboard>,
}

const REQUESTED: [Permission; 3] = [
    Permission::View,
    Permission::Input,
    Permission::ClipboardWrite,
];

async fn setup(
    input: bool,
    catalog_stall: Option<Arc<Stall>>,
    capture_stall: Option<Arc<Stall>>,
) -> Fixture {
    setup_with(
        input,
        catalog_stall,
        capture_stall,
        Arc::default(),
        None,
        None,
    )
    .await
}

async fn setup_with(
    input: bool,
    catalog_stall: Option<Arc<Stall>>,
    capture_stall: Option<Arc<Stall>>,
    state: Arc<Mutex<State>>,
    preferences: Option<Arc<Preferences>>,
    virtual_display: Option<bool>,
) -> Fixture {
    let mut pair = support::pair(MemoryOptions::default()).await;
    let host_ui = support::HostUi::default();
    let viewer_ui = support::ViewerUi::default();
    let policy = support::policy(input);
    let mut hello = host_hello(&RegistryEncoderFactory);
    let mut operations = vec![
        Capability::WorkspaceList,
        Capability::WorkspaceOpenApp,
        Capability::WorkspaceCloseWindow,
        Capability::WorkspaceNewWindow,
        Capability::WorkspaceQuitApp,
        Capability::WorkspaceSelect,
        Capability::WorkspaceResize,
        Capability::WorkspaceScreenshot,
        Capability::WorkspaceClipboard,
    ];
    if preferences.is_some() {
        operations.push(Capability::WorkspaceZoom);
    }
    if virtual_display == Some(true) {
        operations.push(Capability::WorkspaceVirtualDisplay);
    }
    advertise_workspace(&mut hello, &operations);
    if input {
        policy
            .lock()
            .unwrap()
            .permissions
            .push(Permission::ClipboardWrite);
    }
    let (host, viewer) = tokio::join!(
        pair.host.authenticate_host(hello, policy, &host_ui),
        pair.viewer.authenticate_viewer(
            viewer_hello(&REQUESTED),
            &viewer_ui,
            &mut pair.viewer_cache
        )
    );
    host.unwrap();
    viewer.unwrap();
    let injected = Arc::new(Mutex::new(Vec::new()));
    let mut resources = support::resources(injected.clone(), 320, 180);
    let available = state.lock().unwrap().workspace_available.clone();
    if available.is_some() {
        resources.capturer = Box::new(Capture::new(state.clone(), None));
    }
    let clipboard = Arc::new(clipboard::FakeClipboard::default());
    let (host, host_handle) = HostSession::new(pair.host, resources, Box::new(host_ui)).unwrap();
    let capture_state = state.clone();
    let capture: Arc<kd_session::runtime::WorkspaceCaptureFactory> = Arc::new(move || {
        Ok(Box::new(Capture::new(
            capture_state.clone(),
            capture_stall.clone(),
        )))
    });
    let displays = available.is_none().then(|| capture.clone());
    let host = host
        .with_workspace_captures(
            Box::new(Desktop {
                state: state.clone(),
                catalog_stall,
                zoom_window: None,
            }),
            capture,
            displays,
            available,
        )
        .unwrap();
    let host = if virtual_display == Some(false) {
        host.with_unavailable_virtual_display()
    } else {
        host
    };
    let (host, _) = host.with_features(FeatureOptions {
        clipboard: Some(clipboard.clone()),
        ..Default::default()
    });
    let (viewer, viewer_handle, frames) = ViewerSession::new(pair.viewer).unwrap();
    let (viewer, features) = viewer.with_features(FeatureOptions {
        workspace_zoom: preferences
            .map(|preferences| preferences as Arc<dyn WorkspaceZoomPreferences>),
        ..Default::default()
    });
    Fixture {
        host,
        host_handle,
        viewer,
        viewer_handle,
        frames,
        workspace: features.workspace().unwrap(),
        injected,
        state,
        clipboard,
    }
}

async fn exercise(input: bool) {
    let Fixture {
        host,
        host_handle,
        viewer,
        viewer_handle: handle,
        mut frames,
        workspace,
        injected,
        state,
        clipboard,
    } = setup(input, None, None).await;
    let exercise = async {
        let display = handle.wait_displays().await.unwrap().displays[0].id;
        handle.select_display(display).await.unwrap();
        assert_eq!(frames.recv().await.unwrap().display_id, display);
        let list = workspace
            .request(Action::Refresh(wire::WorkspaceEmpty {}))
            .await
            .unwrap();
        assert_eq!(list.response.catalog.unwrap().windows.len(), 2);
        assert_eq!(
            workspace
                .request(Action::OpenApp(555))
                .await
                .unwrap()
                .response
                .status(),
            if input {
                Status::AppNotFound
            } else {
                Status::PermissionDenied
            }
        );
        if !input {
            for action in [
                Action::OpenApp(1),
                Action::NewWindow(1),
                Action::CloseWindow(10),
                Action::QuitApp(wire::WorkspaceQuit {
                    app_id: 1,
                    confirmed: true,
                }),
                Action::Screenshot(Destination::HostClipboard as i32),
            ] {
                assert_eq!(
                    workspace.request(action).await.unwrap().response.status(),
                    Status::PermissionDenied
                );
            }
            assert!(state.lock().unwrap().mutations.is_empty());
        } else {
            assert_eq!(
                workspace
                    .request(Action::OpenApp(1))
                    .await
                    .unwrap()
                    .response
                    .status(),
                Status::Success
            );
            assert_eq!(
                workspace
                    .request(Action::QuitApp(wire::WorkspaceQuit {
                        app_id: 1,
                        confirmed: false
                    }))
                    .await
                    .unwrap()
                    .response
                    .status(),
                Status::ConfirmationRequired
            );
            assert_eq!(
                state.lock().unwrap().mutations.as_slice(),
                [(Capability::WorkspaceOpenApp, 1)]
            );
        }

        workspace.request(screen(false)).await.unwrap();
        let mut targets = workspace.target_changes();
        let select = workspace
            .request(Action::SelectWindow(10))
            .await
            .unwrap()
            .response;
        assert_eq!(select.status(), Status::Success);
        assert_eq!(
            select.resize_status(),
            if input {
                Status::Success
            } else {
                Status::PermissionDenied
            }
        );
        let first_target = targets
            .wait_for(Option::is_some)
            .await
            .unwrap()
            .clone()
            .unwrap();
        loop {
            let frame = frames.recv().await.unwrap();
            if frame.display_id != display {
                assert_eq!((frame.pixels.width, frame.pixels.height), (80, 160));
                break;
            }
        }
        let png = workspace
            .request(Action::Screenshot(Destination::Controller as i32))
            .await
            .unwrap()
            .png;
        let png = image::load_from_memory(&png).unwrap().into_rgba8();
        assert_eq!(png.dimensions(), (80, 160));
        assert_eq!(png.get_pixel(0, 0).0, [110, 60, 25, 255]);
        if input {
            assert_eq!(
                workspace
                    .request(Action::Screenshot(Destination::HostClipboard as i32))
                    .await
                    .unwrap()
                    .response
                    .status(),
                Status::Success
            );
            assert!(matches!(
                clipboard.contents().as_slice(),
                [kd_clipboard::ClipboardContent::Image(_)]
            ));
            handle
                .send_input(Payload::MouseMove(wire::MouseMove {
                    display_id: first_target.input_id,
                    x: 4,
                    y: 6,
                }))
                .await
                .unwrap();
            support::wait_for(|| {
                injected
                    .lock()
                    .unwrap()
                    .contains(&support::Action::Move(display, 12.0, 23.0))
            })
            .await;
            workspace.request(screen(true)).await.unwrap();
            let rotated = targets
                .wait_for(|target| target.as_ref().is_some_and(|target| target.width == 160))
                .await
                .unwrap()
                .clone()
                .unwrap();
            assert_ne!(rotated.input_id, first_target.input_id);
            workspace.request(Action::SelectWindow(11)).await.unwrap();
            assert_eq!(state.lock().unwrap().restores, [10]);
            host_handle
                .set_permissions(vec![Permission::View])
                .await
                .unwrap();
            support::wait_for(|| !handle.permissions().contains(&Permission::Input)).await;
            support::wait_for(|| state.lock().unwrap().restores == [10, 11]).await;
            host_handle
                .set_permissions(REQUESTED.to_vec())
                .await
                .unwrap();
            support::wait_for(|| handle.permissions().contains(&Permission::Input)).await;
            assert_eq!(
                workspace
                    .request(screen(false))
                    .await
                    .unwrap()
                    .response
                    .resize_status(),
                Status::Success
            );
        } else {
            assert!(!first_target.adjusted);
        }
        let leave = workspace
            .request(Action::Leave(wire::WorkspaceEmpty {}))
            .await
            .unwrap();
        assert_eq!(leave.response.status(), Status::Success);
        targets.wait_for(Option::is_none).await.unwrap();
        while frames.recv().await.unwrap().display_id != display {}
        if input {
            assert_eq!(state.lock().unwrap().restores, [10, 11, 11]);
            workspace.request(screen(false)).await.unwrap();
            workspace.request(Action::SelectWindow(10)).await.unwrap();
        }
        handle.close(CloseReason::Normal).await.unwrap();
    };
    let (host, viewer, ()) = tokio::time::timeout(Duration::from_secs(20), async {
        tokio::join!(host.run(), viewer.run(), exercise)
    })
    .await
    .unwrap();
    host.unwrap();
    viewer.unwrap();
    assert_eq!(state.lock().unwrap().journal, None);
    if input {
        assert_eq!(state.lock().unwrap().restores, [10, 11, 11, 10]);
    }
}

#[tokio::test]
async fn authorized_workspace_switches_sources_without_restarting_the_session() {
    exercise(true).await;
}

#[tokio::test]
async fn view_only_workspace_cannot_mutate_windows_or_clipboard() {
    exercise(false).await;
}

#[tokio::test]
async fn service_workspace_returns_to_live_display_when_helper_becomes_unavailable() {
    service_workspace_exit(true).await;
}

#[tokio::test]
async fn service_workspace_returns_to_live_display_after_leave() {
    service_workspace_exit(false).await;
}

async fn service_workspace_exit(helper_unavailable: bool) {
    let (available, observed) = watch::channel(true);
    let Fixture {
        host,
        viewer,
        viewer_handle,
        mut frames,
        workspace,
        state,
        ..
    } = setup_with(
        true,
        None,
        None,
        Arc::new(Mutex::new(State {
            workspace_available: Some(observed),
            ..State::default()
        })),
        None,
        None,
    )
    .await;
    let check = async {
        let display = viewer_handle.wait_displays().await.unwrap().displays[0].id;
        viewer_handle.select_display(display).await.unwrap();
        assert_eq!(frames.recv().await.unwrap().display_id, display);
        workspace.request(screen(false)).await.unwrap();
        assert_eq!(
            workspace
                .request(Action::SelectWindow(10))
                .await
                .unwrap()
                .response
                .status(),
            Status::Success
        );
        let mut targets = workspace.target_changes();
        targets.wait_for(Option::is_some).await.unwrap();
        loop {
            let frame = frames.recv().await.unwrap();
            if frame.display_id != display {
                assert_eq!((frame.pixels.width, frame.pixels.height), (80, 160));
                break;
            }
        }
        if helper_unavailable {
            available.send_replace(false);
        } else {
            assert_eq!(
                workspace
                    .request(Action::Leave(wire::WorkspaceEmpty {}))
                    .await
                    .unwrap()
                    .response
                    .status(),
                Status::Success
            );
            assert_eq!(state.lock().unwrap().restores, [10]);
        }
        targets.wait_for(Option::is_none).await.unwrap();
        let before = viewer_handle.stats().decoded_frames;
        tokio::time::timeout(Duration::from_secs(4), async {
            for _ in 0..3 {
                loop {
                    let frame = frames.recv().await.unwrap();
                    if frame.display_id == display {
                        assert_eq!((frame.pixels.width, frame.pixels.height), (320, 180));
                        break;
                    }
                }
            }
        })
        .await
        .expect("desktop video did not resume after workspace exit");
        support::wait_for(|| viewer_handle.stats().decoded_frames >= before + 3).await;
        viewer_handle.close(CloseReason::Normal).await.unwrap();
    };
    let (host, viewer, ()) = tokio::time::timeout(Duration::from_secs(15), async {
        tokio::join!(host.run(), viewer.run(), check)
    })
    .await
    .unwrap();
    host.unwrap();
    viewer.unwrap();
}

#[tokio::test]
async fn blocked_catalog_times_out_while_desktop_video_and_input_continue() {
    let stall = Arc::new(Stall::default());
    let Fixture {
        host,
        viewer,
        viewer_handle,
        mut frames,
        workspace,
        injected,
        ..
    } = setup(true, Some(stall.clone()), None).await;
    let check = async {
        let display = viewer_handle.wait_displays().await.unwrap().displays[0].id;
        viewer_handle.select_display(display).await.unwrap();
        let first = frames.recv().await.unwrap().pixels.pts;
        let catalog = tokio::spawn(async move {
            workspace
                .request(Action::Refresh(wire::WorkspaceEmpty {}))
                .await
        });
        stall.wait_until_blocked().await;
        loop {
            let frame = frames.recv().await.unwrap();
            assert_eq!(frame.display_id, display);
            if frame.pixels.pts > first + 100_000 {
                break;
            }
        }
        viewer_handle
            .send_input(Payload::MouseMove(wire::MouseMove {
                display_id: display,
                x: 40,
                y: 50,
            }))
            .await
            .unwrap();
        viewer_handle
            .send_input(Payload::KeyEvent(wire::KeyEvent {
                usage_code: 4,
                mode: wire::KeyMode::Mapped as i32,
                state: wire::KeyState::Down as i32,
                ..Default::default()
            }))
            .await
            .unwrap();
        support::wait_for(|| {
            let actions = injected.lock().unwrap();
            actions.contains(&support::Action::Move(display, 40.0, 50.0))
                && actions.contains(&support::Action::Key(kd_input::HidUsage::keyboard(4), true))
        })
        .await;
        assert!(!catalog.is_finished());
        assert_eq!(
            catalog.await.unwrap().unwrap().response.status(),
            Status::Timeout
        );
        stall.release();
        viewer_handle.close(CloseReason::Normal).await.unwrap();
    };
    let (host, viewer, ()) = tokio::time::timeout(Duration::from_secs(25), async {
        tokio::join!(host.run(), viewer.run(), check)
    })
    .await
    .unwrap();
    host.unwrap();
    viewer.unwrap();
}

#[tokio::test]
async fn blocked_window_capture_times_out_and_falls_back_to_the_display() {
    let stall = Arc::new(Stall::default());
    let Fixture {
        host,
        viewer,
        viewer_handle,
        mut frames,
        workspace,
        state,
        ..
    } = setup(true, None, Some(stall.clone())).await;
    let check = async {
        let display = viewer_handle.wait_displays().await.unwrap().displays[0].id;
        viewer_handle.select_display(display).await.unwrap();
        assert_eq!(frames.recv().await.unwrap().display_id, display);
        workspace.request(screen(false)).await.unwrap();
        assert_eq!(
            workspace
                .request(Action::SelectWindow(10))
                .await
                .unwrap()
                .response
                .status(),
            Status::Success
        );
        while frames.recv().await.unwrap().display_id == display {}
        let requests = workspace.clone();
        let selecting =
            tokio::spawn(async move { requests.request(Action::SelectWindow(11)).await });
        stall.wait_until_blocked().await;
        assert_eq!(state.lock().unwrap().journal, Some(11));
        assert_eq!(
            selecting.await.unwrap().unwrap().response.status(),
            Status::Timeout
        );
        assert_eq!(state.lock().unwrap().restores, [10, 11]);
        let mut targets = workspace.target_changes();
        targets.wait_for(Option::is_none).await.unwrap();
        while frames.recv().await.unwrap().display_id != display {}
        assert_eq!(
            workspace
                .request(Action::Leave(wire::WorkspaceEmpty {}))
                .await
                .unwrap()
                .response
                .status(),
            Status::Success
        );
        viewer_handle.close(CloseReason::Normal).await.unwrap();
    };
    let (host, viewer, ()) = tokio::time::timeout(Duration::from_secs(30), async {
        tokio::join!(host.run(), viewer.run(), check)
    })
    .await
    .unwrap();
    stall.release();
    host.unwrap();
    viewer.unwrap();
}

#[tokio::test]
async fn disconnect_restores_placement_before_blocked_capture_returns() {
    let stall = Arc::new(Stall::default());
    let Fixture {
        host,
        host_handle,
        viewer,
        viewer_handle,
        workspace,
        state,
        mut frames,
        ..
    } = setup(true, None, Some(stall.clone())).await;
    let check = async {
        let display = viewer_handle.wait_displays().await.unwrap().displays[0].id;
        viewer_handle.select_display(display).await.unwrap();
        let first = frames.recv().await.unwrap();
        workspace.request(screen(false)).await.unwrap();
        let selecting =
            tokio::spawn(async move { workspace.request(Action::SelectWindow(11)).await });
        stall.wait_until_blocked().await;
        assert_eq!(state.lock().unwrap().journal, Some(11));
        let mut events = host_handle.subscribe();
        while frames.recv().await.unwrap().pixels.pts <= first.pixels.pts + 100_000 {}
        tokio::time::timeout(Duration::from_secs(5), async {
            loop {
                if matches!(
                    events.recv().await.unwrap(),
                    kd_session::runtime::SessionEvent::Congestion(_)
                ) {
                    break;
                }
            }
        })
        .await
        .unwrap();
        assert!(!selecting.is_finished());
        viewer_handle.close(CloseReason::Normal).await.unwrap();
    };
    let (host, viewer, ()) = tokio::time::timeout(Duration::from_secs(8), async {
        tokio::join!(host.run(), viewer.run(), check)
    })
    .await
    .unwrap();
    assert_eq!(state.lock().unwrap().journal, None);
    assert_eq!(state.lock().unwrap().restores, [11]);
    stall.release();
    host.unwrap();
    viewer.unwrap();
}

#[tokio::test]
async fn leaving_while_window_capture_is_blocked_restores_placement() {
    let stall = Arc::new(Stall::default());
    let Fixture {
        host,
        viewer,
        viewer_handle,
        workspace,
        state,
        ..
    } = setup(true, None, Some(stall.clone())).await;
    let check = async {
        workspace.request(screen(false)).await.unwrap();
        let requests = workspace.clone();
        let selecting =
            tokio::spawn(async move { requests.request(Action::SelectWindow(11)).await });
        stall.wait_until_blocked().await;
        assert_eq!(state.lock().unwrap().journal, Some(11));
        let left = tokio::time::timeout(
            Duration::from_secs(6),
            workspace.request(Action::Leave(wire::WorkspaceEmpty {})),
        )
        .await
        .unwrap()
        .unwrap();
        assert_eq!(left.response.status(), Status::Success);
        assert_eq!(
            selecting.await.unwrap().unwrap().response.status(),
            Status::Unavailable
        );
        assert_eq!(state.lock().unwrap().restores, [11]);
        assert!(workspace.current_target().is_none());
        viewer_handle.close(CloseReason::Normal).await.unwrap();
    };
    let (host, viewer, ()) = tokio::time::timeout(Duration::from_secs(15), async {
        tokio::join!(host.run(), viewer.run(), check)
    })
    .await
    .unwrap();
    assert_eq!(state.lock().unwrap().journal, None);
    stall.release();
    host.unwrap();
    viewer.unwrap();
}

async fn zoom_request(
    workspace: &Workspace,
    input_id: u64,
    level: i32,
    relative: bool,
) -> wire::WorkspaceResponse {
    workspace
        .request(Action::Zoom(wire::WorkspaceZoomRequest {
            input_id,
            level,
            relative,
        }))
        .await
        .unwrap()
        .response
}

#[tokio::test]
async fn zoom_memory_applies_after_switch_and_reconciles_pending_steps_on_reconnect() {
    let state = Arc::new(Mutex::new(State::default()));
    let preferences = Arc::new(Preferences::default());
    let Fixture {
        host,
        viewer,
        viewer_handle,
        workspace,
        ..
    } = setup_with(
        true,
        None,
        None,
        state.clone(),
        Some(preferences.clone()),
        None,
    )
    .await;
    let check = async {
        workspace.request(screen(false)).await.unwrap();
        let first = workspace
            .request(Action::SelectWindow(10))
            .await
            .unwrap()
            .response
            .zoom
            .unwrap();
        for expected in 1..=2 {
            let reply = zoom_request(&workspace, first.input_id, 1, true).await;
            assert_eq!(reply.zoom.unwrap().level, expected);
        }
        let second = workspace
            .request(Action::SelectWindow(11))
            .await
            .unwrap()
            .response;
        assert!(second.zoom.is_none());
        assert_eq!(
            zoom_request(&workspace, first.input_id, 1, true)
                .await
                .status(),
            Status::WindowNotFound
        );
        assert_eq!(
            state.lock().unwrap().zoom_steps,
            [(10, 1), (10, 1), (10, -1), (10, -1)]
        );
        let switched = workspace
            .request(Action::SelectWindow(10))
            .await
            .unwrap()
            .response;
        assert_eq!(switched.zoom_status(), Status::Success);
        assert_eq!(switched.zoom.unwrap().level, 2);
        state.lock().unwrap().defer_zoom_cleanup = true;
        viewer_handle.close(CloseReason::Normal).await.unwrap();
    };
    let (host, viewer, ()) = tokio::time::timeout(Duration::from_secs(15), async {
        tokio::join!(host.run(), viewer.run(), check)
    })
    .await
    .unwrap();
    host.unwrap();
    viewer.unwrap();
    assert_eq!(preferences.level(TERMINAL), 2);
    {
        let mut state = state.lock().unwrap();
        assert_eq!(state.zoom_levels.get(&10), Some(&2));
        state.defer_zoom_cleanup = false;
        state.zoom_steps.clear();
    }

    let Fixture {
        host,
        viewer,
        viewer_handle,
        workspace,
        ..
    } = setup_with(
        true,
        None,
        None,
        state.clone(),
        Some(preferences.clone()),
        None,
    )
    .await;
    let check = async {
        workspace.request(screen(false)).await.unwrap();
        let same = workspace
            .request(Action::SelectWindow(10))
            .await
            .unwrap()
            .response
            .zoom
            .unwrap();
        assert_eq!(same.level, 2);
        assert_eq!(
            state.lock().unwrap().zoom_steps,
            [(10, -1), (10, -1), (10, 1), (10, 1)]
        );
        assert_eq!(
            zoom_request(&workspace, same.input_id, 0, false)
                .await
                .zoom
                .unwrap()
                .level,
            0
        );
        assert_eq!(preferences.level(TERMINAL), 0);
        viewer_handle.close(CloseReason::Normal).await.unwrap();
    };
    let (host, viewer, ()) = tokio::time::timeout(Duration::from_secs(15), async {
        tokio::join!(host.run(), viewer.run(), check)
    })
    .await
    .unwrap();
    host.unwrap();
    viewer.unwrap();
}

#[tokio::test]
async fn virtual_display_lifecycle_and_fallback_preserve_window_capture() {
    for (available, deny_move, deny_capture) in [
        (true, false, false),
        (true, true, false),
        (true, false, true),
        (false, false, false),
    ] {
        let state = Arc::new(Mutex::new(State {
            deny_virtual_move: deny_move,
            deny_virtual_capture: deny_capture,
            ..Default::default()
        }));
        let Fixture {
            host,
            viewer,
            viewer_handle,
            workspace,
            ..
        } = setup_with(true, None, None, state.clone(), None, Some(available)).await;
        let check = async {
            assert_eq!(
                workspace
                    .operations()
                    .contains(&Capability::WorkspaceVirtualDisplay),
                available
            );
            workspace.request(screen(false)).await.unwrap();
            let mut targets = workspace.target_changes();
            let result = workspace
                .request(Action::SelectWindow(10))
                .await
                .unwrap()
                .response;
            assert_eq!(result.status(), Status::Success);
            let target = targets
                .wait_for(Option::is_some)
                .await
                .unwrap()
                .clone()
                .unwrap();
            assert_eq!(
                target.capture_mode(),
                if !available || deny_move || deny_capture {
                    WorkspaceCaptureMode::VirtualDisplayFallback
                } else {
                    WorkspaceCaptureMode::VirtualDisplay
                }
            );
            {
                let state = state.lock().unwrap();
                assert_eq!(state.virtual_attempts, usize::from(available));
                assert_eq!(
                    state.virtual_active,
                    (available && !deny_move && !deny_capture).then_some(10)
                );
                assert_eq!(state.virtual_stops, usize::from(deny_capture));
                assert_eq!(state.journal, Some(10));
            }
            assert_eq!(
                workspace
                    .request(Action::Leave(wire::WorkspaceEmpty {}))
                    .await
                    .unwrap()
                    .response
                    .status(),
                Status::Success
            );
            assert_eq!(state.lock().unwrap().virtual_active, None);
            assert_eq!(
                state.lock().unwrap().virtual_stops,
                usize::from(available && !deny_move)
            );
            viewer_handle.close(CloseReason::Normal).await.unwrap();
        };
        let (host, viewer, ()) = tokio::time::timeout(Duration::from_secs(15), async {
            tokio::join!(host.run(), viewer.run(), check)
        })
        .await
        .unwrap();
        host.unwrap();
        viewer.unwrap();
        assert_eq!(state.lock().unwrap().journal, None);
    }
}
