#![cfg(all(feature = "screen", feature = "input", feature = "files"))]

use std::{
    cell::{Cell, RefCell},
    collections::HashMap,
    rc::Rc,
    sync::{
        Arc, Mutex,
        atomic::{AtomicBool, Ordering},
    },
    time::Duration,
};

use kd_assist::annotation::{Overlay, Update};
use kd_codec::{CodecKind, EncodedPacket, EncoderConfig, RawFrame, VideoEncoder};
use kd_core::{
    AnnotationHost, AnnotationPoint, AnnotationStyle, AnnotationTool, Approval, ApprovalMode,
    ApprovalRequest, ConnectConfig, HostConfig, HostEvent, InputEvent, Node, NodeConfig,
    Permission, RemoteSession, WindowsSessionCandidate, WindowsSessionConnection,
    WindowsSessionKind, WindowsSessionPhase, WindowsSessionProvider, WindowsSessionSelection,
    WindowsSessionSelector, WindowsSessions, pattern_resources,
};
use kd_proto::v1::{QualityPreset, QualityRequest};
use kd_session::runtime::{EncoderFactory, FeatureAvailability, FeatureLease, WindowsDesktop};
use kd_testkit::pattern::PatternCapturer;
use tokio::{
    sync::{broadcast, watch},
    task::LocalSet,
};

const WAIT: Duration = Duration::from_secs(15);

struct TestWindows {
    candidates: RefCell<Vec<WindowsSessionCandidate>>,
    confirmations: RefCell<Vec<u32>>,
    reads: Cell<usize>,
    accessed: Arc<Mutex<Vec<u32>>>,
    annotation: HashMap<u64, Arc<InkLog>>,
    rdp_encoder_failed: RefCell<Option<Arc<AtomicBool>>>,
}

struct InkLog {
    updates: watch::Sender<Vec<Update>>,
    disconnect_on_points: bool,
}

impl Overlay for InkLog {
    fn apply(&self, update: Update) -> kd_assist::Result<()> {
        let disconnected = self.disconnect_on_points && matches!(&update, Update::Points { .. });
        self.updates.send_modify(|updates| updates.push(update));
        if disconnected {
            return Err(std::io::Error::from(std::io::ErrorKind::NotConnected).into());
        }
        Ok(())
    }
}

#[async_trait::async_trait(?Send)]
impl WindowsSessionProvider for TestWindows {
    fn candidates(&self) -> kd_session::Result<Vec<WindowsSessionCandidate>> {
        self.reads.set(self.reads.get() + 1);
        Ok(self.candidates.borrow().clone())
    }

    async fn confirm(&self, candidate: &WindowsSessionCandidate, _: ApprovalRequest) -> bool {
        self.confirmations.borrow_mut().push(candidate.id);
        true
    }

    async fn resources(
        &self,
        candidate: &WindowsSessionCandidate,
        _: &str,
        _: broadcast::Sender<HostEvent>,
    ) -> kd_session::Result<WindowsDesktop> {
        let mut resources = pattern_resources().unwrap();
        let width = if candidate.id == 2 { 320 } else { 384 };
        resources.capturer = Box::new(PatternCapturer::new(width, 180).unwrap());
        if candidate.kind() == WindowsSessionKind::Rdp
            && let Some(failed) = self.rdp_encoder_failed.borrow().as_ref()
        {
            if failed.load(Ordering::Relaxed) {
                return Err(kd_session::Error::Unavailable);
            }
            resources.encoders =
                Box::new(FailingEncoderFactory(resources.encoders, failed.clone()));
        }
        Ok(WindowsDesktop {
            local_input: None,
            resources,
            user: Arc::new(FakeUser(candidate.id, self.accessed.clone())),
            annotation: self
                .annotation
                .get(&candidate.key)
                .cloned()
                .map(|ink| ink as Arc<dyn Overlay>),
            #[cfg(feature = "audio")]
            audio: Arc::new(kd_core::NativeAudio),
            #[cfg(feature = "assist")]
            system: Arc::new(kd_core::NativeSystem),
            #[cfg(feature = "workspace")]
            workspace: None,
        })
    }
}

struct FailingEncoderFactory(Box<dyn EncoderFactory>, Arc<AtomicBool>);

impl EncoderFactory for FailingEncoderFactory {
    fn available(&self) -> &[CodecKind] {
        self.0.available()
    }

    fn create(
        &self,
        kind: CodecKind,
        config: EncoderConfig,
    ) -> kd_codec::Result<Box<dyn VideoEncoder>> {
        if self.1.load(Ordering::Relaxed) {
            return Err(kd_codec::Error::Codec {
                operation: "create encoder",
                message: "desktop temporarily unavailable".into(),
            });
        }
        Ok(Box::new(FailingRate(
            self.0.create(kind, config)?,
            self.1.clone(),
        )))
    }
}

struct FailingRate(Box<dyn VideoEncoder>, Arc<AtomicBool>);

impl VideoEncoder for FailingRate {
    fn encode(
        &mut self,
        frame: &RawFrame<'_>,
        force: bool,
    ) -> kd_codec::Result<Vec<EncodedPacket>> {
        self.0.encode(frame, force)
    }

    fn set_bitrate(&mut self, bitrate: u32) -> kd_codec::Result<()> {
        if self.1.load(Ordering::Relaxed) {
            return Err(kd_codec::Error::Codec {
                operation: "set bitrate",
                message: "desktop temporarily unavailable".into(),
            });
        }
        self.0.set_bitrate(bitrate)
    }

    fn set_framerate(&mut self, framerate: u32) -> kd_codec::Result<()> {
        self.0.set_framerate(framerate)
    }

    fn request_keyframe(&mut self) {
        self.0.request_keyframe();
    }
}

struct FakeUser(u32, Arc<Mutex<Vec<u32>>>);

#[async_trait::async_trait]
impl FeatureAvailability for FakeUser {
    async fn acquire(&self) -> kd_session::Result<FeatureLease> {
        self.1.lock().unwrap().push(self.0);
        Err(kd_session::Error::Unavailable)
    }
}

fn node(directory: &tempfile::TempDir, name: &str) -> Arc<Node> {
    Node::new(NodeConfig {
        data_dir: Some(directory.path().join(name)),
        listen: "127.0.0.1:0".parse().unwrap(),
        server: Some(String::new()),
        ..Default::default()
    })
    .unwrap()
}

fn candidate(id: u32, kind: WindowsSessionKind, username: &str) -> WindowsSessionCandidate {
    WindowsSessionCandidate {
        id,
        key: u64::from(id),
        kind: kind as i32,
        connection: WindowsSessionConnection::Active as i32,
        username: username.into(),
        logon_time_ms: (!username.is_empty()).then_some(1_730_000_000_000),
    }
}

fn windows(candidates: Vec<WindowsSessionCandidate>) -> Rc<TestWindows> {
    let annotation = candidates
        .iter()
        .filter(|candidate| !candidate.username.is_empty())
        .map(|candidate| {
            let ink = InkLog {
                updates: watch::channel(Vec::new()).0,
                disconnect_on_points: candidate.kind() == WindowsSessionKind::Rdp,
            };
            (candidate.key, Arc::new(ink))
        })
        .collect();
    Rc::new(TestWindows {
        candidates: RefCell::new(candidates),
        confirmations: RefCell::default(),
        reads: Cell::default(),
        accessed: Arc::default(),
        annotation,
        rdp_encoder_failed: RefCell::default(),
    })
}

#[tokio::test]
async fn invalid_password_does_not_open_a_windows_session_inventory() {
    LocalSet::new()
        .run_until(async {
            let directory = tempfile::tempdir().unwrap();
            let device = node(&directory, "device");
            let viewer = node(&directory, "viewer");
            let windows = windows(vec![candidate(
                6,
                WindowsSessionKind::Rdp,
                "EXAMPLE\\remote",
            )]);
            let mut host = device
                .host(HostConfig {
                    password: Some("example password".into()),
                    approval: Approval::Mode(ApprovalMode::FixedPasswordDirect),
                    windows_sessions: Some(windows.clone()),
                    ..Default::default()
                })
                .await
                .unwrap();
            let mut options = options(Some(WindowsSessionSelector::Id(6)));
            options.password = Some("different password".into());
            assert!(
                viewer
                    .connect_direct(device.local_addr().unwrap(), None, options)
                    .await
                    .is_err()
            );
            assert_eq!(windows.reads.get(), 0);
            assert!(windows.confirmations.borrow().is_empty());
            host.stop().await.unwrap();
        })
        .await;
}

fn options(windows_session: Option<WindowsSessionSelector>) -> ConnectConfig {
    ConnectConfig {
        windows_session,
        permissions: vec![Permission::View, Permission::Input, Permission::FileRead],
        ..Default::default()
    }
}

async fn phase(
    changes: &mut watch::Receiver<WindowsSessions>,
    expected: WindowsSessionPhase,
) -> WindowsSessions {
    tokio::time::timeout(
        WAIT,
        changes.wait_for(|state| state.status.phase() == expected),
    )
    .await
    .unwrap_or_else(|_| panic!("timed out waiting for Windows session phase {expected:?}"))
    .unwrap()
    .clone()
}

async fn frame(session: &mut RemoteSession, width: u32) -> u64 {
    tokio::time::timeout(WAIT, async {
        loop {
            let frame = session
                .next_frame()
                .await
                .expect("session still delivers frames");
            if frame.pixels.width == width {
                return frame.display_id;
            }
        }
    })
    .await
    .unwrap()
}

async fn check_user(
    session: &RemoteSession,
    directory: &tempfile::TempDir,
    windows: &TestWindows,
    acquired: &[u32],
) {
    let files = session
        .features()
        .files(directory.path().to_owned())
        .await
        .unwrap_or_else(|error| {
            panic!(
                "opening files failed in {:?} ({:?}): {error}",
                session.windows_sessions().unwrap().borrow().status.phase(),
                session.close_reason()
            )
        });
    let error = files.list_remote(".").await.unwrap_err();
    assert_eq!(error.to_string(), "unavailable");
    assert_eq!(windows.accessed.lock().unwrap().as_slice(), acquired);
}

#[tokio::test]
async fn single_console_enters_without_an_inventory_message() {
    LocalSet::new()
        .run_until(async {
            let directory = tempfile::tempdir().unwrap();
            let device = node(&directory, "device");
            let viewer = node(&directory, "viewer");
            let console = candidate(2, WindowsSessionKind::Console, "");
            let windows = windows(vec![console.clone()]);
            let mut host = device
                .host(HostConfig {
                    approval: Approval::Auto,
                    windows_sessions: Some(windows),
                    ..Default::default()
                })
                .await
                .unwrap();
            let mut remote = viewer
                .connect_direct(device.local_addr().unwrap(), None, options(None))
                .await
                .unwrap();
            let state = phase(
                &mut remote.windows_sessions().unwrap(),
                WindowsSessionPhase::Active,
            )
            .await;
            assert!(state.candidates.is_empty());
            assert_eq!(state.current(), Some(&console));
            assert_eq!(state.candidates(), &[console]);
            frame(&mut remote, 320).await;
            remote.close().await.unwrap();
            host.stop().await.unwrap();
        })
        .await;
}

#[tokio::test]
async fn connections_choose_independently_switch_and_follow_their_selected_login() {
    LocalSet::new()
        .run_until(async {
            let directory = tempfile::tempdir().unwrap();
            let device = node(&directory, "device");
            let viewer = node(&directory, "viewer");
            let second = node(&directory, "second");
            let console = candidate(2, WindowsSessionKind::Console, "EXAMPLE\\console");
            let rdp = candidate(7, WindowsSessionKind::Rdp, "EXAMPLE\\remote");
            let windows = windows(vec![console.clone(), rdp.clone()]);
            let encoder_failed = Arc::new(AtomicBool::new(false));
            *windows.rdp_encoder_failed.borrow_mut() = Some(encoder_failed.clone());
            let mut host = device
                .host(HostConfig {
                    approval: Approval::Mode(ApprovalMode::AlwaysConfirm),
                    windows_sessions: Some(windows.clone()),
                    ..Default::default()
                })
                .await
                .unwrap();
            let address = device.local_addr().unwrap();
            let mut first = viewer
                .connect_direct(address, None, options(None))
                .await
                .unwrap();
            let mut first_state = first.windows_sessions().unwrap();
            assert_eq!(
                phase(&mut first_state, WindowsSessionPhase::Choosing)
                    .await
                    .candidates(),
                &[console.clone(), rdp.clone()]
            );
            check_user(&first, &directory, &windows, &[]).await;

            let mut second = second
                .connect_direct(address, None, options(Some(WindowsSessionSelector::Id(7))))
                .await
                .unwrap();
            let mut second_state = second.windows_sessions().unwrap();
            assert_eq!(
                phase(&mut second_state, WindowsSessionPhase::Active)
                    .await
                    .current(),
                Some(&rdp)
            );
            assert_eq!(
                first.select_windows_session(&console).await.unwrap(),
                WindowsSessionSelection::Selected
            );
            let first_display = frame(&mut first, 320).await;
            let second_display = frame(&mut second, 384).await;
            assert_eq!(*windows.confirmations.borrow(), [2, 7]);
            check_user(&first, &directory, &windows, &[2]).await;
            check_user(&second, &directory, &windows, &[2, 7]).await;

            // Keep encoder rebuilds and desktop reattachment failing until the login disconnects.
            encoder_failed.store(true, Ordering::Relaxed);
            second
                .request_quality(QualityRequest {
                    preset: QualityPreset::Low.into(),
                    max_bitrate_bps: 600_000,
                    ..Default::default()
                })
                .await
                .unwrap();
            let interrupted = phase(&mut second_state, WindowsSessionPhase::Unavailable).await;
            assert_eq!(interrupted.current(), Some(&rdp));

            let mut disconnected = rdp.clone();
            disconnected.connection = WindowsSessionConnection::Disconnected as i32;
            windows.candidates.borrow_mut()[1] = disconnected.clone();
            let paused = phase(&mut second_state, WindowsSessionPhase::Disconnected).await;
            assert_eq!(paused.current().unwrap().key, rdp.key);
            assert_eq!(paused.current().unwrap().kind(), WindowsSessionKind::Rdp);
            tokio::time::timeout(
                WAIT,
                first_state.wait_for(|state| state.candidates().contains(&disconnected)),
            )
            .await
            .expect("console connection receives the disconnected RDP login")
            .unwrap();
            assert_eq!(
                first.select_windows_session(&rdp).await.unwrap(),
                WindowsSessionSelection::Disconnected
            );
            assert_eq!(*windows.confirmations.borrow(), [2, 7]);
            assert!(
                second
                    .send_input(InputEvent::Text("paused".into()))
                    .await
                    .is_err()
            );
            check_user(&second, &directory, &windows, &[2, 7]).await;
            let _ = tokio::time::timeout(Duration::from_millis(100), second.next_frame()).await;
            assert!(
                tokio::time::timeout(Duration::from_millis(300), second.next_frame())
                    .await
                    .is_err()
            );
            windows.rdp_encoder_failed.borrow_mut().take();
            assert_eq!(Arc::strong_count(&encoder_failed), 1);
            assert_eq!(frame(&mut first, 320).await, first_display);

            windows.candidates.borrow_mut()[1] = rdp.clone();
            phase(&mut second_state, WindowsSessionPhase::Active).await;
            assert_ne!(frame(&mut second, 384).await, second_display);
            assert_eq!(
                second.select_windows_session(&console).await.unwrap(),
                WindowsSessionSelection::Selected
            );
            frame(&mut second, 320).await;
            let session_id = first.session_id().to_owned();
            assert_eq!(
                first.select_windows_session(&rdp).await.unwrap(),
                WindowsSessionSelection::Selected
            );
            assert_ne!(frame(&mut first, 384).await, first_display);
            assert_eq!(first.session_id(), session_id);
            check_user(&first, &directory, &windows, &[2, 7, 7]).await;
            assert_eq!(*windows.confirmations.borrow(), [2, 7, 2, 7]);

            let mut reused = rdp.clone();
            reused.key += 100;
            windows.candidates.borrow_mut()[1] = reused.clone();
            tokio::time::timeout(WAIT, async { while first.next_frame().await.is_some() {} })
                .await
                .unwrap();
            assert_eq!(first.close_reason(), Some("windows_session_ended"));
            tokio::time::timeout(
                WAIT,
                second_state.wait_for(|state| state.candidates().contains(&reused)),
            )
            .await
            .expect("console connection receives the replacement RDP login")
            .unwrap();
            assert_eq!(
                second.select_windows_session(&rdp).await.unwrap(),
                WindowsSessionSelection::Stale
            );
            frame(&mut second, 320).await;
            second.close().await.unwrap();
            host.stop().await.unwrap();
        })
        .await;
}

#[cfg(feature = "clipboard")]
#[tokio::test]
async fn control_switch_uses_only_the_console_app_and_its_login() {
    use kd_core::{SwitchError, SwitchEvent, SwitchState};

    async fn switch_event(events: &mut broadcast::Receiver<HostEvent>) -> SwitchEvent {
        loop {
            if let HostEvent::ControlSwitch(event) = events.recv().await.unwrap() {
                return event;
            }
        }
    }

    LocalSet::new()
        .run_until(async {
            tokio::time::timeout(WAIT, async {
                let directory = tempfile::tempdir().unwrap();
                let device = node(&directory, "device");
                let viewer = node(&directory, "viewer");
                let console = candidate(2, WindowsSessionKind::Console, "EXAMPLE\\console");
                let rdp = candidate(7, WindowsSessionKind::Rdp, "EXAMPLE\\remote");
                let device_windows = windows(vec![console.clone(), rdp.clone()]);
                let viewer_windows = windows(vec![console.clone(), rdp.clone()]);
                let mut host = device
                    .host(HostConfig {
                        approval: Approval::Auto,
                        windows_sessions: Some(device_windows),
                        ..Default::default()
                    })
                    .await
                    .unwrap();
                let mut reverse_host = viewer
                    .host(HostConfig {
                        approval: Approval::Mode(ApprovalMode::AlwaysConfirm),
                        windows_sessions: Some(viewer_windows.clone()),
                        ..Default::default()
                    })
                    .await
                    .unwrap();
                let responder = host.switch_responder();
                responder.set_console_available(console.key);
                reverse_host
                    .switch_responder()
                    .set_console_available(console.key);
                let issuer = reverse_host.switch_issuer();
                let mut config = options(Some(WindowsSessionSelector::Id(rdp.id)));
                config.switch_control = true;
                let mut events = host.subscribe();
                let old = viewer
                    .connect_direct(device.local_addr().unwrap(), None, config)
                    .await
                    .unwrap();
                let switch = old.switch_initiator().unwrap();
                assert!(!switch.peer_desktop_available());
                assert_eq!(
                    switch.request(&issuer, |_| {}).await,
                    Err(SwitchError::Unavailable)
                );
                assert!(matches!(
                    switch_event(&mut events).await.state,
                    SwitchState::Failed {
                        reason: SwitchError::Unavailable
                    }
                ));

                assert_eq!(
                    old.select_windows_session(&console).await.unwrap(),
                    WindowsSessionSelection::Selected
                );
                assert!(switch.peer_desktop_available());
                let (result, mut reverse) = tokio::join!(switch.request(&issuer, |_| {}), async {
                    let request = switch_event(&mut events).await;
                    assert!(matches!(request.state, SwitchState::Incoming { .. }));
                    responder
                        .answer(&request.session_id, request.request_id, true)
                        .unwrap();
                    assert!(matches!(
                        switch_event(&mut events).await.state,
                        SwitchState::Connecting
                    ));
                    let target = responder
                        .take_target(&request.session_id, request.request_id)
                        .unwrap();
                    let reverse = device.connect_switch(target).await.unwrap();
                    let state = reverse.windows_sessions().unwrap().borrow().clone();
                    assert_eq!(state.candidates(), std::slice::from_ref(&console));
                    assert_eq!(state.current(), Some(&console));
                    assert_eq!(
                        reverse.select_windows_session(&rdp).await.unwrap(),
                        WindowsSessionSelection::Stale
                    );
                    assert!(viewer_windows.confirmations.borrow().is_empty());
                    responder
                        .connected(
                            &request.session_id,
                            request.request_id,
                            Ok(reverse.session_id().into()),
                        )
                        .unwrap();
                    reverse
                },);
                result.unwrap();
                reverse.close().await.unwrap();
                reverse_host.stop().await.unwrap();
                host.stop().await.unwrap();
            })
            .await
            .unwrap();
        })
        .await;
}

#[cfg(feature = "audio")]
#[tokio::test]
async fn voice_uses_the_selected_console_user_and_is_unavailable_on_rdp() {
    LocalSet::new()
        .run_until(async {
            let directory = tempfile::tempdir().unwrap();
            let device = node(&directory, "device");
            let viewer = node(&directory, "viewer");
            let console = candidate(2, WindowsSessionKind::Console, "EXAMPLE\\console");
            let rdp = candidate(7, WindowsSessionKind::Rdp, "EXAMPLE\\remote");
            let windows = windows(vec![console.clone(), rdp.clone()]);
            let mut host = device
                .host(HostConfig {
                    approval: Approval::Auto,
                    windows_sessions: Some(windows.clone()),
                    policy: kd_core::HostPolicy {
                        permissions: vec![Permission::View, Permission::Voice],
                        ..Default::default()
                    },
                    ..Default::default()
                })
                .await
                .unwrap();
            let mut config = options(Some(WindowsSessionSelector::Id(console.id)));
            config.permissions.push(Permission::Voice);
            config.voice = Some(Arc::new(kd_assist::voice::NativeVoice));
            let mut remote = viewer
                .connect_direct(device.local_addr().unwrap(), None, config)
                .await
                .unwrap();
            let voice = host.features(remote.session_id()).unwrap().voice().unwrap();
            assert!(matches!(
                voice.microphone_permission().await,
                Err(kd_session::Error::Unavailable)
            ));
            assert_eq!(*windows.accessed.lock().unwrap(), [console.id]);
            assert_eq!(
                remote.select_windows_session(&rdp).await.unwrap(),
                WindowsSessionSelection::Selected
            );
            assert!(matches!(
                voice.call().await,
                Err(kd_session::Error::Unavailable)
            ));
            assert_eq!(*windows.accessed.lock().unwrap(), [console.id]);
            remote.close().await.unwrap();
            host.stop().await.unwrap();
        })
        .await;
}

#[tokio::test]
async fn annotation_without_view_follows_disconnect_reconnect_switch_and_logoff() {
    LocalSet::new()
        .run_until(async {
            let directory = tempfile::tempdir().unwrap();
            let device = node(&directory, "device");
            let viewer = node(&directory, "viewer");
            let console = candidate(2, WindowsSessionKind::Console, "EXAMPLE\\console");
            let rdp = candidate(7, WindowsSessionKind::Rdp, "EXAMPLE\\remote");
            let windows = windows(vec![console.clone(), rdp.clone()]);
            let mut rdp_ink = windows.annotation[&rdp.key].updates.subscribe();
            let mut console_ink = windows.annotation[&console.key].updates.subscribe();
            let mut config = options(None);
            config.permissions = vec![Permission::Annotation];
            #[cfg(feature = "audio")]
            {
                config.permissions.push(Permission::Voice);
                config.voice = Some(Arc::new(kd_assist::voice::NativeVoice));
            }
            let mut host = device
                .host(HostConfig {
                    approval: Approval::Auto,
                    windows_sessions: Some(windows.clone()),
                    assistance: kd_session::runtime::FeatureOptions {
                        annotation: Some(AnnotationHost::for_windows_sessions()),
                        ..Default::default()
                    },
                    policy: kd_core::HostPolicy {
                        permissions: config.permissions.clone(),
                        ..Default::default()
                    },
                    ..Default::default()
                })
                .await
                .unwrap();
            let remote = viewer
                .connect_direct(device.local_addr().unwrap(), None, config.clone())
                .await
                .unwrap();
            let mut desktop = remote.windows_sessions().unwrap();
            let grants = remote.permissions();
            assert!(config.permissions.iter().all(|grant| grants.contains(grant)));
            assert!(!remote.permissions().contains(&Permission::View));
            let annotation = remote.features().annotation().unwrap();
            let mut state = annotation.status();
            let initial = *tokio::time::timeout(WAIT, state.wait_for(|state| state.revision > 0))
                .await
                .unwrap()
                .unwrap();
            assert!(!initial.available);
            assert_eq!(
                remote.select_windows_session(&rdp).await.unwrap(),
                WindowsSessionSelection::Selected
            );
            let rdp_state = *tokio::time::timeout(WAIT, state.wait_for(|state| state.available))
                .await
                .unwrap()
                .unwrap();
            let rdp_display = remote.displays().await.unwrap().displays[0].id;
            let style = AnnotationStyle {
                tool: AnnotationTool::Pen,
                rgba: 0xff0000ff,
                width_px: 4.0,
                fade_after_ms: 0,
            };
            let point = AnnotationPoint { x: 0.1, y: 0.2 };
            annotation.start(rdp_display, style, point).await.unwrap();
            tokio::time::timeout(WAIT, rdp_ink.wait_for(|updates| {
                matches!(updates.as_slice(), [Update::Start { monitor, .. }] if monitor.width == 384)
            }))
            .await
            .unwrap()
            .unwrap();
            assert!(console_ink.borrow().is_empty());

            annotation.points(vec![point]).await.unwrap();
            tokio::time::timeout(WAIT, rdp_ink.wait_for(|updates| {
                matches!(updates.as_slice(), [Update::Start { .. }, Update::Points { .. }])
            }))
            .await
            .unwrap()
            .unwrap();

            windows.candidates.borrow_mut()[1].connection =
                WindowsSessionConnection::Disconnected as i32;
            phase(&mut desktop, WindowsSessionPhase::Disconnected).await;
            let paused = *tokio::time::timeout(WAIT, state.wait_for(|state| {
                !state.available && state.revision > rdp_state.revision
            }))
            .await
            .unwrap()
            .unwrap();
            assert!(!paused.closed);
            assert!(matches!(rdp_ink.borrow().as_slice(), [
                Update::Start { owner: old, .. }, Update::Points { .. }, Update::Remove { owner }
            ] if old == owner));

            windows.candidates.borrow_mut()[1] = rdp.clone();
            let active = phase(&mut desktop, WindowsSessionPhase::Active).await;
            assert_eq!(active.current(), Some(&rdp));
            let resumed = *tokio::time::timeout(WAIT, state.wait_for(|state| {
                state.available && state.revision > paused.revision
            }))
            .await
            .unwrap()
            .unwrap();
            let resumed_display = remote.displays().await.unwrap().displays[0].id;
            assert_ne!(rdp_display, resumed_display);
            annotation.start(resumed_display, style, point).await.unwrap();
            tokio::time::timeout(WAIT, rdp_ink.wait_for(|updates| {
                matches!(updates.as_slice(), [.., Update::Remove { .. }, Update::Start { monitor, .. }] if monitor.width == 384)
            }))
            .await
            .unwrap()
            .unwrap();

            assert_eq!(
                remote.select_windows_session(&console).await.unwrap(),
                WindowsSessionSelection::Selected
            );
            tokio::time::timeout(WAIT, state.wait_for(|state| {
                state.available && state.revision > resumed.revision
            }))
            .await
            .unwrap()
            .unwrap();
            let console_display = remote.displays().await.unwrap().displays[0].id;
            assert_ne!(resumed_display, console_display);
            assert!(matches!(rdp_ink.borrow().as_slice(), [
                .., Update::Start { owner: old, .. }, Update::Remove { owner }
            ] if old == owner));
            annotation.start(console_display, style, point).await.unwrap();
            tokio::time::timeout(WAIT, console_ink.wait_for(|updates| {
                matches!(updates.as_slice(), [Update::Start { monitor, .. }] if monitor.width == 320)
            }))
            .await
            .unwrap()
            .unwrap();

            let mut remaining = config.permissions.clone();
            remaining.retain(|grant| *grant != Permission::Annotation);
            host.set_session_permissions(remote.session_id(), remaining.clone())
                .unwrap();
            tokio::time::timeout(WAIT, state.wait_for(|state| !state.available))
                .await
                .unwrap()
                .unwrap();
            assert!(matches!(console_ink.borrow().as_slice(), [
                Update::Start { owner: old, .. }, Update::Remove { owner }
            ] if old == owner));
            assert!(remaining.iter().all(|grant| remote.permissions().contains(grant)));

            host.set_session_permissions(remote.session_id(), config.permissions)
                .unwrap();
            tokio::time::timeout(WAIT, state.wait_for(|state| state.available))
                .await
                .unwrap()
                .unwrap();
            annotation.start(console_display, style, point).await.unwrap();
            tokio::time::timeout(WAIT, console_ink.wait_for(|updates| {
                matches!(updates.as_slice(), [.., Update::Remove { .. }, Update::Start { .. }])
            }))
            .await
            .unwrap()
            .unwrap();
            windows.candidates.borrow_mut().remove(0);
            tokio::time::timeout(WAIT, remote.wait_closed()).await.unwrap();
            assert_eq!(remote.close_reason(), Some("windows_session_ended"));
            assert!(matches!(console_ink.borrow().as_slice(), [
                .., Update::Start { owner: old, .. }, Update::Remove { owner }
            ] if old == owner));
            host.stop().await.unwrap();
        })
        .await;
}

#[cfg(feature = "tunnel")]
#[tokio::test]
async fn port_forwarding_alone_does_not_depend_on_a_login() {
    use tokio::io::{AsyncReadExt, AsyncWriteExt};

    async fn echoes(stream: &mut tokio::net::TcpStream) {
        tokio::time::timeout(WAIT, async {
            stream.write_all(b"ping").await.unwrap();
            let mut reply = [0; 4];
            stream.read_exact(&mut reply).await.unwrap();
            assert_eq!(&reply, b"ping");
        })
        .await
        .unwrap();
    }

    LocalSet::new()
        .run_until(async {
            let directory = tempfile::tempdir().unwrap();
            let device = node(&directory, "device");
            let viewer = node(&directory, "viewer");
            let echo = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
            let port = echo.local_addr().unwrap().port();
            tokio::spawn(async move {
                while let Ok((mut stream, _)) = echo.accept().await {
                    tokio::spawn(async move {
                        let (mut read, mut write) = stream.split();
                        let _ = tokio::io::copy(&mut read, &mut write).await;
                    });
                }
            });
            // Nobody has signed in at the console yet.
            let windows = windows(vec![candidate(1, WindowsSessionKind::Console, "")]);
            let mut host = device
                .host(HostConfig {
                    approval: Approval::Auto,
                    windows_sessions: Some(windows.clone()),
                    ..Default::default()
                })
                .await
                .unwrap();
            let mut session = viewer
                .connect_direct(
                    device.local_addr().unwrap(),
                    None,
                    ConnectConfig {
                        permissions: vec![Permission::Tunnel],
                        ..Default::default()
                    },
                )
                .await
                .unwrap();
            let forward = session
                .features()
                .open_port_forward(0, "127.0.0.1", port)
                .await
                .unwrap();
            let mut stream = tokio::net::TcpStream::connect(forward.local_addr())
                .await
                .unwrap();
            echoes(&mut stream).await;

            // Signing in through the forwarded port replaces the console session.
            let mut disconnected = candidate(1, WindowsSessionKind::Console, "EXAMPLE\\user");
            disconnected.key = 5;
            disconnected.connection = WindowsSessionConnection::Disconnected as i32;
            *windows.candidates.borrow_mut() = vec![
                disconnected,
                candidate(3, WindowsSessionKind::Rdp, "EXAMPLE\\user"),
            ];
            tokio::time::sleep(Duration::from_millis(800)).await;
            echoes(&mut stream).await;
            let mut second = tokio::net::TcpStream::connect(forward.local_addr())
                .await
                .unwrap();
            echoes(&mut second).await;
            assert!(windows.accessed.lock().unwrap().is_empty());
            assert_eq!(session.close_reason(), None);

            session.close().await.unwrap();
            host.stop().await.unwrap();
        })
        .await;
}

/// Controllers that are already in use wait until a login is active before they forward a
/// port, and insist on the login they were told to use.
#[cfg(feature = "tunnel")]
#[tokio::test]
async fn port_forwarding_satisfies_controllers_that_wait_for_a_login() {
    LocalSet::new()
        .run_until(async {
            let directory = tempfile::tempdir().unwrap();
            let device = node(&directory, "device");
            let viewer = node(&directory, "viewer");
            let target = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
            let port = target.local_addr().unwrap().port();
            // A session with a picture would have to choose between these.
            let windows = windows(vec![
                candidate(3, WindowsSessionKind::Rdp, "EXAMPLE\\first"),
                candidate(4, WindowsSessionKind::Rdp, "EXAMPLE\\second"),
            ]);
            let mut host = device
                .host(HostConfig {
                    approval: Approval::Auto,
                    windows_sessions: Some(windows.clone()),
                    ..Default::default()
                })
                .await
                .unwrap();
            for named in [
                None,
                Some(WindowsSessionSelector::Console),
                Some(WindowsSessionSelector::Id(4)),
                Some(WindowsSessionSelector::User("second".into())),
            ] {
                let mut session = viewer
                    .connect_direct(
                        device.local_addr().unwrap(),
                        None,
                        ConnectConfig {
                            permissions: vec![Permission::Tunnel],
                            windows_session: named.clone(),
                            ..Default::default()
                        },
                    )
                    .await
                    .unwrap_or_else(|error| panic!("{named:?}: {error}"));
                let state = session.windows_sessions().unwrap().borrow().clone();
                assert_eq!(state.status.phase(), WindowsSessionPhase::Active);
                assert!(state.status.detached);
                assert!(state.candidates.is_empty());
                assert_eq!(
                    session
                        .features()
                        .probe_port("127.0.0.1", port)
                        .await
                        .unwrap(),
                    kd_proto::v1::TunnelStatus::Success
                );
                session.close().await.unwrap();
            }
            assert!(windows.accessed.lock().unwrap().is_empty());
            host.stop().await.unwrap();
        })
        .await;
}

#[cfg(feature = "tunnel")]
#[tokio::test]
async fn port_forwarding_that_is_not_allowed_asks_nobody() {
    #[derive(Default)]
    struct Waits(Cell<usize>);
    impl kd_core::ConnectDelegate for Waits {
        fn show_sas(&self, _: &kd_core::PeerInfo) {}
        fn waiting_approval(&self, _: Duration) {
            self.0.set(self.0.get() + 1);
        }
    }

    LocalSet::new()
        .run_until(async {
            let directory = tempfile::tempdir().unwrap();
            let device = node(&directory, "device");
            let viewer = node(&directory, "viewer");
            let windows = windows(vec![candidate(1, WindowsSessionKind::Console, "")]);
            let mut host = device
                .host(HostConfig {
                    approval: Approval::Mode(ApprovalMode::AlwaysConfirm),
                    windows_sessions: Some(windows.clone()),
                    policy: kd_core::HostPolicy {
                        permissions: vec![Permission::View],
                        ..Default::default()
                    },
                    ..Default::default()
                })
                .await
                .unwrap();
            let waits = Rc::new(Waits::default());
            let connect = |permissions| {
                viewer.connect_direct(
                    device.local_addr().unwrap(),
                    None,
                    ConnectConfig {
                        permissions,
                        delegate: Some(waits.clone()),
                        ..Default::default()
                    },
                )
            };
            assert!(matches!(
                connect(vec![Permission::Tunnel]).await,
                Err(kd_core::Error::Session(kd_session::Error::PermissionDenied))
            ));
            assert_eq!(waits.0.get(), 0);
            assert!(windows.confirmations.borrow().is_empty());

            // Any other session is still confirmed, and opens without the port forwarding.
            let mut session = connect(vec![Permission::View, Permission::Tunnel])
                .await
                .unwrap();
            assert_eq!(waits.0.get(), 1);
            assert_eq!(*windows.confirmations.borrow(), [1]);
            assert_eq!(session.permissions(), [Permission::View]);
            session.close().await.unwrap();
            host.stop().await.unwrap();
        })
        .await;
}
