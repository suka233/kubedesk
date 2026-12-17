#![cfg(all(feature = "screen", not(any(target_os = "android", target_os = "ios"))))]

mod support;

use std::{
    sync::{Arc, Mutex, mpsc as blocking},
    time::{Duration, Instant},
};

use async_trait::async_trait;
use kd_capture::{
    CaptureError, CaptureOptions, Capturer, DisplayInfo, Frame, FrameReceiver, VirtualDisplayKind,
    frame_channel,
};
use kd_input::HidUsage;
use kd_proto::v1::{
    self as wire, CloseReason, Codec, DisplayKind, DisplayList, Feature, KeyEvent, KeyMode,
    KeyState, MouseMove, Permission, Platform, QualityRequest, VirtualDisplayStatus as Status,
    session_message::Payload,
};
use kd_session::{
    Error, HostSession, ViewerSession,
    runtime::{
        CollaborationHost, FeatureHandle, HostCollaborationHandle, HostControl, HostHandle,
        MatchWindowBackend, MatchWindowLease, MatchWindowReservation, MatchWindowSize,
        MatchWindowState, MatchedDisplay, RemoteVirtualDisplay, SessionEnd, SessionEvent,
        ViewerHandle, VirtualDisplayBackend, VirtualDisplayLease, advertise_match_window,
        advertise_multi_display, advertise_virtual_display, host_hello, viewer_hello,
    },
};
use kd_testkit::{MemoryOptions, pattern::PatternCapturer};
use support::encode_failure::EncodeFailures;
use support::{Action, HostUi, ViewerUi, pair, policy, resources, wait_for};
use tokio::{
    sync::{mpsc, oneshot, watch},
    task::{JoinHandle, LocalSet},
};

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

#[derive(Debug, PartialEq, Eq)]
enum CaptureStep {
    Start(String),
    Resize(String, (u32, u32)),
    Stop(String),
}

type CaptureGate = (oneshot::Sender<()>, blocking::Receiver<()>);
type FirstFrameGate = (oneshot::Sender<()>, oneshot::Receiver<()>);

#[derive(Default)]
struct Desktop {
    active: Option<DisplayInfo>,
    remote: Vec<DisplayInfo>,
    effective_mode: Option<MatchWindowSize>,
    owner: Option<&'static str>,
    failure: Option<Status>,
    fail_move: bool,
    fail_capture: bool,
    encode_failures: Option<EncodeFailures>,
    start_gate: Option<FirstFrameGate>,
    restore_gate: Option<CaptureGate>,
    capture_gate: Option<CaptureGate>,
    first_frame_gate: Option<FirstFrameGate>,
    keep_capture_size: bool,
    applied_at: Option<Instant>,
    rebuilt_at: Option<Instant>,
    platform_restore: Option<watch::Sender<bool>>,
    next_id: u32,
    steps: Vec<Step>,
    capture_steps: Vec<CaptureStep>,
    panel: Vec<Option<MatchedDisplay>>,
}

type State = Arc<Mutex<Desktop>>;

impl Desktop {
    fn restore(&mut self) {
        if self.active.take().is_some() {
            self.steps
                .extend([Step::RestoreLayout, Step::RestoreWindows, Step::Destroy]);
        }
    }
}

struct Lease {
    state: State,
    mode: MatchWindowSize,
    _reservation: MatchWindowReservation,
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
        let rebuild = mode.width > self.mode.max_width
            || mode.height > self.mode.max_height
            || mode.hi_dpi != self.mode.hi_dpi;
        self.change_size(mode, rebuild);
        Ok(())
    }

    fn rebuild(&mut self, mode: MatchWindowSize) -> Result<(), Status> {
        self.change_size(mode, true);
        Ok(())
    }

    fn restore(&mut self) -> Result<(), Status> {
        let gate = self.state.lock().unwrap().restore_gate.take();
        if let Some((entered, wait)) = gate {
            let _ = entered.send(());
            wait.recv_timeout(TIMEOUT).map_err(|_| Status::MoveFailed)?;
        }
        self.state.lock().unwrap().restore();
        Ok(())
    }

    fn restoration(&self) -> Option<watch::Receiver<bool>> {
        self.state
            .lock()
            .unwrap()
            .platform_restore
            .as_ref()
            .map(watch::Sender::subscribe)
    }
}

impl Lease {
    fn change_size(&mut self, mode: MatchWindowSize, rebuild: bool) {
        let mut state = self.state.lock().unwrap();
        let actual = state.effective_mode.take().unwrap_or(mode);
        if rebuild {
            state.steps.push(Step::Replace);
            state.rebuilt_at = Some(Instant::now());
            state.active = Some(new_display(&mut state, actual));
            self.mode = MatchWindowSize {
                hi_dpi: actual.hi_dpi,
                ..mode
            };
        } else {
            state.steps.push(Step::Apply);
            state.applied_at = Some(Instant::now());
            let display = state.active.as_mut().unwrap();
            (display.width, display.height) = (actual.width, actual.height);
        }
    }
}

impl Drop for Lease {
    fn drop(&mut self) {
        let _ = self.restore();
        self.state.lock().unwrap().owner = None;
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
        reservation: MatchWindowReservation,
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
            _reservation: reservation,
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

struct RemoteBackend(State);

struct RemoteLease(State, String);

impl VirtualDisplayLease for RemoteLease {
    fn native_id(&self) -> &str {
        &self.1
    }
}

impl Drop for RemoteLease {
    fn drop(&mut self) {
        self.0
            .lock()
            .unwrap()
            .remote
            .retain(|display| display.id != self.1);
    }
}

#[async_trait(?Send)]
impl VirtualDisplayBackend for RemoteBackend {
    fn availability(&self) -> Status {
        Status::Success
    }

    async fn create(
        &self,
        width: u32,
        height: u32,
    ) -> Result<Box<dyn VirtualDisplayLease>, Status> {
        let mut desktop = self.0.lock().unwrap();
        let mut display = new_display(
            &mut desktop,
            MatchWindowSize {
                width,
                height,
                ..SIZE
            },
        );
        display.id = format!("remote-{}", desktop.next_id);
        display.is_primary = false;
        let lease = RemoteLease(self.0.clone(), display.id.clone());
        desktop.remote.push(display);
        Ok(Box::new(lease))
    }

    fn changed(&self, _: Option<RemoteVirtualDisplay>) {}
}

struct Displays {
    state: State,
    physical: PatternCapturer,
    remote: Option<PatternCapturer>,
    matched: Option<mpsc::UnboundedSender<CaptureResize>>,
    running: Option<String>,
}

struct CaptureResize {
    size: (u32, u32),
    pattern: Option<PatternCapturer>,
    first: oneshot::Sender<Frame>,
}

impl Displays {
    fn new(state: State) -> Self {
        Self {
            state,
            physical: PatternCapturer::default().with_second_display(),
            remote: None,
            matched: None,
            running: None,
        }
    }

    fn start_matched(
        &mut self,
        display: DisplayInfo,
        options: CaptureOptions,
        first_frame: Option<FirstFrameGate>,
    ) -> kd_capture::Result<FrameReceiver> {
        let mut pattern = PatternCapturer::new(display.width, display.height)?;
        let (output, received) = frame_channel();
        let (resize, mut resizes) = mpsc::unbounded_channel::<CaptureResize>();
        self.matched = Some(resize);
        tokio::spawn(async move {
            if let Some((entered, release)) = first_frame {
                let _ = entered.send(());
                tokio::select! {
                    _ = release => {}
                    _ = resizes.recv() => return,
                }
            }
            let mut tick =
                tokio::time::interval(Duration::from_secs_f64(1.0 / f64::from(options.target_fps)));
            let mut index = 0;
            let mut pending = None;
            loop {
                tokio::select! {
                    next = resizes.recv() => {
                        let Some(CaptureResize { size, pattern: next, first }) = next else { return };
                        if let Some(next) = next {
                            pattern = next;
                        }
                        pending = Some((size, first));
                    }
                    _ = tick.tick() => {
                        let frame = pattern.frame_at(index);
                        index += 1;
                        if let Some((_, first)) = pending.take_if(|(size, _)| *size == (frame.width, frame.height)) {
                            let _ = first.send(frame.clone());
                        }
                        if !output.send(frame) {
                            return;
                        }
                    }
                }
            }
        });
        Ok(received)
    }
}

impl Capturer for Displays {
    fn displays(&self) -> kd_capture::Result<Vec<DisplayInfo>> {
        let mut displays = self.physical.displays()?;
        let desktop = self.state.lock().unwrap();
        if let Some(matched) = &desktop.active {
            for display in &mut displays {
                display.is_primary = false;
            }
            displays.push(matched.clone());
        }
        displays.extend(desktop.remote.iter().cloned());
        Ok(displays)
    }

    fn virtual_display_kind(&self, id: &str) -> Option<VirtualDisplayKind> {
        let desktop = self.state.lock().unwrap();
        if desktop
            .active
            .as_ref()
            .is_some_and(|display| display.id == id)
        {
            Some(VirtualDisplayKind::WindowMatch)
        } else if desktop.remote.iter().any(|display| display.id == id) {
            Some(VirtualDisplayKind::Remote)
        } else {
            None
        }
    }

    fn independent_display_capturer(&self) -> Option<Box<dyn Capturer>> {
        Some(Box::new(Self::new(self.state.clone())))
    }

    fn display_capture_factory(&self) -> Option<kd_capture::DisplayCaptureFactory> {
        let state = self.state.clone();
        Some(Box::new(move || Box::new(Self::new(state))))
    }

    fn start(&mut self, id: &str, options: CaptureOptions) -> kd_capture::Result<FrameReceiver> {
        self.stop()?;
        let (matched, remote) = {
            let mut state = self.state.lock().unwrap();
            let matched = state
                .active
                .clone()
                .filter(|display| display.id == id)
                .map(|display| {
                    (
                        display,
                        state.fail_capture,
                        state.capture_gate.take(),
                        state.first_frame_gate.take(),
                    )
                });
            let remote = state
                .remote
                .iter()
                .find(|display| display.id == id)
                .cloned();
            (matched, remote)
        };
        let frames = if let Some((display, fail, gate, first)) = matched {
            if fail {
                return Err(CaptureError::PermissionDenied);
            }
            if let Some((entered, release)) = gate {
                let _ = entered.send(());
                release
                    .recv_timeout(TIMEOUT)
                    .map_err(|_| CaptureError::Timeout("enumerating capture content"))?;
            }
            self.start_matched(display, options, first)?
        } else if let Some(display) = remote {
            let mut capture = PatternCapturer::new(display.width, display.height)?;
            let frames = capture.start(&capture.displays()?[0].id, options)?;
            self.remote = Some(capture);
            frames
        } else {
            self.physical.start(id, options)?
        };
        self.running = Some(id.into());
        self.state
            .lock()
            .unwrap()
            .capture_steps
            .push(CaptureStep::Start(id.into()));
        Ok(frames)
    }

    fn update_display_size(
        &mut self,
        size: (u32, u32),
        _: CaptureOptions,
    ) -> kd_capture::Result<oneshot::Receiver<Frame>> {
        let keep_size = {
            let mut state = self.state.lock().unwrap();
            state
                .capture_steps
                .push(CaptureStep::Resize(self.running.clone().unwrap(), size));
            state.keep_capture_size
        };
        let (first, ready) = oneshot::channel();
        let pattern = if keep_size {
            None
        } else {
            Some(PatternCapturer::new(size.0, size.1)?)
        };
        self.matched
            .as_ref()
            .unwrap()
            .send(CaptureResize {
                size,
                pattern,
                first,
            })
            .map_err(|_| CaptureError::Platform("synthetic capture stopped".into()))?;
        Ok(ready)
    }

    fn stop(&mut self) -> kd_capture::Result<()> {
        self.matched.take();
        self.remote.take();
        if let Some(id) = self.running.take() {
            self.state
                .lock()
                .unwrap()
                .capture_steps
                .push(CaptureStep::Stop(id));
        }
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
    connect_match(
        state,
        id,
        match_features,
        input,
        platform,
        actions,
        |_, _| {},
    )
    .await
}

async fn connect_match(
    state: State,
    id: &'static str,
    match_features: (bool, bool),
    input: bool,
    platform: Platform,
    actions: Arc<Mutex<Vec<Action>>>,
    configure: impl FnOnce(&mut wire::Hello, &mut wire::Hello),
) -> (HostSession, HostHandle, ViewerSession, ViewerHandle) {
    let mut links = pair(MemoryOptions::default()).await;
    let mut resources = resources(actions, 320, 180);
    resources.capturer = Box::new(Displays::new(state.clone()));
    if let Some(faults) = &state.lock().unwrap().encode_failures {
        resources.encoders = faults.wrap(resources.encoders);
    }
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
    configure(&mut host, &mut viewer);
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
        host.with_virtual_displays(Box::new(RemoteBackend(state.clone())))
            .with_match_window(Box::new(Backend(state, id))),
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
    assert!(viewer.subscribed_displays().contains(&matched.id));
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
    assert_eq!(display.kind(), DisplayKind::WindowMatch);
    assert_eq!(display.name, "Window Match");
    assert_eq!(display.virtual_ordinal, None);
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

struct MatchLab {
    desktop: State,
    collaboration: CollaborationHost,
    control: HostCollaborationHandle,
}

struct MatchPeer {
    participant_id: u64,
    panel: HostHandle,
    viewer: ViewerHandle,
    features: FeatureHandle,
    host_task: JoinHandle<kd_session::Result<SessionEnd>>,
    viewer_task: JoinHandle<kd_session::Result<SessionEnd>>,
}

impl MatchLab {
    fn new() -> Self {
        let (collaboration, control) = CollaborationHost::new();
        let runner = collaboration.clone();
        tokio::task::spawn_local(async move { runner.run().await });
        Self {
            desktop: State::default(),
            collaboration,
            control,
        }
    }

    async fn join(&self, name: &'static str) -> MatchPeer {
        self.join_with_protocol(name, true, true).await
    }

    async fn join_with_protocol(
        &self,
        name: &'static str,
        host_takeover: bool,
        viewer_takeover: bool,
    ) -> MatchPeer {
        let (host, panel, viewer, handle) = connect_match(
            self.desktop.clone(),
            name,
            (true, true),
            true,
            Platform::Windows,
            Arc::default(),
            |host, viewer| {
                host.match_window_takeover = host_takeover;
                viewer.match_window_takeover = viewer_takeover;
            },
        )
        .await;
        let (host, _) = host
            .with_collaboration(self.collaboration.clone(), name.into())
            .with_features(Default::default());
        let host_task = tokio::task::spawn_local(host.run());
        let (viewer, features) = viewer.with_features(Default::default());
        let viewer_task = tokio::task::spawn_local(viewer.run());
        let mut presence = handle.collaboration().unwrap().changes();
        let mut state = presence.latest();
        let participant_id = loop {
            if let Some(id) = state.self_id {
                break id;
            }
            state = presence.changed().await.unwrap();
        };
        MatchPeer {
            participant_id,
            panel,
            viewer: handle,
            features,
            host_task,
            viewer_task,
        }
    }

    async fn transfer(&self, peer: &MatchPeer) {
        self.control
            .control(0, HostControl::Transfer(peer.participant_id))
            .await
            .unwrap();
    }

    fn block_restore(&self) -> (oneshot::Receiver<()>, blocking::Sender<()>) {
        let (entered, wait) = oneshot::channel();
        let (release, blocked) = blocking::channel();
        self.desktop.lock().unwrap().restore_gate = Some((entered, blocked));
        (wait, release)
    }

    fn assert_released(&self) {
        let desktop = self.desktop.lock().unwrap();
        assert!(desktop.owner.is_none(), "match reservation was retained");
        assert!(desktop.active.is_none(), "virtual display was retained");
    }
}

impl MatchPeer {
    async fn state(&self, check: impl Fn(&MatchWindowState) -> bool) -> MatchWindowState {
        *self
            .viewer
            .match_window_changes()
            .wait_for(check)
            .await
            .unwrap()
    }

    async fn close(self) {
        if self.viewer.end() == SessionEnd::Open {
            self.viewer.close(CloseReason::Normal).await.unwrap();
        }
        self.host_task.await.unwrap().unwrap();
        self.viewer_task.await.unwrap().unwrap();
    }
}

async fn match_lab(exercise: impl Future<Output = ()>) {
    tokio::time::timeout(TIMEOUT, LocalSet::new().run_until(exercise))
        .await
        .unwrap();
}

#[tokio::test]
async fn takeover_releases_the_old_match_and_announces_the_new_owner() {
    match_lab(async {
        let lab = MatchLab::new();
        let owner = lab.join("owner").await;
        let previous = subscribe(&owner.viewer).await;
        let old = owner.viewer.start_match_window(SIZE).await.unwrap();
        let next = lab.join("next").await;
        let observer = lab.join("observer").await;

        let list = wait_for_inventory(&next.viewer, |list| {
            list.match_window_occupant_participant_id == Some(owner.participant_id)
                && list.displays.iter().any(|display| display.is_virtual)
        })
        .await;
        let shared = list
            .displays
            .iter()
            .find(|display| display.is_virtual)
            .unwrap();
        next.viewer
            .subscribe_displays(vec![shared.id])
            .await
            .unwrap();
        wait_for_frame(&next.viewer, shared.id, (old.width, old.height)).await;
        assert_eq!(list.match_window_status(), Status::Occupied);
        assert!(matches!(
            next.viewer.take_over_match_window(SIZE).await,
            Err(Error::ControlRequired)
        ));
        assert_eq!(lab.desktop.lock().unwrap().owner, Some("owner"));
        assert_eq!(
            owner.viewer.match_window_changes().borrow().display,
            Some(old)
        );

        lab.transfer(&next).await;
        failed(next.viewer.start_match_window(SIZE).await, Status::Occupied);
        let occupied = next
            .state(|state| state.failure == Some(Status::Occupied))
            .await;
        assert_eq!(occupied.occupant_participant_id, Some(owner.participant_id));
        failed(
            next.viewer
                .take_over_match_window(MatchWindowSize { width: 321, ..SIZE })
                .await,
            Status::InvalidSize,
        );
        assert!(matches!(
            lab.desktop.lock().unwrap().steps.as_slice(),
            [Step::SaveWindows(_), Step::Primary, Step::Move]
        ));

        let mut events = observer.viewer.collaboration().unwrap().events();
        let size = MatchWindowSize {
            width: 420,
            height: 300,
            ..SIZE
        };
        let matched = next.features.take_over_match_window(size).await.unwrap();
        assert_eq!((matched.width, matched.height), (420, 300));
        verify_frame(&next.viewer, matched).await;
        let displaced = owner
            .state(|state| state.taken_over_by_participant_id == Some(next.participant_id))
            .await;
        assert_eq!(displaced.display, None);
        assert_eq!(displaced.failure, Some(Status::TakenOver));
        assert_eq!(owner.viewer.subscribed_displays(), previous[1..]);
        let inventory = wait_for_inventory(&owner.viewer, |list| {
            list.displays
                .iter()
                .any(|display| display.is_virtual && display.width == size.width)
        })
        .await;
        let new_display = inventory
            .displays
            .iter()
            .find(|display| display.is_virtual)
            .unwrap();
        assert_ne!(new_display.id, old.id);
        owner
            .viewer
            .subscribe_displays(vec![new_display.id])
            .await
            .unwrap();
        wait_for_frame(&owner.viewer, new_display.id, (size.width, size.height)).await;

        let state = observer
            .state(|state| state.occupant_participant_id == Some(next.participant_id))
            .await;
        assert_eq!(state.availability, Status::Occupied);
        loop {
            let event = events.recv().await.unwrap();
            if event.shared_action() == wire::SharedAction::MatchWindow {
                assert_eq!(event.participant.unwrap().id, next.participant_id);
                break;
            }
        }
        assert!(matches!(
            owner.viewer.resize_match_window(SIZE).await,
            Err(Error::ControlRequired)
        ));
        {
            let desktop = lab.desktop.lock().unwrap();
            assert_eq!(desktop.owner, Some("next"));
            assert_eq!(
                &desktop.steps[3..6],
                [Step::RestoreLayout, Step::RestoreWindows, Step::Destroy]
            );
            assert_eq!(
                desktop.steps[0], desktop.steps[6],
                "a viewer on the matched primary reuses the physical source"
            );
        }

        lab.transfer(&owner).await;
        failed(
            owner.viewer.resize_match_window(SIZE).await,
            Status::Occupied,
        );
        assert_eq!(
            next.viewer.match_window_changes().borrow().display,
            Some(matched)
        );
        lab.transfer(&next).await;
        next.viewer.end_match_window().await.unwrap();
        let available = observer
            .state(|state| state.availability == Status::Success)
            .await;
        assert_eq!(available.occupant_participant_id, None);
        lab.assert_released();
        let still_displaced = owner
            .state(|state| state.availability == Status::Success)
            .await;
        assert_eq!(
            still_displaced.taken_over_by_participant_id,
            Some(next.participant_id)
        );
        lab.transfer(&owner).await;
        let physical = wait_for_inventory(&owner.viewer, |list| {
            !list.displays.iter().any(|d| d.is_virtual)
        })
        .await;
        owner
            .viewer
            .subscribe_displays(vec![physical.displays[0].id])
            .await
            .unwrap();
        verify_frame(
            &owner.viewer,
            owner.viewer.start_match_window(SIZE).await.unwrap(),
        )
        .await;
        assert_eq!(
            owner
                .viewer
                .match_window_changes()
                .borrow()
                .taken_over_by_participant_id,
            None
        );
        owner.close().await;
        observer
            .state(|state| state.occupant_participant_id.is_none())
            .await;
        next.close().await;
        observer.close().await;
        lab.assert_released();
    })
    .await;
}

#[tokio::test]
async fn takeover_without_an_owner_is_a_regular_match() {
    match_lab(async {
        let lab = MatchLab::new();
        let peer = lab.join("solo").await;
        let previous = subscribe(&peer.viewer).await;
        let matched = peer.viewer.take_over_match_window(SIZE).await.unwrap();
        verify_frame(&peer.viewer, matched).await;
        peer.viewer.end_match_window().await.unwrap();
        assert_eq!(peer.viewer.subscribed_displays(), previous[1..]);
        peer.close().await;
        lab.assert_released();
    })
    .await;
}

#[tokio::test]
async fn an_older_peer_can_keep_using_the_original_window_match_protocol() {
    match_lab(async {
        let lab = MatchLab::new();
        let legacy_host = lab.join_with_protocol("legacy-host", false, true).await;
        subscribe(&legacy_host.viewer).await;
        let result = tokio::time::timeout(
            Duration::from_secs(1),
            legacy_host.features.take_over_match_window(SIZE),
        )
        .await
        .unwrap();
        failed(result, Status::Unsupported);
        lab.assert_released();
        legacy_host.viewer.start_match_window(SIZE).await.unwrap();
        legacy_host.viewer.end_match_window().await.unwrap();
        legacy_host.close().await;

        let legacy_viewer = lab.join_with_protocol("legacy-viewer", true, false).await;
        subscribe(&legacy_viewer.viewer).await;
        legacy_viewer.viewer.start_match_window(SIZE).await.unwrap();
        legacy_viewer
            .viewer
            .resize_match_window(MatchWindowSize { width: 400, ..SIZE })
            .await
            .unwrap();
        legacy_viewer.viewer.end_match_window().await.unwrap();
        legacy_viewer.viewer.start_match_window(SIZE).await.unwrap();
        let next = lab.join("next").await;
        subscribe(&next.viewer).await;
        lab.transfer(&next).await;
        let matched = next
            .viewer
            .take_over_match_window(MatchWindowSize {
                height: 300,
                ..SIZE
            })
            .await
            .unwrap();
        let state = legacy_viewer.state(|state| state.display.is_none()).await;
        assert_eq!(state.failure, None);
        assert_eq!(state.taken_over_by_participant_id, None);
        let list = wait_for_inventory(&legacy_viewer.viewer, |list| {
            list.displays
                .iter()
                .any(|d| d.is_virtual && d.height == matched.height)
        })
        .await;
        let shared = list.displays.iter().find(|d| d.is_virtual).unwrap();
        legacy_viewer
            .viewer
            .subscribe_displays(vec![shared.id])
            .await
            .unwrap();
        wait_for_frame(
            &legacy_viewer.viewer,
            shared.id,
            (matched.width, matched.height),
        )
        .await;
        legacy_viewer.close().await;
        next.close().await;
        lab.assert_released();
    })
    .await;
}

#[tokio::test]
async fn disconnects_during_takeover_do_not_leave_a_display_or_reservation_behind() {
    for close_requester in [false, true] {
        match_lab(async {
            let lab = MatchLab::new();
            let owner = lab.join("owner").await;
            subscribe(&owner.viewer).await;
            owner.viewer.start_match_window(SIZE).await.unwrap();
            let next = lab.join("next").await;
            subscribe(&next.viewer).await;
            lab.transfer(&next).await;
            let (restoring, release) = lab.block_restore();
            let requester = next.viewer.clone();
            let pending =
                tokio::task::spawn_local(
                    async move { requester.take_over_match_window(SIZE).await },
                );
            restoring.await.unwrap();
            assert_eq!(lab.desktop.lock().unwrap().owner, Some("owner"));

            if close_requester {
                next.panel.close(CloseReason::Normal).await.unwrap();
                next.viewer.ended().await;
                // The requester exits while the old blocking restore is still running.
                next.close().await;
                assert!(pending.await.unwrap().is_err());
                release.send(()).unwrap();
                let state = owner.state(|state| state.display.is_none()).await;
                assert_eq!(state.taken_over_by_participant_id, None);
                lab.assert_released();
                owner.viewer.start_match_window(SIZE).await.unwrap();
                owner.close().await;
            } else {
                owner.panel.close(CloseReason::Normal).await.unwrap();
                owner.viewer.ended().await;
                release.send(()).unwrap();
                let matched = pending.await.unwrap().unwrap();
                verify_frame(&next.viewer, matched).await;
                assert_eq!(lab.desktop.lock().unwrap().owner, Some("next"));
                owner.close().await;
                next.close().await;
            }
            lab.assert_released();
        })
        .await;
    }
}

#[tokio::test]
async fn a_requester_that_disconnects_during_creation_never_commits_the_takeover() {
    match_lab(async {
        let lab = MatchLab::new();
        let owner = lab.join("owner").await;
        subscribe(&owner.viewer).await;
        owner.viewer.start_match_window(SIZE).await.unwrap();
        let next = lab.join("next").await;
        subscribe(&next.viewer).await;
        lab.transfer(&next).await;

        let (entered, creating) = oneshot::channel();
        let (release, blocked) = oneshot::channel();
        lab.desktop.lock().unwrap().start_gate = Some((entered, blocked));
        let requester = next.viewer.clone();
        let pending =
            tokio::task::spawn_local(async move { requester.take_over_match_window(SIZE).await });
        creating.await.unwrap();
        assert_eq!(lab.desktop.lock().unwrap().owner, Some("next"));
        next.panel.close(CloseReason::Normal).await.unwrap();
        next.viewer.ended().await;
        release.send(()).unwrap();
        next.close().await;
        assert!(pending.await.unwrap().is_err());
        let state = owner
            .state(|state| state.display.is_none() && state.availability == Status::Success)
            .await;
        assert_eq!(state.taken_over_by_participant_id, None);
        owner.close().await;
        lab.assert_released();
    })
    .await;
}

#[tokio::test]
async fn only_one_takeover_can_wait_for_release_and_control_is_rechecked() {
    match_lab(async {
        let lab = MatchLab::new();
        let owner = lab.join("owner").await;
        subscribe(&owner.viewer).await;
        owner.viewer.start_match_window(SIZE).await.unwrap();
        let first = lab.join("first").await;
        let second = lab.join("second").await;
        subscribe(&first.viewer).await;
        subscribe(&second.viewer).await;
        lab.transfer(&first).await;
        let (restoring, release) = lab.block_restore();
        let requester = first.viewer.clone();
        let request = requester.take_over_match_window(SIZE);
        tokio::pin!(request);
        tokio::select! {
            result = &mut request => panic!("takeover finished before release: {result:?}"),
            entered = restoring => entered.unwrap(),
        }
        lab.transfer(&second).await;
        failed(
            second.viewer.take_over_match_window(SIZE).await,
            Status::Occupied,
        );
        assert_eq!(lab.desktop.lock().unwrap().owner, Some("owner"));
        release.send(()).unwrap();
        assert!(matches!(request.await, Err(Error::ControlRequired)));
        let restored = owner.state(|state| state.display.is_none()).await;
        assert_eq!(restored.taken_over_by_participant_id, None);
        lab.assert_released();
        let physical = wait_for_inventory(&second.viewer, |list| {
            !list.displays.iter().any(|d| d.is_virtual)
        })
        .await;
        second
            .viewer
            .subscribe_displays(vec![physical.displays[0].id])
            .await
            .unwrap();
        let matched = second.viewer.take_over_match_window(SIZE).await.unwrap();
        verify_frame(&second.viewer, matched).await;
        owner.close().await;
        first.close().await;
        second.close().await;
        lab.assert_released();
    })
    .await;
}

#[tokio::test]
async fn matched_display_recovers_then_restores_after_persistent_encode_failure() {
    let faults = EncodeFailures::default();
    let state = State::default();
    state.lock().unwrap().encode_failures = Some(faults.clone());
    let (host, _, viewer, handle) = connect(state, "one", (true, true), true).await;
    let mut changes = handle.match_window_changes();
    let exercise = async {
        let previous = subscribe(&handle).await;
        let matched = handle.start_match_window(SIZE).await.unwrap();
        let mut frames = handle.frames_for_display(matched.id);
        let before = frames.recv().await.unwrap().pixels.pts;
        let size = (matched.width, matched.height);
        faults.timeout_next(size);
        assert!(faults.recovered_keyframe(&mut frames).await > before);
        assert_eq!(faults.counts(), (1, 1));
        assert_eq!(changes.borrow().display, Some(matched));

        faults.fail_every_frame(size);
        changes
            .wait_for(|state| {
                state.display.is_none() && state.failure == Some(Status::CreationFailed)
            })
            .await
            .unwrap();
        assert_eq!(faults.counts(), (4, 3));
        assert!(handle.subscribed_displays().contains(&previous[1]));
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
async fn the_matched_display_resizes_and_preserves_other_subscriptions() {
    let state = State::default();
    let (host, _, viewer, handle) = connect(state.clone(), "one", (true, true), true).await;
    let mut changes = handle.match_window_changes();
    assert!(changes.borrow().multi_display);
    let exercise = async {
        let previous = subscribe(&handle).await;
        assert_eq!(changes.borrow_and_update().availability, Status::Success);
        let first = handle.start_match_window(SIZE).await.unwrap();
        verify_frame(&handle, first).await;
        assert_eq!(handle.subscribed_displays(), [first.id, previous[1]]);
        assert_eq!(changes.borrow_and_update().display, Some(first));
        assert!(changes.borrow().multi_display);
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
        {
            let state = state.lock().unwrap();
            let native = &state.active.as_ref().unwrap().id;
            assert_eq!(
                state
                    .capture_steps
                    .iter()
                    .filter(|step| match step {
                        CaptureStep::Start(id)
                        | CaptureStep::Resize(id, _)
                        | CaptureStep::Stop(id) => id == native,
                    })
                    .collect::<Vec<_>>(),
                [
                    &CaptureStep::Start(native.clone()),
                    &CaptureStep::Resize(native.clone(), (480, 300))
                ]
            );
        }
        assert_eq!(handle.subscribed_displays(), [resized.id, previous[1]]);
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
        assert_eq!(handle.subscribed_displays(), [replaced.id, previous[1]]);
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
        assert!(changes.borrow().multi_display);
        assert_eq!(handle.subscribed_displays(), previous[1..]);
        assert!(
            handle
                .frames_for_display(previous[1])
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
async fn a_match_keeps_physical_video_through_slow_enumeration_and_until_the_first_frame() {
    let (enumerating, enumeration_started) = oneshot::channel();
    let (finish_enumerating, wait_for_enumeration) = blocking::channel();
    let (capturing, capture_started) = oneshot::channel();
    let (send_first_frame, wait_for_first_frame) = oneshot::channel();
    let (restoring, restoration_started) = oneshot::channel();
    let (finish_restoring, wait_for_restoration) = blocking::channel();
    let state = Arc::new(Mutex::new(Desktop {
        capture_gate: Some((enumerating, wait_for_enumeration)),
        first_frame_gate: Some((capturing, wait_for_first_frame)),
        restore_gate: Some((restoring, wait_for_restoration)),
        ..Default::default()
    }));
    let (host, panel, viewer, handle) = connect(state.clone(), "one", (true, true), true).await;
    let exercise = async {
        let inventory = handle.wait_displays().await.unwrap();
        let physical = &inventory.displays[0];
        let native = PatternCapturer::default().displays().unwrap().remove(0).id;
        handle.subscribe_displays(vec![physical.id]).await.unwrap();
        let mut old_frames = handle.frames_for_display(physical.id);
        let mut pts = old_frames.recv().await.unwrap().pixels.pts;

        let start = handle.start_match_window(SIZE);
        tokio::pin!(start);
        tokio::select! {
            entered = enumeration_started => entered.unwrap(),
            result = &mut start => panic!("match completed during enumeration: {result:?}"),
        }
        handle
            .request_quality(QualityRequest {
                target_fps: 17,
                ..Default::default()
            })
            .await
            .unwrap();
        wait_for(|| panel.stats().fps == 17).await;
        let during_enumeration = old_frames.recv().await.unwrap().pixels.pts;
        assert!(during_enumeration > pts);
        pts = during_enumeration;
        finish_enumerating.send(()).unwrap();

        tokio::select! {
            entered = capture_started => entered.unwrap(),
            result = &mut start => panic!("match completed without its first frame: {result:?}"),
        }
        assert!(old_frames.recv().await.unwrap().pixels.pts > pts);
        assert!(
            !state
                .lock()
                .unwrap()
                .capture_steps
                .contains(&CaptureStep::Stop(native.clone()))
        );
        assert_eq!(handle.subscribed_displays(), [physical.id]);
        send_first_frame.send(()).unwrap();
        let matched = start.await.unwrap();
        verify_frame(&handle, matched).await;
        wait_for(|| {
            state
                .lock()
                .unwrap()
                .capture_steps
                .contains(&CaptureStep::Stop(native.clone()))
        })
        .await;

        let end = handle.end_match_window();
        tokio::pin!(end);
        tokio::select! {
            entered = restoration_started => entered.unwrap(),
            result = &mut end => panic!("match ended before desktop restoration: {result:?}"),
        }
        wait_for(|| {
            state
                .lock()
                .unwrap()
                .capture_steps
                .iter()
                .filter(|step| **step == CaptureStep::Start(native.clone()))
                .count()
                == 2
        })
        .await;
        finish_restoring.send(()).unwrap();
        end.await.unwrap();
        assert_eq!(handle.subscribed_displays(), [physical.id]);
        wait_for_frame(&handle, physical.id, (physical.width, physical.height)).await;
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
async fn a_replacement_resize_can_complete_after_its_caller_stops_waiting() {
    late_replacement_resize(false).await;
    late_replacement_resize(true).await;
}

async fn late_replacement_resize(retry: bool) {
    let state = State::default();
    let (host, _, viewer, handle) = connect(state.clone(), "one", (true, true), true).await;
    let exercise = async {
        let previous = subscribe(&handle).await;
        let matched = handle.start_match_window(SIZE).await.unwrap();
        let (entered, waiting) = oneshot::channel();
        let (release, allowed) = oneshot::channel();
        state.lock().unwrap().first_frame_gate = Some((entered, allowed));
        let size = MatchWindowSize {
            width: 640,
            height: 360,
            max_width: 720,
            ..SIZE
        };
        let mut resized = Box::pin(handle.resize_match_window(size));
        tokio::select! {
            result = waiting => result.unwrap(),
            result = &mut resized => panic!("resize answered before the first frame: {result:?}"),
        }
        drop(resized);
        if retry {
            let next = handle.resize_match_window(MatchWindowSize { width: 481, ..SIZE });
            tokio::pin!(next);
            assert!(futures::poll!(&mut next).is_pending());
            // Flush the second request through the viewer before the host replies.
            handle
                .request_quality(QualityRequest::default())
                .await
                .unwrap();
            release.send(()).unwrap();
            failed(next.await, Status::InvalidSize);
        } else {
            release.send(()).unwrap();
        }

        let mut changes = handle.match_window_changes();
        let replacement = changes
            .wait_for(|state| {
                state
                    .display
                    .is_some_and(|display| display.id != matched.id)
            })
            .await
            .unwrap()
            .display
            .unwrap();
        assert_eq!(
            (replacement.width, replacement.height),
            (size.width, size.height)
        );
        assert_eq!(handle.subscribed_displays(), [replacement.id, previous[1]]);
        verify_frame(&handle, replacement).await;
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
async fn a_resize_without_new_size_frames_rebuilds_after_three_seconds() {
    let state = Arc::new(Mutex::new(Desktop {
        keep_capture_size: true,
        ..Default::default()
    }));
    let (host, _, viewer, handle) = connect(state.clone(), "one", (true, true), true).await;
    let exercise = async {
        subscribe(&handle).await;
        let matched = handle.start_match_window(SIZE).await.unwrap();
        verify_frame(&handle, matched).await;
        let native = state.lock().unwrap().active.as_ref().unwrap().id.clone();
        let resize = handle.resize_match_window(MatchWindowSize { width: 400, ..SIZE });
        let mut old_frames = handle.frames_for_display(matched.id);
        let pts = old_frames.recv().await.unwrap().pixels.pts;
        tokio::pin!(resize);
        tokio::select! {
            () = wait_for(|| state.lock().unwrap().capture_steps.contains(&CaptureStep::Resize(native.clone(), (400, SIZE.height)))) => {},
            result = &mut resize => panic!("match resized before updating capture: {result:?}"),
        }
        assert!(old_frames.recv().await.unwrap().pixels.pts > pts);
        let rebuilt = resize.await.unwrap();
        assert_ne!(matched.id, rebuilt.id);
        verify_frame(&handle, rebuilt).await;
        {
            let state = state.lock().unwrap();
            assert_eq!(&state.steps[3..], [Step::Apply, Step::Replace]);
            assert!(
                state
                    .rebuilt_at
                    .unwrap()
                    .duration_since(state.applied_at.unwrap())
                    >= Duration::from_secs(3)
            );
            assert_eq!(
                state
                    .capture_steps
                    .iter()
                    .filter(|step| **step == CaptureStep::Start(native.clone()))
                    .count(),
                1
            );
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
}

#[tokio::test]
async fn a_remote_virtual_display_can_be_added_and_subscribed_during_a_match() {
    let (host, _, viewer, handle) = connect(State::default(), "one", (true, true), true).await;
    let exercise = async {
        let physical = subscribe(&handle).await;
        let matched = handle.start_match_window(SIZE).await.unwrap();
        let before_add = handle.subscribed_displays();
        let remote = handle.add_virtual_display(400, 240).await.unwrap();
        assert_eq!(handle.subscribed_displays(), before_add);
        let list = handle.wait_displays().await.unwrap();
        let display = list.displays.iter().find(|d| d.id == remote).unwrap();
        assert_eq!(display.kind(), DisplayKind::RemoteVirtual);
        assert_eq!(display.virtual_ordinal, Some(1));
        assert_eq!(display.name, "Virtual Display");
        assert!(matches!(
            handle.add_virtual_display(400, 240).await,
            Err(Error::VirtualDisplay(Status::SessionLimit))
        ));

        handle
            .subscribe_displays(vec![remote, matched.id, physical[0]])
            .await
            .unwrap();
        wait_for_frame(&handle, remote, (400, 240)).await;
        verify_frame(&handle, matched).await;
        let physical_display = list.displays.iter().find(|d| d.id == physical[0]).unwrap();
        wait_for_frame(
            &handle,
            physical[0],
            (physical_display.width, physical_display.height),
        )
        .await;

        let rebuilt = handle
            .resize_match_window(MatchWindowSize {
                hi_dpi: true,
                ..SIZE
            })
            .await
            .unwrap();
        assert_ne!(rebuilt.id, matched.id);
        assert_eq!(
            handle.subscribed_displays(),
            [remote, rebuilt.id, physical[0]]
        );
        assert_eq!(
            handle
                .wait_displays()
                .await
                .unwrap()
                .displays
                .iter()
                .find(|d| d.id == remote)
                .unwrap()
                .virtual_ordinal,
            Some(1)
        );
        verify_frame(&handle, rebuilt).await;
        handle.end_match_window().await.unwrap();
        assert_eq!(handle.subscribed_displays(), [remote, physical[0]]);
        wait_for_frame(&handle, remote, (400, 240)).await;
        handle.remove_virtual_display(remote).await.unwrap();
        let next = handle.add_virtual_display(400, 240).await.unwrap();
        let list = handle.wait_displays().await.unwrap();
        assert_eq!(
            list.displays
                .iter()
                .find(|d| d.id == next)
                .unwrap()
                .virtual_ordinal,
            Some(2)
        );

        let matched = handle.start_match_window(SIZE).await.unwrap();
        handle.select_display(physical[1]).await.unwrap();
        let resized = handle
            .resize_match_window(MatchWindowSize {
                hi_dpi: true,
                ..SIZE
            })
            .await
            .unwrap();
        assert_ne!(resized.id, matched.id);
        assert_eq!(handle.subscribed_displays(), [physical[1]]);
        handle.subscribe_displays(vec![resized.id]).await.unwrap();
        handle.end_match_window().await.unwrap();
        assert!(handle.subscribed_displays().is_empty());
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
async fn a_legacy_host_or_viewer_keeps_the_single_match_result() {
    for legacy_host in [true, false] {
        let (host, _, viewer, handle) = connect_match(
            State::default(),
            "one",
            (true, true),
            true,
            Platform::Windows,
            Arc::default(),
            |host, viewer| {
                let legacy = if legacy_host { host } else { viewer };
                legacy
                    .capabilities
                    .as_mut()
                    .unwrap()
                    .features
                    .retain(|&feature| feature != Feature::MatchWindowMultiDisplay as i32);
            },
        )
        .await;
        let changes = handle.match_window_changes();
        assert!(handle.supports_multiple_displays());
        assert!(changes.borrow().supported);
        assert!(!changes.borrow().multi_display);
        let exercise = async {
            let before = subscribe(&handle).await;
            let matched = handle.start_match_window(SIZE).await.unwrap();
            assert!(!changes.borrow().multi_display);
            assert_eq!(handle.subscribed_displays(), [matched.id]);
            verify_frame(&handle, matched).await;
            let rebuilt = handle
                .resize_match_window(MatchWindowSize {
                    hi_dpi: true,
                    ..SIZE
                })
                .await
                .unwrap();
            assert_eq!(handle.subscribed_displays(), [rebuilt.id]);
            verify_frame(&handle, rebuilt).await;
            handle.end_match_window().await.unwrap();
            assert_eq!(handle.subscribed_displays(), before);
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
}

#[tokio::test]
async fn a_selection_crossing_a_host_initiated_end_stays_active() {
    match_lab(async {
        let lab = MatchLab::new();
        let peer = lab.join("owner").await;
        let original = subscribe(&peer.viewer).await;
        let physical = peer.viewer.wait_displays().await.unwrap().displays;
        let selected = physical.iter().find(|d| d.id == original[0]).unwrap();
        let matched = peer.viewer.start_match_window(SIZE).await.unwrap();
        assert_eq!(peer.viewer.subscribed_displays(), [matched.id, original[1]]);
        let (restoring, release) = lab.block_restore();
        peer.panel.end_match_window().await.unwrap();
        restoring.await.unwrap();
        peer.viewer
            .subscribe_displays(vec![selected.id])
            .await
            .unwrap();
        release.send(()).unwrap();
        peer.state(|state| state.display.is_none()).await;
        assert_eq!(peer.viewer.subscribed_displays(), [selected.id]);
        wait_for_frame(&peer.viewer, selected.id, (selected.width, selected.height)).await;
        peer.close().await;
        lab.assert_released();
    })
    .await;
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
            let previous = subscribe(&handle).await;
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
            assert_eq!(ended.restored_locally, forced.is_none());
            assert_eq!(
                handle.subscribed_displays(),
                if view_revoked {
                    &[][..]
                } else {
                    &previous[1..]
                }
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
async fn ending_an_opening_match_restores_without_waiting_for_the_capture_frame() {
    let (capturing, capture_started) = oneshot::channel();
    let (_send_first_frame, wait_for_first_frame) = oneshot::channel();
    let state = Arc::new(Mutex::new(Desktop {
        first_frame_gate: Some((capturing, wait_for_first_frame)),
        ..Default::default()
    }));
    let (host, _, viewer, handle) = connect(state.clone(), "one", (true, true), true).await;
    let exercise = async {
        let previous = subscribe(&handle).await;
        let start = handle.start_match_window(SIZE);
        tokio::pin!(start);
        tokio::select! {
            entered = capture_started => entered.unwrap(),
            result = &mut start => panic!("start completed before its first frame: {result:?}"),
        }
        assert!(state.lock().unwrap().active.is_some());
        handle.select_display(previous[0]).await.unwrap();
        assert_eq!(handle.subscribed_displays(), previous);
        tokio::time::timeout(Duration::from_secs(2), handle.end_match_window())
            .await
            .unwrap()
            .unwrap();
        assert!(start.await.is_err());
        assert!(handle.match_window_changes().borrow().display.is_none());
        assert_eq!(
            &state.lock().unwrap().steps[1..],
            [
                Step::Primary,
                Step::Move,
                Step::RestoreLayout,
                Step::RestoreWindows,
                Step::Destroy,
            ]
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
}

#[tokio::test]
async fn a_success_after_the_start_caller_leaves_is_restored() {
    let (creating, creation_started) = oneshot::channel();
    let (finish, ready) = oneshot::channel();
    let state = Arc::new(Mutex::new(Desktop {
        start_gate: Some((creating, ready)),
        ..Default::default()
    }));
    let (host, _, viewer, handle) = connect(state.clone(), "one", (true, true), true).await;
    let exercise = async {
        subscribe(&handle).await;
        // Dropping this future closes the same reply receiver as a timed-out SDK call.
        {
            let start = handle.start_match_window(SIZE);
            tokio::pin!(start);
            tokio::select! {
                entered = creation_started => entered.unwrap(),
                result = &mut start => panic!("start completed during creation: {result:?}"),
            }
        }
        finish.send(()).unwrap();
        wait_for(|| state.lock().unwrap().steps.contains(&Step::Destroy)).await;
        assert!(state.lock().unwrap().active.is_none());
        assert!(handle.match_window_changes().borrow().display.is_none());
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
async fn native_restoration_notifies_the_viewer_and_refreshes_capture() {
    let state = Arc::new(Mutex::new(Desktop {
        platform_restore: Some(watch::channel(false).0),
        ..Default::default()
    }));
    let (host, _, viewer, handle) = connect(state.clone(), "one", (true, true), true).await;
    let exercise = async {
        let previous = subscribe(&handle).await;
        let matched = handle.start_match_window(SIZE).await.unwrap();
        let mut changes = handle.match_window_changes();
        assert!(changes.borrow().display.is_some());
        {
            let mut desktop = state.lock().unwrap();
            desktop.restore();
            desktop
                .platform_restore
                .as_ref()
                .unwrap()
                .send_replace(true);
        }
        let ended = *changes
            .wait_for(|change| change.display.is_none())
            .await
            .unwrap();
        assert_eq!(ended.failure, None);
        assert!(!handle.subscribed_displays().contains(&matched.id));
        assert!(handle.subscribed_displays().contains(&previous[1]));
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
    assert_eq!(
        &state.steps[3..],
        [Step::RestoreLayout, Step::RestoreWindows, Step::Destroy]
    );
    assert_eq!(state.panel.len(), 2);
    assert_eq!(state.panel[1], None);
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
async fn pending_window_match_keeps_control_and_video_running_until_canceled() {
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
        let select = handle.subscribe_displays(vec![previous[0]]);
        tokio::pin!(start, resize, end, select);
        tokio::select! {
            result = started => result.unwrap(),
            result = &mut start => panic!("window match completed before release: {result:?}"),
        }

        assert!(futures::poll!(&mut resize).is_pending());
        assert!(futures::poll!(&mut end).is_pending());
        assert!(futures::poll!(&mut select).is_pending());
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
        let (matched, resized, ended, selected) = tokio::join!(start, resize, end, select);
        assert!(matched.is_err());
        assert!(resized.is_err());
        ended.unwrap();
        selected.unwrap();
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
        [Step::RestoreLayout, Step::RestoreWindows, Step::Destroy]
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
        assert_eq!(
            handle.match_window_changes().borrow().multi_display,
            features.0 && features.1
        );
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
        assert_eq!(shared.kind(), DisplayKind::WindowMatch);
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

#[tokio::test]
async fn windows_window_match_is_negotiated_and_reports_driver_and_setting_availability() {
    tokio::time::timeout(
        TIMEOUT,
        LocalSet::new().run_until(async {
            for (driver, failure, expected) in [
                (true, None, Status::Success),
                (false, Some(Status::Unsupported), Status::Unsupported),
                (true, Some(Status::Disabled), Status::Disabled),
            ] {
                let desktop = Arc::new(Mutex::new(Desktop {
                    failure,
                    ..Default::default()
                }));
                let (host, _, viewer, handle) = connect_match(
                    desktop.clone(),
                    "windows-host",
                    (driver, true),
                    true,
                    Platform::Macos,
                    Arc::default(),
                    |hello, _| hello.platform = Platform::Windows as i32,
                )
                .await;
                let host = tokio::task::spawn_local(host.run());
                let viewer = tokio::task::spawn_local(viewer.run());
                let mut changes = handle.match_window_changes();
                if driver {
                    changes
                        .wait_for(|state| state.availability != Status::Unspecified)
                        .await
                        .unwrap();
                }
                let state = *changes.borrow();
                assert_eq!(state.supported, driver);
                assert_eq!(state.availability, expected);
                if expected == Status::Success {
                    subscribe(&handle).await;
                    let matched = handle.start_match_window(SIZE).await.unwrap();
                    assert_eq!((matched.width, matched.height), (SIZE.width, SIZE.height));
                    handle.end_match_window().await.unwrap();
                } else {
                    assert!(handle.start_match_window(SIZE).await.is_err());
                    assert!(desktop.lock().unwrap().active.is_none());
                }
                handle.close(CloseReason::Normal).await.unwrap();
                let _ = tokio::join!(host, viewer);
            }
        }),
    )
    .await
    .unwrap();
}
