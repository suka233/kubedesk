#![cfg(all(
    feature = "audio",
    feature = "assist",
    feature = "recording",
    feature = "screen",
    feature = "input"
))]
#![cfg(feature = "runtime")]
mod support;
use kd_assist::{
    audio::{self, AudioBackend, Capture, Playback},
    system::{PowerAction, PrivacyGuard, SystemBackend},
};
use kd_capture::{
    CaptureError, CaptureOptions, Capturer, CursorReader, CursorState, DisplayInfo, FrameReceiver,
    FrameSender, frame_channel,
};
use kd_proto::v1::{self as wire, Permission as P, session_message::Payload};
use kd_session::{HostSession, ViewerSession, core::ChannelKind, runtime::*};
use kd_testkit::pattern::PatternCapturer;
use std::{
    sync::{
        Arc, Mutex,
        atomic::{AtomicBool, AtomicUsize, Ordering},
    },
    time::Duration,
};
use tokio::task::LocalSet;

#[derive(Default)]
struct FakeSystem {
    actions: Mutex<Vec<PowerAction>>,
    active: Arc<AtomicUsize>,
}
struct Guard(Arc<AtomicUsize>);
impl PrivacyGuard for Guard {}
impl Drop for Guard {
    fn drop(&mut self) {
        self.0.fetch_sub(1, Ordering::SeqCst);
    }
}
impl SystemBackend for FakeSystem {
    fn power(&self, action: PowerAction) -> kd_assist::Result<()> {
        self.actions.lock().unwrap().push(action);
        Ok(())
    }
    fn privacy(&self, _: bool) -> kd_assist::Result<Box<dyn PrivacyGuard>> {
        self.active.fetch_add(1, Ordering::SeqCst);
        Ok(Box::new(Guard(self.active.clone())))
    }
    fn macs(&self) -> kd_assist::Result<Vec<[u8; 6]>> {
        Ok(vec![[2, 0, 94, 16, 0, 1]])
    }
}
#[derive(Default)]
struct FakeAudio {
    samples: Arc<Mutex<Vec<f32>>>,
    players: Arc<AtomicUsize>,
}
struct Player {
    samples: Arc<Mutex<Vec<f32>>>,
    players: Arc<AtomicUsize>,
}
impl Playback for Player {
    fn push(&self, pcm: &[f32]) -> kd_assist::Result<()> {
        *self.samples.lock().unwrap() = pcm.to_vec();
        Ok(())
    }
}
impl Drop for Player {
    fn drop(&mut self) {
        self.players.fetch_sub(1, Ordering::SeqCst);
    }
}
impl AudioBackend for FakeAudio {
    fn capture(&self) -> kd_assist::Result<Capture> {
        let (tx, rx) = tokio::sync::mpsc::channel(3);
        std::thread::spawn(move || {
            let pcm: Vec<f32> = (0..audio::FRAME_SAMPLES)
                .map(|i| (i as f32 * 0.03).sin() * 0.4)
                .collect();
            while !tx.is_closed() {
                let _ = tx.try_send(pcm.clone());
                std::thread::sleep(Duration::from_millis(20));
            }
        });
        Ok(Capture::from_receiver(rx))
    }
    fn playback(&self) -> kd_assist::Result<Box<dyn Playback>> {
        self.players.fetch_add(1, Ordering::SeqCst);
        Ok(Box::new(Player {
            samples: self.samples.clone(),
            players: self.players.clone(),
        }))
    }
}
async fn until(mut predicate: impl FnMut() -> bool) {
    tokio::time::timeout(Duration::from_secs(5), async {
        while !predicate() {
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
    })
    .await
    .unwrap();
}

#[tokio::test]
async fn encrypted_audio_system_actions_and_revocation_cleanup() {
    LocalSet::new().run_until(async {
        let mut pair = support::pair(Default::default()).await;
        let grants = vec![P::Audio, P::Restart, P::Privacy, P::Chat];
        let policy = support::policy(false); policy.lock().unwrap().permissions = grants.clone();
        let (h, v) = support::authenticate(&mut pair, policy, &Default::default(), &Default::default(), &grants).await;
        h.unwrap(); v.unwrap();
        // Open this stream before revocation, then bypass the local feature API after revocation.
        let (raw, mut raw_response) = pair.viewer.open_channel(ChannelKind::System).await.unwrap();
        let system = Arc::new(FakeSystem::default()); let audio = Arc::new(FakeAudio::default());
        let (host, host_handle) = HostSession::new(pair.host, support::resources(Default::default(), 32, 32), Box::new(support::HostUi::default())).unwrap();
        let (host, host_features) = host.with_features(FeatureOptions { system: system.clone(), audio: audio.clone(), ..Default::default() });
        let (viewer, viewer_handle, _) = ViewerSession::new(pair.viewer).unwrap();
        let (viewer, features) = viewer.with_features(FeatureOptions { audio: audio.clone(), ..Default::default() });
        let host = tokio::task::spawn_local(host.run()); let viewer = tokio::task::spawn_local(viewer.run());
        for action in [PowerAction::Lock, PowerAction::Logout, PowerAction::Restart] { features.power(action).await.unwrap(); }
        assert_eq!(*system.actions.lock().unwrap(), [PowerAction::Lock, PowerAction::Logout, PowerAction::Restart]);
        assert_eq!(features.remote_macs().await.unwrap(), [[2, 0, 94, 16, 0, 1]]);
        features.set_privacy(true, true).await.unwrap(); assert_eq!(system.active.load(Ordering::SeqCst), 1);
        features.set_audio_volume(0.25).unwrap(); features.set_audio_enabled(true).await.unwrap();
        until(|| audio.samples.lock().unwrap().iter().any(|v| v.abs() > 0.02)).await;
        assert!(audio.samples.lock().unwrap().iter().all(|v| v.abs() < 0.2));
        features.set_audio_volume(0.0).unwrap(); until(|| { let samples = audio.samples.lock().unwrap(); !samples.is_empty() && samples.iter().all(|v| *v == 0.0) }).await;
        host_handle.set_permissions(vec![P::Chat]).await.unwrap();
        until(|| features.permissions() == vec![P::Chat] && audio.players.load(Ordering::SeqCst) == 0 && system.active.load(Ordering::SeqCst) == 0).await;
        assert!(features.set_audio_enabled(true).await.is_err()); assert!(features.power(PowerAction::Lock).await.is_err());
        raw.send_wait(wire::SessionMessage { payload: Some(Payload::SystemRequest(wire::SystemRequest { action: wire::SystemAction::Restart as i32, block_input: false, ..Default::default() })) }).await.unwrap();
        assert!(matches!(raw_response.recv().await.unwrap().payload, Some(Payload::SystemResult(result)) if !result.success));
        assert_eq!(system.actions.lock().unwrap().len(), 3);
        host_handle.set_permissions(grants).await.unwrap(); until(|| features.permissions().contains(&P::Privacy)).await;
        features.set_privacy(true, false).await.unwrap();
        let mut chat = host_features.subscribe(); features.send_chat("hello after regrant").await.unwrap();
        assert!(matches!(chat.recv().await.unwrap(), FeatureEvent::Chat(text) if text == "hello after regrant"));
        viewer_handle.close(wire::CloseReason::Normal).await.unwrap(); viewer.await.unwrap().unwrap(); host.await.unwrap().unwrap();
        assert_eq!(system.active.load(Ordering::SeqCst), 0);
    }).await;
}

#[tokio::test]
async fn recording_policy_refuses_unprepared_viewers_and_records_original_packets() {
    LocalSet::new()
        .run_until(async {
            for prepared in [false, true] {
                let mut pair = support::pair(Default::default()).await;
                let mut hello = host_hello(&RegistryEncoderFactory);
                hello.recording_required = true;
                let mut viewer_hello = viewer_hello(&[P::View]);
                kd_session::runtime::prefer_video_codec(&mut viewer_hello, wire::Codec::Vp9);
                viewer_hello.recording_ready = prepared;
                let host_ui = support::HostUi::default();
                let viewer_ui = support::ViewerUi::default();
                let (h, v) = tokio::join!(
                    pair.host
                        .authenticate_host(hello, support::policy(false), &host_ui),
                    pair.viewer.authenticate_viewer(
                        viewer_hello,
                        &viewer_ui,
                        &mut pair.viewer_cache
                    )
                );
                if !prepared {
                    assert!(h.is_err() && v.is_err());
                    continue;
                }
                h.unwrap();
                v.unwrap();
                let directory = tempfile::tempdir().unwrap();
                let path = directory.path().join("session.capture");
                let (host, _) = HostSession::new(
                    pair.host,
                    support::resources(Default::default(), 32, 32),
                    Box::new(support::HostUi::default()),
                )
                .unwrap();
                let (viewer, handle, mut frames) = ViewerSession::new(pair.viewer).unwrap();
                handle
                    .attach_recording(RecordingFile::create(&path).unwrap())
                    .unwrap();
                assert!(handle.stop_recording().is_err());
                let host = tokio::task::spawn_local(host.run());
                let viewer = tokio::task::spawn_local(viewer.run());
                let displays = handle.wait_displays().await.unwrap();
                handle
                    .select_display(displays.displays[0].id)
                    .await
                    .unwrap();
                for _ in 0..3 {
                    tokio::time::timeout(Duration::from_secs(5), frames.recv())
                        .await
                        .unwrap()
                        .unwrap();
                }
                handle.close(wire::CloseReason::Normal).await.unwrap();
                viewer.await.unwrap().unwrap();
                host.await.unwrap().unwrap();
                let paths = handle.recorded_paths();
                assert_eq!(paths, [path.with_extension("webm")]);
                let data = std::fs::read(&paths[0]).unwrap();
                assert_eq!(&data[..4], b"\x1a\x45\xdf\xa3");
                assert_eq!(std::fs::read_dir(directory.path()).unwrap().count(), 1);
            }
        })
        .await;
}

#[tokio::test]
async fn elevation_reports_rejection_cancellation_and_handoff_on_the_same_link() {
    LocalSet::new().run_until(async {
        let mut pair = support::pair(Default::default()).await;
        let (portable, mut requests) = PortableElevation::channel();
        let integration = HostElevation::Portable(portable);
        let mut hello = host_hello(&RegistryEncoderFactory);
        hello.platform = wire::Platform::Windows as i32;
        integration.advertise(&mut hello);
        let grants = vec![P::View, P::Input, P::Chat];
        let policy = support::policy(false);
        policy.lock().unwrap().permissions = grants.clone();
        let host_ui = support::HostUi::default();
        let viewer_ui = support::ViewerUi::default();
        let (host, viewer) = tokio::join!(
            pair.host.authenticate_host(hello, policy, &host_ui),
            pair.viewer.authenticate_viewer(viewer_hello(&grants), &viewer_ui, &mut pair.viewer_cache),
        );
        host.unwrap();
        viewer.unwrap();
        let (host, _) = HostSession::new(pair.host, support::resources(Default::default(), 32, 32), Box::new(host_ui)).unwrap();
        let (host, host_features) = host.with_features(FeatureOptions { elevation: Some(integration), ..Default::default() });
        let (viewer, viewer_handle, _) = ViewerSession::new(pair.viewer).unwrap();
        let (viewer, features) = viewer.with_features(FeatureOptions::default());
        let host = tokio::task::spawn_local(host.run());
        let viewer = tokio::task::spawn_local(viewer.run());
        assert_eq!(features.elevation_mode(), ElevationMode::Portable);

        for outcome in [
            ElevationProgress::Rejected,
            ElevationProgress::Failed { reason: "uac_cancelled".into() },
            ElevationProgress::Failed { reason: "uac_timeout".into() },
            ElevationProgress::Reconnecting,
        ] {
            let mut updates = Vec::new();
            let mut host_events = host_features.subscribe();
            let (result, reported) = tokio::join!(
                features.request_elevation(|update| updates.push(update)),
                async {
                    let prompt = requests.recv().await.unwrap();
                    assert!(prompt.is_pending());
                    let busy = features.request_elevation(|_| panic!("concurrent approval prompt")).await.unwrap();
                    assert_eq!(busy, ElevationProgress::Failed { reason: "busy".into() });
                    if outcome != ElevationProgress::Rejected {
                        prompt.report(ElevationProgress::Elevating).await.unwrap();
                    }
                    prompt.report(outcome.clone()).await
                },
            );
            assert!(
                result.as_ref().is_ok_and(|result| *result == outcome) && reported.is_ok(),
                "expected {outcome:?}, controller {result:?}, host {reported:?}, host event {:?}",
                host_events.try_recv()
            );
            assert_eq!(updates.first(), Some(&ElevationProgress::WaitingApproval));
            let mut chat = host_features.subscribe();
            features.send_chat("same session").await.unwrap();
            assert!(matches!(chat.recv().await.unwrap(), FeatureEvent::Chat(text) if text == "same session"));
        }
        viewer_handle.close(wire::CloseReason::Normal).await.unwrap();
        viewer.await.unwrap().unwrap();
        host.await.unwrap().unwrap();
    }).await;
}

#[derive(Default)]
struct PortableDesktop {
    inaccessible: AtomicBool,
    cursor_errors: AtomicUsize,
    frames: Mutex<Option<FrameSender>>,
}

#[derive(Clone)]
struct PortableBackend(Arc<PortableDesktop>);

impl PortableBackend {
    fn cursor(&self) -> kd_capture::Result<Option<CursorState>> {
        if self.0.inaccessible.load(Ordering::SeqCst) {
            self.0.cursor_errors.fetch_add(1, Ordering::SeqCst);
            return Err(CaptureError::PermissionDenied);
        }
        Ok(Some(support::fake_cursor()))
    }
}

impl Capturer for PortableBackend {
    fn displays(&self) -> kd_capture::Result<Vec<DisplayInfo>> {
        if self.0.inaccessible.load(Ordering::SeqCst) {
            return Err(CaptureError::PermissionDenied);
        }
        PatternCapturer::default().displays()
    }

    fn start(&mut self, _: &str, _: CaptureOptions) -> kd_capture::Result<FrameReceiver> {
        if self.0.inaccessible.load(Ordering::SeqCst) {
            return Err(CaptureError::PermissionDenied);
        }
        let (sender, receiver) = frame_channel();
        sender.send(PatternCapturer::default().frame_at(0));
        *self.0.frames.lock().unwrap() = Some(sender);
        Ok(receiver)
    }

    fn stop(&mut self) -> kd_capture::Result<()> {
        self.0.frames.lock().unwrap().take();
        Ok(())
    }
}

#[tokio::test]
async fn portable_elevation_survives_desktop_loss_and_abandons_handoff_on_disconnect() {
    LocalSet::new().run_until(async {
        tokio::time::timeout(Duration::from_secs(10), async {
            let mut pair = support::resumable_pair(Default::default()).await;
            let (portable, mut requests) = PortableElevation::channel();
            let integration = HostElevation::Portable(portable);
            let mut hello = host_hello(&RegistryEncoderFactory);
            hello.platform = wire::Platform::Windows as i32;
            integration.advertise(&mut hello);
            let grants = vec![P::View, P::Input, P::Chat];
            let policy = support::policy(true);
            policy.lock().unwrap().permissions = grants.clone();
            let host_ui = support::HostUi::default();
            let viewer_ui = support::ViewerUi::default();
            let (host, viewer) = tokio::join!(
                pair.host.authenticate_host(hello, policy, &host_ui),
                pair.viewer.authenticate_viewer(viewer_hello(&grants), &viewer_ui, &mut pair.viewer_cache),
            );
            host.unwrap();
            viewer.unwrap();
            assert!(pair.viewer.recovery_handle().is_some());
            let backend = PortableBackend(Arc::default());
            let actions = Arc::new(Mutex::new(Vec::new()));
            let mut resources = support::resources(actions.clone(), 320, 180);
            let cursor = backend.clone();
            resources.cursor = CursorReader::polling(move || move || cursor.cursor());
            resources.capturer = Box::new(backend.clone());
            let callbacks = host_ui.callbacks.clone();
            let (host, _) = HostSession::new(pair.host, resources, Box::new(host_ui)).unwrap();
            let (host, host_features) = host.with_features(FeatureOptions { elevation: Some(integration), ..Default::default() });
            let (viewer, handle, mut frames) = ViewerSession::new(pair.viewer).unwrap();
            let (viewer, features) = viewer.with_features(FeatureOptions::default());
            let host = tokio::task::spawn_local(host.run());
            let viewer = tokio::task::spawn_local(viewer.run());
            let displays = handle.wait_displays().await.unwrap();
            handle.select_display(displays.displays[0].id).await.unwrap();
            assert!(frames.recv().await.is_some());

            let (stages, mut progress) = tokio::sync::mpsc::unbounded_channel();
            let (result, pending_reads) = tokio::join!(
                features.request_elevation(|stage| stages.send(stage).unwrap()),
                async {
                    let prompt = requests.recv().await.unwrap();
                    assert_eq!(progress.recv().await, Some(ElevationProgress::WaitingApproval));
                    prompt.report(ElevationProgress::Elevating).await.unwrap();
                    assert_eq!(progress.recv().await, Some(ElevationProgress::Elevating));
                    backend.0.inaccessible.store(true, Ordering::SeqCst);
                    backend.0.frames.lock().unwrap().take();
                    handle.send_input(Payload::TextInput(wire::TextInput { text: "blocked".into() })).await.unwrap();
                    let mut chat = host_features.subscribe();
                    features.send_chat("while waiting for UAC").await.unwrap();
                    assert!(matches!(chat.recv().await.unwrap(), FeatureEvent::Chat(text) if text == "while waiting for UAC"));
                    // The sampler finishes its last active interval after the host stops asking.
                    // A host that kept asking would be sampled at 60 Hz, so no 150 ms window would stay quiet.
                    let pending_reads = tokio::time::timeout(Duration::from_secs(5), async {
                        let mut reads = backend.0.cursor_errors.load(Ordering::SeqCst);
                        loop {
                            tokio::time::sleep(Duration::from_millis(150)).await;
                            let latest = backend.0.cursor_errors.load(Ordering::SeqCst);
                            if latest == reads {
                                break reads;
                            }
                            reads = latest;
                        }
                    })
                    .await
                    .expect("cursor reads continued while the desktop was inaccessible");
                    assert!(prompt.is_pending());
                    prompt.report(ElevationProgress::Failed { reason: "uac_timeout".into() }).await.unwrap();
                    pending_reads
                },
            );
            assert_eq!(result.unwrap(), ElevationProgress::Failed { reason: "uac_timeout".into() });
            // Windows may still show the secure desktop after the request times out.
            until(|| backend.0.cursor_errors.load(Ordering::SeqCst) > pending_reads).await;
            backend.0.inaccessible.store(false, Ordering::SeqCst);
            assert!(frames.recv().await.is_some());
            handle.send_input(Payload::TextInput(wire::TextInput { text: "restored".into() })).await.unwrap();
            until(|| actions.lock().unwrap().contains(&support::Action::Text("restored".into()))).await;
            assert!(!actions.lock().unwrap().contains(&support::Action::Text("blocked".into())));

            let (result, ()) = tokio::join!(
                features.request_elevation(|_| {}),
                async {
                    let prompt = requests.recv().await.unwrap();
                    prompt.report(ElevationProgress::Elevating).await.unwrap();
                    handle.close(wire::CloseReason::Normal).await.unwrap();
                    until(|| !prompt.is_pending()).await;
                    assert!(prompt.report(ElevationProgress::Reconnecting).await.is_err());
                },
            );
            assert!(result.is_err());
            assert_eq!(viewer.await.unwrap().unwrap(), SessionEnd::Closed(wire::CloseReason::Normal));
            assert_eq!(host.await.unwrap().unwrap(), SessionEnd::Closed(wire::CloseReason::Normal));
            assert_eq!(callbacks.ended.load(Ordering::SeqCst), 1);
        }).await.unwrap();
    }).await;
}

#[tokio::test]
async fn first_input_grant_initializes_deferred_desktop_resources_once() {
    LocalSet::new()
        .run_until(async {
            let mut pair = support::pair(Default::default()).await;
            let policy = support::policy(false);
            policy.lock().unwrap().permissions = vec![P::Chat];
            let (h, v) = support::authenticate(
                &mut pair,
                policy,
                &Default::default(),
                &Default::default(),
                &[P::Input, P::Chat],
            )
            .await;
            h.unwrap();
            v.unwrap();
            let calls = Arc::new(AtomicUsize::new(0));
            let initialized = calls.clone();
            let actions = Arc::new(Mutex::new(Vec::new()));
            let injected = actions.clone();
            let (host, control) = HostSession::new(
                pair.host,
                support::resources(Default::default(), 32, 32),
                Box::new(support::HostUi::default()),
            )
            .unwrap();
            let host = host.with_deferred_resources(move || {
                initialized.fetch_add(1, Ordering::SeqCst);
                Ok(support::resources(injected, 32, 32))
            });
            let (viewer, handle, _) = ViewerSession::new(pair.viewer).unwrap();
            let host = tokio::task::spawn_local(host.run());
            let viewer = tokio::task::spawn_local(viewer.run());
            assert_eq!(calls.load(Ordering::SeqCst), 0);
            assert!(
                handle
                    .send_input(Payload::TextInput(wire::TextInput {
                        text: "denied".into()
                    }))
                    .await
                    .is_err()
            );
            control
                .set_permissions(vec![P::Chat, P::Input])
                .await
                .unwrap();
            until(|| handle.permissions().contains(&P::Input)).await;
            handle
                .send_input(Payload::TextInput(wire::TextInput {
                    text: "new grant".into(),
                }))
                .await
                .unwrap();
            until(|| {
                actions
                    .lock()
                    .unwrap()
                    .contains(&support::Action::Text("new grant".into()))
            })
            .await;
            assert_eq!(calls.load(Ordering::SeqCst), 1);
            control.set_permissions(vec![P::Chat]).await.unwrap();
            until(|| !handle.permissions().contains(&P::Input)).await;
            control
                .set_permissions(vec![P::Chat, P::Input])
                .await
                .unwrap();
            until(|| handle.permissions().contains(&P::Input)).await;
            assert_eq!(calls.load(Ordering::SeqCst), 1);
            handle.close(wire::CloseReason::Normal).await.unwrap();
            viewer.await.unwrap().unwrap();
            host.await.unwrap().unwrap();
        })
        .await;
}
