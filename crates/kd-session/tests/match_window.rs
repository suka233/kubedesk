#![cfg(all(feature = "screen", not(any(target_os = "android", target_os = "ios"))))]

mod support;

use std::{
    sync::{Arc, Mutex},
    time::Duration,
};

use async_trait::async_trait;
use kd_capture::{CaptureOptions, Capturer, DisplayInfo, FrameReceiver, frame_channel};
use kd_input::HidUsage;
use kd_proto::v1::{
    CloseReason, Codec, DisplayList, Feature, KeyEvent, KeyMode, KeyState, MouseMove, Permission,
    Platform, QualityRequest, VirtualDisplayStatus as Status, session_message::Payload,
};
use kd_session::{
    Error, HostSession, ViewerSession,
    runtime::{
        HostHandle, MatchWindowBackend, MatchWindowLease, MatchWindowSize, MatchedDisplay,
        SessionEnd, SessionEvent, ViewerHandle, advertise_match_window, advertise_multi_display,
        advertise_virtual_display, host_hello, viewer_hello,
    },
};
use kd_testkit::{MemoryOptions, pattern::PatternCapturer};
use support::{Action, HostUi, ViewerUi, pair, policy, resources, wait_for};
use tokio::sync::oneshot;

const TIMEOUT: Duration = Duration::from_secs(15);
const SIZE: MatchWindowSize = MatchWindowSize {
    width: 352,
    height: 240,
    max_width: 500,
    max_height: 400,
    hi_dpi: false,
};

#[derive(Debug, PartialEq, Eq)]
enum Step {
    SaveWindows(String),
    Primary,
    Move,
    Apply,
    Replace,
    RestoreLayout,
    RestoreWindows,
    Destroy,
}

#[derive(Default)]
struct Desktop {
    active: Option<DisplayInfo>,
    effective_mode: Option<MatchWindowSize>,
    owner: Option<&'static str>,
    failure: Option<Status>,
    fail_move: bool,
    fail_capture: bool,
    start_gate: Option<(oneshot::Sender<()>, oneshot::Receiver<()>)>,
    next_id: u32,
    steps: Vec<Step>,
    panel: Vec<Option<MatchedDisplay>>,
}

type State = Arc<Mutex<Desktop>>;

struct Lease {
    state: State,
    mode: MatchWindowSize,
}

fn new_display(desktop: &mut Desktop, mode: MatchWindowSize) -> DisplayInfo {
    let mut display = PatternCapturer::new(mode.width, mode.height)
        .unwrap()
        .displays()
        .unwrap()
        .remove(0);
    desktop.next_id += 1;
    display.id = format!("match-{}", desktop.next_id);
    display.is_virtual = true;
    display.scale_factor = if mode.hi_dpi { 2.0 } else { 1.0 };
    display
}

impl MatchWindowLease for Lease {
    fn display(&self) -> Result<DisplayInfo, Status> {
        self.state
            .lock()
            .unwrap()
            .active
            .clone()
            .ok_or(Status::NotFound)
    }

    fn resize(&mut self, mode: MatchWindowSize) -> Result<(), Status> {
        let mut state = self.state.lock().unwrap();
        let actual = state.effective_mode.take().unwrap_or(mode);
        if mode.width > self.mode.max_width
            || mode.height > self.mode.max_height
            || mode.hi_dpi != self.mode.hi_dpi
        {
            state.steps.push(Step::Replace);
            state.active = Some(new_display(&mut state, actual));
            self.mode = MatchWindowSize {
                hi_dpi: actual.hi_dpi,
                ..mode
            };
        } else {
            state.steps.push(Step::Apply);
            let display = state.active.as_mut().unwrap();
            (display.width, display.height) = (actual.width, actual.height);
        }
        Ok(())
    }

    fn restore(&mut self) -> Result<(), Status> {
        let mut state = self.state.lock().unwrap();
        if state.active.is_some() {
            state
                .steps
                .extend([Step::RestoreLayout, Step::RestoreWindows, Step::Destroy]);
            state.active = None;
            state.owner = None;
        }
        Ok(())
    }
}

impl Drop for Lease {
    fn drop(&mut self) {
        let _ = self.restore();
    }
}

struct Backend(State, &'static str);

#[async_trait(?Send)]
impl MatchWindowBackend for Backend {
    fn availability(&self) -> Status {
        let state = self.0.lock().unwrap();
        if state.owner.is_some_and(|owner| owner != self.1) {
            Status::Occupied
        } else {
            state.failure.unwrap_or(Status::Success)
        }
    }

    async fn start(
        &self,
        source: &DisplayInfo,
        mode: MatchWindowSize,
    ) -> Result<Box<dyn MatchWindowLease>, Status> {
        let (actual, fail_move, start_gate) = {
            let mut state = self.0.lock().unwrap();
            if state.owner.is_some() {
                return Err(Status::Occupied);
            }
            state.owner = Some(self.1);
            let actual = state.effective_mode.take().unwrap_or(mode);
            state.active = Some(new_display(&mut state, actual));
            state.steps.extend([
                Step::SaveWindows(source.id.clone()),
                Step::Primary,
                Step::Move,
            ]);
            (actual, state.fail_move, state.start_gate.take())
        };
        let lease = Lease {
            state: self.0.clone(),
            mode: MatchWindowSize {
                hi_dpi: actual.hi_dpi,
                ..mode
            },
        };
        if let Some((entered, release)) = start_gate {
            let _ = entered.send(());
            let _ = release.await;
        }
        if fail_move {
            return Err(Status::MoveFailed);
        }
        Ok(Box::new(lease))
    }

    fn changed(&self, display: Option<MatchedDisplay>) {
        self.0.lock().unwrap().panel.push(display);
    }
}

struct Displays {
    state: State,
    physical: PatternCapturer,
    matched: Option<PatternCapturer>,
}

impl Displays {
    fn new(state: State) -> Self {
        Self {
            state,
            physical: PatternCapturer::default().with_second_display(),
            matched: None,
        }
    }
}

impl Capturer for Displays {
    fn displays(&self) -> kd_capture::Result<Vec<DisplayInfo>> {
        let mut displays = self.physical.displays()?;
        if let Some(matched) = self.state.lock().unwrap().active.clone() {
            for display in &mut displays {
                display.is_primary = false;
            }
            displays.push(matched);
        }
        Ok(displays)
    }

    fn independent_display_capturer(&self) -> Option<Box<dyn Capturer>> {
        Some(Box::new(Self::new(self.state.clone())))
    }

    fn start(&mut self, id: &str, options: CaptureOptions) -> kd_capture::Result<FrameReceiver> {
        self.stop()?;
        let state = self.state.lock().unwrap();
        if let Some(display) = state.active.as_ref().filter(|display| display.id == id) {
            if state.fail_capture {
                return Err(kd_capture::CaptureError::PermissionDenied);
            }
            let mut capture = PatternCapturer::new(display.width, display.height)?;
            let mut frames = capture.start(&capture.displays()?[0].id, options)?;
            let (output, received) = frame_channel();
            let desktop = self.state.clone();
            let display = display.clone();
            // Model the native stream ending before the session polls the new layout.
            tokio::spawn(async move {
                while let Some(frame) = frames.recv().await {
                    if desktop.lock().unwrap().active.as_ref() != Some(&display)
                        || !output.send(frame)
                    {
                        break;
                    }
                }
            });
            self.matched = Some(capture);
            return Ok(received);
        }
        self.physical.start(id, options)
    }

    fn stop(&mut self) -> kd_capture::Result<()> {
        self.matched.take();
        self.physical.stop()
    }
}

async fn connect(
    state: State,
    id: &'static str,
    match_features: (bool, bool),
    input: bool,
) -> (HostSession, HostHandle, ViewerSession, ViewerHandle) {
    connect_with_platform(
        state,
        id,
        match_features,
        input,
        Platform::Windows,
        Arc::default(),
    )
    .await
}

async fn connect_with_platform(
    state: State,
    id: &'static str,
    match_features: (bool, bool),
    input: bool,
    platform: Platform,
    actions: Arc<Mutex<Vec<Action>>>,
) -> (HostSession, HostHandle, ViewerSession, ViewerHandle) {
    let mut links = pair(MemoryOptions::default()).await;
    let mut resources = resources(actions, 320, 180);
    resources.capturer = Box::new(Displays::new(state.clone()));
    let mut host = host_hello(&*resources.encoders);
    host.platform = Platform::Macos as i32;
    advertise_multi_display(&mut host);
    advertise_virtual_display(&mut host);
    if match_features.0 {
        advertise_match_window(&mut host);
    }
    let host_ui = HostUi::default();
    let viewer_ui = ViewerUi::default();
    let grants = if input {
        vec![Permission::View, Permission::Input]
    } else {
        vec![Permission::View]
    };
    let mut viewer = viewer_hello(&grants);
    viewer.platform = platform as i32;
    let capabilities = viewer.capabilities.as_mut().unwrap();
    capabilities.codecs = vec![Codec::Vp9 as i32, Codec::Vp8 as i32];
    if !match_features.1 {
        capabilities
            .features
            .retain(|&feature| feature != Feature::MatchWindow as i32);
    }
    if platform == Platform::Android {
        capabilities.features.retain(|&feature| {
            feature != Feature::MultiDisplay as i32 && feature != Feature::VirtualDisplay as i32
        });
    }
    let (authenticated_host, authenticated_viewer) = tokio::join!(
        links.host.authenticate_host(host, policy(input), &host_ui),
        links
            .viewer
            .authenticate_viewer(viewer, &viewer_ui, &mut links.viewer_cache)
    );
    authenticated_host.unwrap();
    authenticated_viewer.unwrap();
    let (host, host_handle) = HostSession::new(links.host, resources, Box::new(host_ui)).unwrap();
    let (viewer, viewer_handle, _) = ViewerSession::new(links.viewer).unwrap();
    (
        host.with_match_window(Box::new(Backend(state, id))),
        host_handle,
        viewer,
        viewer_handle,
    )
}

async fn subscribe(viewer: &ViewerHandle) -> Vec<u64> {
    let list = viewer.wait_displays().await.unwrap();
    let ids: Vec<_> = list
        .displays
        .iter()
        .rev()
        .map(|display| display.id)
        .collect();
    viewer.subscribe_displays(ids.clone()).await.unwrap();
    assert!(viewer.frames_for_display(ids[0]).recv().await.is_some());
    ids
}

async fn verify_frame(viewer: &ViewerHandle, matched: MatchedDisplay) {
    assert_eq!(viewer.subscribed_displays(), [matched.id]);
    let list = viewer.wait_displays().await.unwrap();
    let display = list
        .displays
        .iter()
        .find(|display| display.id == matched.id)
        .unwrap();
    assert_eq!(
        (display.width, display.height),
        (matched.width, matched.height)
    );
    assert_eq!(display.scale, if matched.hi_dpi { 2.0 } else { 1.0 });
    wait_for_frame(viewer, matched.id, (matched.width, matched.height)).await;
}

async fn wait_for_frame(viewer: &ViewerHandle, id: u64, dimensions: (u32, u32)) {
    let mut frames = viewer.frames_for_display(id);
    tokio::time::timeout(Duration::from_secs(5), async {
        loop {
            let frame = frames.recv().await.expect("display stream closed");
            if (frame.pixels.width, frame.pixels.height) == dimensions {
                break;
            }
        }
    })
    .await
    .unwrap_or_else(|_| panic!("no frame for display {id} with dimensions {dimensions:?}"));
}

async fn wait_for_inventory(
    viewer: &ViewerHandle,
    expected: impl Fn(&DisplayList) -> bool,
) -> DisplayList {
    let mut events = viewer.subscribe();
    loop {
        let list = viewer.wait_displays().await.unwrap();
        if expected(&list) {
            return list;
        }
        while !matches!(events.recv().await.unwrap(), SessionEvent::Displays(_)) {}
    }
}

async fn check_input(viewer: &ViewerHandle, display_id: u64, actions: &Mutex<Vec<Action>>) {
    viewer
        .send_input(Payload::MouseMove(MouseMove {
            display_id,
            x: 21,
            y: 35,
        }))
        .await
        .unwrap();
    for state in [KeyState::Down, KeyState::Up] {
        viewer
            .send_input(Payload::KeyEvent(KeyEvent {
                usage_code: 4,
                mode: KeyMode::Mapped as i32,
                state: state as i32,
                ..Default::default()
            }))
            .await
            .unwrap();
    }
    wait_for(|| {
        let actions = actions.lock().unwrap();
        actions.contains(&Action::Move(display_id, 21.0, 35.0))
            && actions.contains(&Action::Key(HidUsage::keyboard(4), true))
            && actions.contains(&Action::Key(HidUsage::keyboard(4), false))
    })
    .await;
}

fn failed(result: Result<MatchedDisplay, Error>, expected: Status) {
    assert!(
        matches!(result, Err(Error::VirtualDisplay(status)) if status == expected),
        "{result:?}"
    );
}

#[tokio::test]
async fn the_matched_display_resizes_and_restores_the_previous_subscription() {
    let state = State::default();
    let (host, _, viewer, handle) = connect(state.clone(), "one", (true, true), true).await;
    let exercise = async {
        let previous = subscribe(&handle).await;
        let mut changes = handle.match_window_changes();
        assert_eq!(changes.borrow_and_update().availability, Status::Success);
        let first = handle.start_match_window(SIZE).await.unwrap();
        verify_frame(&handle, first).await;
        assert_eq!(changes.borrow_and_update().display, Some(first));
        failed(handle.start_match_window(SIZE).await, Status::SessionLimit);
        let resized = handle
            .resize_match_window(MatchWindowSize {
                width: 480,
                height: 300,
                ..SIZE
            })
            .await
            .unwrap();
        assert_eq!(first.id, resized.id);
        verify_frame(&handle, resized).await;
        failed(
            handle
                .resize_match_window(MatchWindowSize { width: 481, ..SIZE })
                .await,
            Status::InvalidSize,
        );
        assert_eq!(changes.borrow_and_update().display, Some(resized));
        let larger = MatchWindowSize {
            width: 640,
            height: 360,
            max_width: 720,
            ..SIZE
        };
        let replaced = handle.resize_match_window(larger).await.unwrap();
        assert_ne!(replaced.id, resized.id);
        verify_frame(&handle, replaced).await;
        let scaled = handle
            .resize_match_window(MatchWindowSize {
                hi_dpi: true,
                ..larger
            })
            .await
            .unwrap();
        assert_ne!(scaled.id, replaced.id);
        assert!(scaled.hi_dpi);
        verify_frame(&handle, scaled).await;
        handle.end_match_window().await.unwrap();
        assert!(changes.borrow_and_update().display.is_none());
        assert_eq!(handle.subscribed_displays(), previous);
        assert!(
            handle
                .frames_for_display(previous[0])
                .recv()
                .await
                .is_some()
        );
        handle.close(CloseReason::Normal).await.unwrap();
    };
    let (host, viewer, ()) = tokio::time::timeout(TIMEOUT, async {
        tokio::join!(host.run(), viewer.run(), exercise)
    })
    .await
    .unwrap();
    host.unwrap();
    viewer.unwrap();
    let state = state.lock().unwrap();
    let physical = PatternCapturer::default()
        .with_second_display()
        .displays()
        .unwrap();
    assert_eq!(
        state.steps,
        [
            Step::SaveWindows(physical[1].id.clone()),
            Step::Primary,
            Step::Move,
            Step::Apply,
            Step::Replace,
            Step::Replace,
            Step::RestoreLayout,
            Step::RestoreWindows,
            Step::Destroy,
        ]
    );
    assert_eq!(state.panel.last(), Some(&None));
}

#[tokio::test]
async fn window_matching_reports_and_captures_the_effective_mode() {
    let state = State::default();
    let (host, _, viewer, handle) = connect(state.clone(), "one", (true, true), true).await;
    let exercise = async {
        subscribe(&handle).await;
        let changes = handle.match_window_changes();
        state.lock().unwrap().effective_mode = Some(MatchWindowSize {
            width: 384,
            height: 216,
            ..SIZE
        });
        let started = handle
            .start_match_window(MatchWindowSize {
                hi_dpi: true,
                ..SIZE
            })
            .await
            .unwrap();
        assert_eq!(
            (started.width, started.height, started.hi_dpi),
            (384, 216, false)
        );
        assert_eq!(changes.borrow().display, Some(started));
        assert_eq!(state.lock().unwrap().panel.last(), Some(&Some(started)));
        verify_frame(&handle, started).await;

        state.lock().unwrap().effective_mode = Some(MatchWindowSize {
            width: 416,
            height: 224,
            ..SIZE
        });
        let resized = handle
            .resize_match_window(MatchWindowSize {
                width: 480,
                height: 300,
                ..SIZE
            })
            .await
            .unwrap();
        assert_eq!(resized.id, started.id);
        assert_eq!(
            (resized.width, resized.height, resized.hi_dpi),
            (416, 224, false)
        );
        assert_eq!(changes.borrow().display, Some(resized));
        assert_eq!(state.lock().unwrap().panel.last(), Some(&Some(resized)));
        verify_frame(&handle, resized).await;

        handle.end_match_window().await.unwrap();
        handle.close(CloseReason::Normal).await.unwrap();
    };
    let (host, viewer, ()) = tokio::time::timeout(TIMEOUT, async {
        tokio::join!(host.run(), viewer.run(), exercise)
    })
    .await
    .unwrap();
    host.unwrap();
    viewer.unwrap();
}

#[tokio::test]
async fn panel_settings_and_revoked_permissions_restore_the_match() {
    let state = State::default();
    let (host, panel, viewer, handle) = connect(state.clone(), "one", (true, true), true).await;
    let exercise = async {
        let previous = subscribe(&handle).await;
        let mut changes = handle.match_window_changes();
        for (forced, grants) in [
            (None, None),
            (Some(Status::Disabled), None),
            (Some(Status::AccessibilityDenied), None),
            (Some(Status::PermissionDenied), Some(vec![Permission::View])),
            (
                Some(Status::PermissionDenied),
                Some(vec![Permission::Input]),
            ),
        ] {
            handle.start_match_window(SIZE).await.unwrap();
            let view_revoked = grants
                .as_ref()
                .is_some_and(|grants| !grants.contains(&Permission::View));
            match (forced, grants.as_ref()) {
                (None, _) => panel.end_match_window().await.unwrap(),
                (_, Some(grants)) => panel.set_permissions(grants.clone()).await.unwrap(),
                (Some(reason), _) => state.lock().unwrap().failure = Some(reason),
            }
            let ended = *changes
                .wait_for(|state| state.display.is_none())
                .await
                .unwrap();
            assert_eq!(ended.failure, forced);
            assert_eq!(
                handle.subscribed_displays(),
                if view_revoked { &[][..] } else { &previous[..] }
            );
            state.lock().unwrap().failure = None;
            if grants == Some(vec![Permission::View]) {
                panel
                    .set_permissions(vec![Permission::View, Permission::Input])
                    .await
                    .unwrap();
                while !handle.permissions().contains(&Permission::Input) {
                    tokio::task::yield_now().await;
                }
            }
        }
        handle.close(CloseReason::Normal).await.unwrap();
    };
    let (host, viewer, ()) = tokio::time::timeout(TIMEOUT, async {
        tokio::join!(host.run(), viewer.run(), exercise)
    })
    .await
    .unwrap();
    host.unwrap();
    viewer.unwrap();
    let state = state.lock().unwrap();
    assert!(state.active.is_none());
    assert_eq!(
        state
            .steps
            .iter()
            .filter(|step| **step == Step::Destroy)
            .count(),
        5
    );
    assert!(
        state
            .steps
            .chunks_exact(6)
            .all(|steps| steps[3..] == [Step::RestoreLayout, Step::RestoreWindows, Step::Destroy])
    );
}

#[tokio::test]
async fn a_failed_move_or_initial_capture_rolls_back_and_resumes_the_desktop() {
    for fail_move in [false, true] {
        let state = Arc::new(Mutex::new(Desktop {
            fail_move,
            fail_capture: !fail_move,
            ..Default::default()
        }));
        let (host, _, viewer, handle) = connect(state.clone(), "one", (true, true), true).await;
        let exercise = async {
            let previous = subscribe(&handle).await;
            let status = if fail_move {
                Status::MoveFailed
            } else {
                Status::CreationFailed
            };
            failed(handle.start_match_window(SIZE).await, status);
            assert!(handle.match_window_changes().borrow().display.is_none());
            assert_eq!(handle.subscribed_displays(), previous);
            assert!(
                handle
                    .frames_for_display(previous[0])
                    .recv()
                    .await
                    .is_some()
            );
            handle.close(CloseReason::Normal).await.unwrap();
        };
        let (host, viewer, ()) = tokio::time::timeout(TIMEOUT, async {
            tokio::join!(host.run(), viewer.run(), exercise)
        })
        .await
        .unwrap();
        host.unwrap();
        viewer.unwrap();
        assert_eq!(
            &state.lock().unwrap().steps[3..],
            [Step::RestoreLayout, Step::RestoreWindows, Step::Destroy]
        );
    }
}

#[tokio::test]
async fn pending_window_match_keeps_control_and_video_running_and_orders_requests() {
    let (entered, started) = oneshot::channel();
    let (release, wait) = oneshot::channel();
    let state = Arc::new(Mutex::new(Desktop {
        start_gate: Some((entered, wait)),
        ..Default::default()
    }));
    let (host, panel, viewer, handle) = connect(state.clone(), "one", (true, true), true).await;
    let exercise = async {
        let previous = subscribe(&handle).await;
        let mut frames = handle.frames_for_display(previous[0]);
        let start = handle.start_match_window(SIZE);
        let resize = handle.resize_match_window(MatchWindowSize { width: 400, ..SIZE });
        let end = handle.end_match_window();
        tokio::pin!(start, resize, end);
        tokio::select! {
            result = started => result.unwrap(),
            result = &mut start => panic!("window match completed before release: {result:?}"),
        }

        assert!(futures::poll!(&mut resize).is_pending());
        assert!(futures::poll!(&mut end).is_pending());
        handle
            .request_quality(QualityRequest {
                target_fps: 17,
                ..Default::default()
            })
            .await
            .unwrap();
        wait_for(|| panel.stats().fps == 17).await;
        let first = frames.recv().await.unwrap();
        assert!(frames.recv().await.unwrap().pixels.pts > first.pixels.pts);
        assert_eq!(handle.subscribed_displays(), previous);
        assert_eq!(state.lock().unwrap().steps.len(), 3);

        release.send(()).unwrap();
        let (matched, resized, ended) = tokio::join!(start, resize, end);
        assert_eq!(matched.unwrap().width, SIZE.width);
        assert_eq!(resized.unwrap().width, 400);
        ended.unwrap();
        assert_eq!(handle.subscribed_displays(), previous);
        handle.close(CloseReason::Normal).await.unwrap();
    };
    let (host, viewer, ()) = tokio::time::timeout(TIMEOUT, async {
        tokio::join!(host.run(), viewer.run(), exercise)
    })
    .await
    .unwrap();
    host.unwrap();
    viewer.unwrap();
    assert_eq!(
        &state.lock().unwrap().steps[3..],
        [
            Step::Apply,
            Step::RestoreLayout,
            Step::RestoreWindows,
            Step::Destroy
        ]
    );
}

#[tokio::test]
async fn closing_during_window_match_restores_the_in_flight_lease() {
    let (entered, started) = oneshot::channel();
    let (release, wait) = oneshot::channel();
    let state = Arc::new(Mutex::new(Desktop {
        start_gate: Some((entered, wait)),
        ..Default::default()
    }));
    let (host, panel, viewer, handle) = connect(state.clone(), "one", (true, true), true).await;
    let exercise = async {
        subscribe(&handle).await;
        let mut events = panel.subscribe();
        let start = handle.start_match_window(SIZE);
        tokio::pin!(start);
        tokio::select! {
            result = started => result.unwrap(),
            result = &mut start => panic!("window match completed before release: {result:?}"),
        }
        panel.close(CloseReason::Normal).await.unwrap();
        tokio::time::timeout(Duration::from_secs(3), async {
            while !matches!(
                events.recv().await.unwrap(),
                SessionEvent::Ended(SessionEnd::Closed(CloseReason::Normal))
            ) {}
        })
        .await
        .unwrap();
        assert!(state.lock().unwrap().active.is_some());
        release.send(()).unwrap();
        assert!(start.await.is_err());
    };
    let (host, viewer, ()) = tokio::time::timeout(TIMEOUT, async {
        tokio::join!(host.run(), viewer.run(), exercise)
    })
    .await
    .unwrap();
    assert_eq!(host.unwrap(), SessionEnd::Closed(CloseReason::Normal));
    viewer.unwrap();
    let state = state.lock().unwrap();
    assert!(state.active.is_none());
    assert_eq!(state.panel, [None]);
    assert_eq!(
        &state.steps[3..],
        [Step::RestoreLayout, Step::RestoreWindows, Step::Destroy]
    );
}

#[tokio::test]
async fn a_session_close_or_disconnect_restores_its_match() {
    for abrupt in [false, true] {
        let state = State::default();
        let (host, _, viewer, handle) = connect(state.clone(), "one", (true, true), true).await;
        let exercise = async {
            subscribe(&handle).await;
            let matched = handle.start_match_window(SIZE).await.unwrap();
            verify_frame(&handle, matched).await;
            if !abrupt {
                handle.close(CloseReason::Normal).await.unwrap();
            }
        };
        let (host, ()) = tokio::time::timeout(TIMEOUT, async {
            tokio::join!(host.run(), async {
                if abrupt {
                    tokio::select! {
                        result = viewer.run() => panic!("viewer ended early: {result:?}"),
                        () = exercise => {},
                    }
                } else {
                    let (result, ()) = tokio::join!(viewer.run(), exercise);
                    result.unwrap();
                }
            })
        })
        .await
        .unwrap();
        let end = host.unwrap();
        assert!(if abrupt {
            matches!(end, SessionEnd::Disconnected(_))
        } else {
            end == SessionEnd::Closed(CloseReason::Normal)
        });
        let state = state.lock().unwrap();
        assert_eq!(
            &state.steps[3..],
            [Step::RestoreLayout, Step::RestoreWindows, Step::Destroy]
        );
        assert_eq!(state.panel.last(), Some(&None));
    }
}

#[tokio::test]
async fn incompatible_or_unauthorized_peers_leave_the_desktop_untouched() {
    for (features, input, status) in [
        ((true, false), true, Status::Unsupported),
        ((false, true), true, Status::Unsupported),
        ((true, true), false, Status::PermissionDenied),
        ((true, true), true, Status::AccessibilityDenied),
    ] {
        let state = State::default();
        state.lock().unwrap().failure = Some(Status::AccessibilityDenied);
        let (host, _, viewer, handle) = connect(state.clone(), "one", features, input).await;
        let exercise = async {
            let previous = subscribe(&handle).await;
            failed(handle.start_match_window(SIZE).await, status);
            assert_eq!(handle.subscribed_displays(), previous);
            assert!(
                handle
                    .frames_for_display(previous[0])
                    .recv()
                    .await
                    .is_some()
            );
            handle.close(CloseReason::Normal).await.unwrap();
        };
        let (host, viewer, ()) = tokio::time::timeout(TIMEOUT, async {
            tokio::join!(host.run(), viewer.run(), exercise)
        })
        .await
        .unwrap();
        host.unwrap();
        viewer.unwrap();
        assert!(state.lock().unwrap().steps.is_empty());
    }
}

#[tokio::test]
async fn an_existing_session_can_control_the_match_but_only_the_owner_can_resize_it() {
    let state = State::default();
    let (a, _, va, first) = connect(state.clone(), "one", (true, true), true).await;
    let actions = Arc::default();
    let (b, _, vb, second) = connect_with_platform(
        state.clone(),
        "two",
        (true, true),
        true,
        Platform::Windows,
        Arc::clone(&actions),
    )
    .await;
    let exercise = async {
        subscribe(&first).await;
        subscribe(&second).await;
        let original = second.wait_displays().await.unwrap().displays;
        let primary = original.iter().find(|display| display.primary).unwrap();
        let resized = MatchWindowSize {
            width: 480,
            height: 300,
            ..SIZE
        };
        failed(second.resize_match_window(resized).await, Status::NotFound);

        let matched = first.start_match_window(SIZE).await.unwrap();
        verify_frame(&first, matched).await;
        let list =
            wait_for_inventory(&second, |list| list.displays.iter().any(|d| d.is_virtual)).await;
        assert_eq!(list.displays.len(), original.len() + 1);
        let shared = list
            .displays
            .iter()
            .find(|display| display.is_virtual)
            .unwrap();
        assert!(shared.primary);
        second.select_display(shared.id).await.unwrap();
        wait_for_frame(&second, shared.id, (SIZE.width, SIZE.height)).await;
        check_input(&second, shared.id, &actions).await;

        failed(second.start_match_window(SIZE).await, Status::Occupied);
        failed(second.resize_match_window(resized).await, Status::Occupied);
        assert!(matches!(
            second.end_match_window().await,
            Err(Error::VirtualDisplay(Status::NotFound))
        ));
        assert!(matches!(
            second.remove_virtual_display(shared.id).await,
            Err(Error::VirtualDisplay(Status::NotFound))
        ));
        assert!(second.match_window_changes().borrow().display.is_none());
        assert_eq!(first.match_window_changes().borrow().display, Some(matched));
        assert!(!state.lock().unwrap().steps.contains(&Step::Apply));

        let updated = first.resize_match_window(resized).await.unwrap();
        assert_eq!(updated.id, matched.id);
        assert_eq!(
            (updated.width, updated.height),
            (resized.width, resized.height)
        );
        verify_frame(&first, updated).await;
        wait_for_inventory(&second, |list| {
            list.displays.iter().any(|display| {
                display.id == shared.id
                    && (display.width, display.height) == (updated.width, updated.height)
            })
        })
        .await;
        wait_for_frame(&second, shared.id, (updated.width, updated.height)).await;
        assert_eq!(second.subscribed_displays(), [shared.id]);

        first.end_match_window().await.unwrap();
        wait_for_inventory(&second, |list| list.displays == original).await;
        wait_for_frame(&second, primary.id, (primary.width, primary.height)).await;
        assert_eq!(second.subscribed_displays(), [primary.id]);
        assert_eq!(second.end(), SessionEnd::Open);
        assert!(second.start_match_window(SIZE).await.is_ok());
        for viewer in [first, second] {
            viewer.close(CloseReason::Normal).await.unwrap();
        }
    };
    let (a, b, va, vb, ()) = tokio::time::timeout(TIMEOUT, async {
        tokio::join!(a.run(), b.run(), va.run(), vb.run(), exercise)
    })
    .await
    .unwrap();
    for result in [a, b, va, vb] {
        result.unwrap();
    }
    assert!(state.lock().unwrap().active.is_none());
}

#[tokio::test]
async fn a_mobile_session_connecting_during_a_match_falls_back_after_the_owner_disconnects() {
    let state = State::default();
    let (owner_host, _, owner_viewer, owner) =
        connect(state.clone(), "one", (true, true), true).await;
    let (started, match_ready) = tokio::sync::oneshot::channel();
    let (disconnect, disconnect_requested) = tokio::sync::oneshot::channel();
    let owner_driver = async {
        tokio::select! {
            result = owner_viewer.run() => panic!("owner viewer ended early: {result:?}"),
            () = async {
                subscribe(&owner).await;
                let matched = owner.start_match_window(SIZE).await.unwrap();
                verify_frame(&owner, matched).await;
                started.send(()).unwrap();
                disconnect_requested.await.unwrap();
            } => {},
        }
    };
    let mobile_session = async {
        match_ready.await.unwrap();
        let actions = Arc::default();
        let (host, _, viewer, mobile) = connect_with_platform(
            state.clone(),
            "mobile",
            (true, false),
            true,
            Platform::Android,
            Arc::clone(&actions),
        )
        .await;
        let exercise = async {
            assert!(!mobile.supports_multiple_displays());
            assert!(!mobile.match_window_changes().borrow().supported);
            let list = mobile.wait_displays().await.unwrap();
            let shared = list
                .displays
                .iter()
                .find(|display| display.is_virtual)
                .unwrap();
            assert!(shared.primary);
            mobile.select_display(shared.id).await.unwrap();
            wait_for_frame(&mobile, shared.id, (shared.width, shared.height)).await;
            check_input(&mobile, shared.id, &actions).await;

            disconnect.send(()).unwrap();
            let restored =
                wait_for_inventory(&mobile, |list| list.displays.iter().all(|d| !d.is_virtual))
                    .await;
            assert_eq!(restored.displays.len(), list.displays.len() - 1);
            let primary = restored
                .displays
                .iter()
                .find(|display| display.primary)
                .unwrap();
            assert_eq!(mobile.subscribed_displays(), [primary.id]);
            // A tap submitted from a stale display picker leaves the live fallback selected.
            assert!(matches!(
                mobile.select_display(shared.id).await,
                Err(Error::Capture(kd_capture::CaptureError::DisplayNotFound(_)))
            ));
            wait_for_frame(&mobile, primary.id, (primary.width, primary.height)).await;
            actions.lock().unwrap().clear();
            check_input(&mobile, primary.id, &actions).await;
            assert_eq!(mobile.end(), SessionEnd::Open);
            mobile.close(CloseReason::Normal).await.unwrap();
        };
        let (host, viewer, ()) = tokio::join!(host.run(), viewer.run(), exercise);
        assert_eq!(host.unwrap(), SessionEnd::Closed(CloseReason::Normal));
        assert_eq!(viewer.unwrap(), SessionEnd::Closed(CloseReason::Normal));
    };
    let (owner_end, (), ()) = tokio::time::timeout(TIMEOUT, async {
        tokio::join!(owner_host.run(), owner_driver, mobile_session)
    })
    .await
    .unwrap();
    assert!(matches!(owner_end.unwrap(), SessionEnd::Disconnected(_)));
    assert!(state.lock().unwrap().active.is_none());
}
