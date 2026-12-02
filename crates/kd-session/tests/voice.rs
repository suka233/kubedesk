#![cfg(feature = "audio")]

mod support;

use kd_assist::{
    Error as AudioError,
    audio::{self, AudioBackend, Capture, Playback},
    voice::{FRAME_SAMPLES, Frame, MicrophonePermission, VoiceBackend, VoiceIo, VoicePlayback},
};
use kd_proto::v1::{
    CloseReason, Permission, SessionMessage, VoiceAction, VoiceFailure, VoiceSignal,
    session_message::Payload,
};
use kd_session::{Error, HostSession, ViewerSession, core::ChannelKind, runtime::*};
use std::{
    sync::{
        Arc,
        atomic::{AtomicBool, AtomicUsize, Ordering},
    },
    time::Duration,
};
use tokio::{
    sync::mpsc,
    task::{JoinHandle, LocalSet},
};

#[derive(Default)]
struct Audio {
    opens: AtomicUsize,
    live: AtomicUsize,
    played: AtomicUsize,
    denied: AtomicBool,
}

struct Backend(Arc<Audio>);
struct SystemAudio;
impl AudioBackend for SystemAudio {
    fn capture(&self) -> kd_assist::Result<Capture> {
        let (tx, rx) = mpsc::channel(3);
        tokio::spawn(async move {
            let mut clock = tokio::time::interval(Duration::from_millis(20));
            while !tx.is_closed() {
                clock.tick().await;
                let _ = tx.try_send(vec![0.2; audio::FRAME_SAMPLES]);
            }
        });
        Ok(Capture::from_receiver(rx))
    }
    fn playback(&self) -> kd_assist::Result<Box<dyn Playback>> {
        Ok(Box::new(Self))
    }
}
impl Playback for SystemAudio {
    fn push(&self, pcm: &[f32]) -> kd_assist::Result<()> {
        assert_eq!(pcm.len(), audio::FRAME_SAMPLES);
        Ok(())
    }
}

struct Player(Arc<Audio>, JoinHandle<()>);
impl VoicePlayback for Player {
    fn push(&mut self, pcm: &[f32]) -> kd_assist::Result<()> {
        assert_eq!(pcm.len(), FRAME_SAMPLES);
        assert!(pcm.iter().all(|sample| sample.is_finite()));
        self.0.played.fetch_add(1, Ordering::Relaxed);
        Ok(())
    }
}
impl Drop for Player {
    fn drop(&mut self) {
        self.1.abort();
        self.0.live.fetch_sub(1, Ordering::SeqCst);
    }
}

#[async_trait::async_trait]
impl VoiceBackend for Backend {
    async fn microphone_permission(&self) -> kd_assist::Result<MicrophonePermission> {
        Ok(if self.0.denied.load(Ordering::SeqCst) {
            MicrophonePermission::Denied
        } else {
            MicrophonePermission::Granted
        })
    }
    async fn open(&self) -> kd_assist::Result<VoiceIo> {
        self.microphone_permission().await?.check()?;
        self.0.opens.fetch_add(1, Ordering::SeqCst);
        self.0.live.fetch_add(1, Ordering::SeqCst);
        let (tx, capture) = mpsc::channel(3);
        let task = tokio::spawn(async move {
            let mut clock = tokio::time::interval(Duration::from_millis(20));
            for sequence in 0.. {
                clock.tick().await;
                let samples = (0..FRAME_SAMPLES)
                    .map(|i| (i as f32 * 0.0576).sin() * 0.2)
                    .collect();
                let _ = tx.try_send(Frame { sequence, samples });
            }
        });
        Ok(VoiceIo {
            capture,
            playback: Box::new(Player(self.0.clone(), task)),
        })
    }
}

async fn authenticate(pair: &mut support::Pair, host_voice: bool) {
    let grants = [Permission::Voice, Permission::Chat, Permission::Audio];
    let policy = support::policy(false);
    policy.lock().unwrap().permissions = grants.to_vec();
    let mut host = host_hello(&RegistryEncoderFactory);
    let mut viewer = viewer_hello(&grants);
    if host_voice {
        advertise_voice(&mut host, false);
    }
    advertise_voice(&mut viewer, true);
    assert_eq!(
        viewer.requested_permissions,
        [Permission::Chat as i32, Permission::Audio as i32]
    );
    let host_ui = support::HostUi::default();
    let viewer_ui = support::ViewerUi::default();
    let (left, right) = tokio::join!(
        pair.host.authenticate_host(host, policy, &host_ui),
        pair.viewer
            .authenticate_viewer(viewer, &viewer_ui, &mut pair.viewer_cache)
    );
    let expected = if host_voice {
        grants.to_vec()
    } else {
        vec![Permission::Chat, Permission::Audio]
    };
    for ready in [left.unwrap(), right.unwrap()] {
        assert_eq!(ready.permissions.len(), expected.len());
        assert!(
            expected
                .iter()
                .all(|permission| ready.permissions.contains(permission))
        );
    }
}

async fn state(voice: &VoiceHandle, predicate: impl Fn(&VoiceState) -> bool) -> VoiceState {
    *tokio::time::timeout(Duration::from_secs(5), voice.changes().wait_for(predicate))
        .await
        .unwrap()
        .unwrap()
}

async fn until(mut predicate: impl FnMut() -> bool) {
    tokio::time::timeout(Duration::from_secs(5), async {
        while !predicate() {
            tokio::time::sleep(Duration::from_millis(5)).await;
        }
    })
    .await
    .unwrap();
}

async fn connect(caller: &VoiceHandle, peer: &VoiceHandle) -> (u64, u64) {
    let a = caller.call().await.unwrap();
    let b = state(peer, |state| state.phase == VoicePhase::Incoming)
        .await
        .id;
    peer.answer(b).await.unwrap();
    state(caller, |state| state.phase == VoicePhase::Active).await;
    state(peer, |state| state.phase == VoicePhase::Active).await;
    (a, b)
}

async fn system_audio_frame(events: &mut tokio::sync::broadcast::Receiver<FeatureEvent>) {
    tokio::time::timeout(Duration::from_secs(5), async {
        while !matches!(events.recv().await.unwrap(), FeatureEvent::Audio { .. }) {}
    })
    .await
    .unwrap();
}

struct GroupPeer {
    view: kd_session::runtime::ViewerHandle,
    remote: VoiceHandle,
    local: VoiceHandle,
    host: kd_session::runtime::HostHandle,
    audio: Arc<Audio>,
}

async fn group_peer(
    room: &CollaborationHost,
    name: &str,
    host_audio: Option<Arc<Audio>>,
    legacy: bool,
) -> GroupPeer {
    let grants = [
        Permission::View,
        Permission::Input,
        Permission::Chat,
        Permission::Voice,
    ];
    let mut pair = support::pair(Default::default()).await;
    let policy = support::policy(false);
    policy.lock().unwrap().permissions = grants.to_vec();
    let mut host = host_hello(&RegistryEncoderFactory);
    advertise_voice(&mut host, false);
    advertise_group_voice(&mut host);
    let mut viewer = viewer_hello(&grants);
    advertise_voice(&mut viewer, true);
    viewer.participant_name = name.to_owned();
    if legacy {
        let capabilities = viewer.capabilities.as_mut().unwrap();
        capabilities
            .features
            .retain(|feature| *feature != kd_proto::v1::Feature::Collaboration as i32);
        capabilities
            .channels
            .retain(|channel| *channel != kd_proto::v1::ChannelKind::Presence as i32);
    } else {
        advertise_group_voice(&mut viewer);
    }
    let host_ui = support::HostUi::default();
    let viewer_ui = support::ViewerUi::default();
    let (left, right) = tokio::join!(
        pair.host.authenticate_host(host, policy, &host_ui),
        pair.viewer
            .authenticate_viewer(viewer, &viewer_ui, &mut pair.viewer_cache),
    );
    assert!(left.unwrap().permissions.contains(&Permission::Voice));
    assert!(right.unwrap().permissions.contains(&Permission::Voice));
    let (host, host_handle) = HostSession::new(
        pair.host,
        support::resources(Default::default(), 64, 48),
        Box::new(host_ui),
    )
    .unwrap();
    let (host, features) = host
        .with_collaboration(room.clone(), name.into())
        .with_features(FeatureOptions {
            voice: host_audio.map(|audio| Arc::new(Backend(audio)) as Arc<dyn VoiceBackend>),
            ..Default::default()
        });
    tokio::task::spawn_local(host.run());
    let audio = Arc::new(Audio::default());
    let (viewer, view, _) = ViewerSession::new(pair.viewer).unwrap();
    let (viewer, remote) = viewer.with_features(FeatureOptions {
        voice: Some(Arc::new(Backend(audio.clone()))),
        ..Default::default()
    });
    tokio::task::spawn_local(viewer.run());
    GroupPeer {
        view,
        remote: remote.voice().unwrap(),
        local: features.voice().unwrap(),
        host: host_handle,
        audio,
    }
}

#[tokio::test]
async fn remote_conference_survives_local_rejection_and_keeps_video_responsive() {
    LocalSet::new()
        .run_until(async {
            let (room, commands) = CollaborationHost::new();
            let running = room.clone();
            tokio::task::spawn_local(async move { running.run().await });
            let host_audio = Arc::new(Audio::default());
            assert!(matches!(
                commands.join_local_voice(0).await,
                Err(Error::NoActiveGroupVoice)
            ));
            let a = group_peer(&room, "a", Some(host_audio.clone()), false).await;
            assert!(matches!(
                commands.join_local_voice(0).await,
                Err(Error::NoActiveGroupVoice)
            ));
            let a_id = a.remote.call().await.unwrap();
            let first = state(&a.local, |state| state.phase == VoicePhase::Incoming).await;
            state(&a.remote, |state| state.phase == VoicePhase::Active).await;
            let b = group_peer(&room, "b", Some(host_audio.clone()), false).await;
            let b_id = b.remote.call().await.unwrap();
            let c = group_peer(&room, "c", Some(host_audio.clone()), false).await;
            c.remote.call().await.unwrap();
            let c_presence = c.view.collaboration().unwrap();
            let mut changes = c_presence.changes();
            let members = tokio::time::timeout(Duration::from_secs(3), async {
                let mut latest = changes.latest();
                while latest
                    .participants
                    .iter()
                    .filter(|person| person.speaking)
                    .count()
                    != 3
                {
                    latest = changes.changed().await.unwrap();
                }
                latest
            })
            .await
            .unwrap();
            assert!(members.voice_active);
            assert!(!members.participants[0].in_voice);
            assert_eq!(host_audio.opens.load(Ordering::SeqCst), 0);
            assert_eq!(b.local.state().phase, VoicePhase::Idle);
            assert_eq!(c.local.state().phase, VoicePhase::Idle);
            let b_participant = members
                .participants
                .iter()
                .find(|person| person.display_name == "b")
                .unwrap()
                .id;
            commands
                .control(0, HostControl::MuteVoice(b_participant))
                .await
                .unwrap();
            state(&b.remote, |state| state.local_muted).await;
            let muted = tokio::time::timeout(Duration::from_secs(3), async {
                loop {
                    let snapshot = changes.changed().await.unwrap();
                    if let Some(participant) = snapshot
                        .participants
                        .iter()
                        .find(|person| person.id == b_participant && person.voice_muted_by_host)
                    {
                        break participant.clone();
                    }
                }
            })
            .await
            .unwrap();
            assert!(muted.voice_muted);
            b.remote.set_muted(b_id, false).await.unwrap();

            let old = group_peer(&room, "old", Some(host_audio.clone()), true).await;
            old.remote.call().await.unwrap();
            state(&old.remote, |state| {
                state.end_reason == Some(VoiceEnd::Busy)
            })
            .await;
            a.local.reject(first.id).await.unwrap();
            assert_eq!(host_audio.opens.load(Ordering::SeqCst), 0);
            let played = a.audio.played.load(Ordering::Relaxed);
            let display = a.view.wait_displays().await.unwrap().displays[0].id;
            a.view.select_display(display).await.unwrap();
            let mut video = a.view.frames_for_display(display);
            tokio::time::timeout(Duration::from_secs(3), async {
                for _ in 0..5 {
                    video.recv().await.unwrap();
                }
                until(|| a.audio.played.load(Ordering::Relaxed) > played + 3).await;
            })
            .await
            .expect("mixing must leave video and the desktop session responsive");
            assert_eq!(a.remote.state().id, a_id);
            assert_eq!(a.remote.state().phase, VoicePhase::Active);
            host_audio.denied.store(true, Ordering::SeqCst);
            assert!(matches!(
                commands.join_local_voice(0).await,
                Err(Error::Assistance(AudioError::MicrophonePermission))
            ));
            assert_eq!(host_audio.opens.load(Ordering::SeqCst), 0);
            host_audio.denied.store(false, Ordering::SeqCst);
            let (first_join, second_join) =
                tokio::join!(commands.join_local_voice(0), commands.join_local_voice(0));
            first_join.unwrap();
            second_join.unwrap();
            assert_eq!(host_audio.opens.load(Ordering::SeqCst), 1);
            until(|| host_audio.played.load(Ordering::SeqCst) > 3).await;
            commands
                .control(0, HostControl::LeaveLocalVoice)
                .await
                .unwrap();
            commands.join_local_voice(0).await.unwrap();
            assert_eq!(host_audio.opens.load(Ordering::SeqCst), 2);
            b.host
                .set_permissions(vec![Permission::View])
                .await
                .unwrap();
            state(&b.remote, |state| {
                state.end_reason == Some(VoiceEnd::Revoked)
            })
            .await;
            for peer in [old, c, b, a] {
                peer.view.close(CloseReason::Normal).await.unwrap();
            }
            until(|| host_audio.live.load(Ordering::SeqCst) == 0).await;
            assert!(matches!(
                commands.join_local_voice(0).await,
                Err(Error::NoActiveGroupVoice)
            ));
        })
        .await;
}

#[tokio::test]
async fn local_voice_can_join_a_conference_that_never_invited_it() {
    LocalSet::new()
        .run_until(async {
            let (room, commands) = CollaborationHost::new();
            let running = room.clone();
            tokio::task::spawn_local(async move { running.run().await });
            let a = group_peer(&room, "a", None, false).await;
            a.remote.call().await.unwrap();
            state(&a.remote, |state| state.phase == VoicePhase::Active).await;
            assert_eq!(a.local.state().phase, VoicePhase::Idle);

            let host_audio = Arc::new(Audio::default());
            let b = group_peer(&room, "b", Some(host_audio.clone()), false).await;
            b.remote.call().await.unwrap();
            state(&b.remote, |state| state.phase == VoicePhase::Active).await;
            let mut roster = commands.changes();
            until(|| {
                roster.latest().iter().any(|desktop| {
                    desktop
                        .state
                        .participants
                        .iter()
                        .any(|person| person.display_name == "b" && person.in_voice)
                })
            })
            .await;
            assert_eq!(b.local.state().phase, VoicePhase::Idle);
            assert_eq!(host_audio.opens.load(Ordering::SeqCst), 0);
            commands.join_local_voice(0).await.unwrap();
            assert_eq!(host_audio.opens.load(Ordering::SeqCst), 1);
            until(|| host_audio.played.load(Ordering::SeqCst) > 3).await;
            for peer in [a, b] {
                peer.view.close(CloseReason::Normal).await.unwrap();
            }
            until(|| host_audio.live.load(Ordering::SeqCst) == 0).await;
        })
        .await;
}

#[tokio::test]
async fn consent_bidirectional_media_mute_hangup_and_revocation() {
    LocalSet::new().run_until(async {
        let mut pair = support::pair(Default::default()).await;
        authenticate(&mut pair, true).await;
        let (host, host_handle) = HostSession::new(pair.host, support::resources(Default::default(), 32, 32), Box::new(support::HostUi::default())).unwrap();
        let (viewer, viewer_handle, _) = ViewerSession::new(pair.viewer).unwrap();
        let host_audio = Arc::new(Audio::default());
        let viewer_audio = Arc::new(Audio::default());
        let (host, h_features) = host.with_features(FeatureOptions { voice: Some(Arc::new(Backend(host_audio.clone()))), audio: Arc::new(SystemAudio), ..Default::default() });
        let (viewer, v_features) = viewer.with_features(FeatureOptions { voice: Some(Arc::new(Backend(viewer_audio.clone()))), audio: Arc::new(SystemAudio), ..Default::default() });
        let host = tokio::task::spawn_local(host.run());
        let viewer = tokio::task::spawn_local(viewer.run());
        let h = h_features.voice().unwrap();
        let v = v_features.voice().unwrap();

        v.call().await.unwrap();
        let pending = state(&h, |state| state.phase == VoicePhase::Incoming).await;
        assert_eq!(host_audio.opens.load(Ordering::SeqCst) + viewer_audio.opens.load(Ordering::SeqCst), 0);
        assert!(h.answer(pending.id + 99).await.is_err());
        h.reject(pending.id).await.unwrap();
        state(&v, |state| state.end_reason == Some(VoiceEnd::PeerRejected)).await;
        assert_eq!(host_audio.opens.load(Ordering::SeqCst) + viewer_audio.opens.load(Ordering::SeqCst), 0);

        let (h_id, v_id) = connect(&h, &v).await;
        let mut audio_events = v_features.subscribe();
        v_features.set_audio_enabled(true).await.unwrap();
        system_audio_frame(&mut audio_events).await;
        until(|| host_audio.played.load(Ordering::Relaxed) > 2 && viewer_audio.played.load(Ordering::Relaxed) > 2).await;
        assert_eq!(host_audio.live.load(Ordering::SeqCst), 1);
        v.set_muted(v_id, true).await.unwrap();
        state(&h, |state| state.peer_muted).await;
        assert!(v.state().local_muted);
        let played = host_audio.played.load(Ordering::Relaxed);
        tokio::time::sleep(Duration::from_millis(125)).await;
        assert_eq!(host_audio.played.load(Ordering::Relaxed), played);
        v.set_muted(v_id, false).await.unwrap();
        state(&h, |state| !state.peer_muted).await;
        until(|| host_audio.played.load(Ordering::Relaxed) > played).await;
        h.hang_up(h_id).await.unwrap();
        state(&v, |state| state.end_reason == Some(VoiceEnd::PeerHungUp)).await;
        assert_eq!(host_audio.live.load(Ordering::SeqCst) + viewer_audio.live.load(Ordering::SeqCst), 0);

        let (_v_id, h_id) = connect(&v, &h).await;
        host_handle.set_permissions(vec![Permission::Chat, Permission::Audio]).await.unwrap();
        state(&h, |state| state.id == h_id && state.end_reason == Some(VoiceEnd::Revoked)).await;
        state(&v, |state| state.end_reason == Some(VoiceEnd::Revoked)).await;
        assert_eq!(host_audio.live.load(Ordering::SeqCst) + viewer_audio.live.load(Ordering::SeqCst), 0);
        assert!(matches!(v.call().await, Err(Error::PermissionDenied)));
        system_audio_frame(&mut v_features.subscribe()).await;
        let mut events = h_features.subscribe();
        v_features.send_chat("still connected").await.unwrap();
        assert!(matches!(events.recv().await.unwrap(), FeatureEvent::Chat(text) if text == "still connected"));
        v_features.set_audio_enabled(false).await.unwrap();

        host_handle.set_permissions(vec![Permission::Voice, Permission::Chat]).await.unwrap();
        until(|| v_features.permissions().contains(&Permission::Voice)).await;
        connect(&v, &h).await;
        // Abort the viewer driver and force an ungraceful transport close.
        viewer.abort();
        assert!(viewer.await.unwrap_err().is_cancelled());
        state(&h, |state| state.end_reason == Some(VoiceEnd::Disconnected)).await;
        state(&v, |state| state.end_reason == Some(VoiceEnd::Disconnected)).await;
        assert_eq!(host_audio.live.load(Ordering::SeqCst) + viewer_audio.live.load(Ordering::SeqCst), 0);
        let _ = host.await.unwrap();
        drop(viewer_handle);
    }).await;
}

#[tokio::test]
async fn missing_microphone_permission_and_early_media_cannot_open_devices() {
    LocalSet::new().run_until(async {
        let mut pair = support::pair(Default::default()).await;
        authenticate(&mut pair, true).await;
        let (attack, mut response) = pair.viewer.open_channel(ChannelKind::Voice).await.unwrap();
        let audio = Arc::new(Audio::default());
        let (host, _) = HostSession::new(pair.host, support::resources(Default::default(), 32, 32), Box::new(support::HostUi::default())).unwrap();
        let (host, features) = host.with_features(FeatureOptions { voice: Some(Arc::new(Backend(audio.clone()))), ..Default::default() });
        let (viewer, viewer_handle, _) = ViewerSession::new(pair.viewer).unwrap();
        let (viewer, v_features) = viewer.with_features(FeatureOptions { voice: Some(Arc::new(Backend(audio.clone()))), ..Default::default() });
        let host = tokio::task::spawn_local(host.run());
        let viewer = tokio::task::spawn_local(viewer.run());
        let h = features.voice().unwrap();
        let v = v_features.voice().unwrap();
        let packet = |action: VoiceAction| SessionMessage { payload: Some(Payload::VoiceSignal(VoiceSignal { action: action as i32, ..Default::default() })) };
        attack.send_wait(packet(VoiceAction::Invite)).await.unwrap();
        attack.send_wait(packet(VoiceAction::Ready)).await.unwrap();
        let result = response.recv().await.unwrap();
        assert!(matches!(result.payload, Some(Payload::VoiceSignal(value))
            if value.action == VoiceAction::HangUp as i32 && value.failure == VoiceFailure::Media as i32));
        assert_eq!(audio.opens.load(Ordering::SeqCst), 0);

        v.call().await.unwrap();
        let pending = state(&h, |state| state.phase == VoicePhase::Incoming).await;
        audio.denied.store(true, Ordering::SeqCst);
        assert!(matches!(h.answer(pending.id).await, Err(Error::Assistance(AudioError::MicrophonePermission))));
        state(&v, |state| state.end_reason == Some(VoiceEnd::PeerMicrophonePermissionDenied)).await;
        assert!(matches!(v.call().await, Err(Error::Assistance(AudioError::MicrophonePermission))));
        assert_eq!(audio.opens.load(Ordering::SeqCst), 0);

        viewer_handle.close(CloseReason::Normal).await.unwrap();
        viewer.await.unwrap().unwrap();
        host.await.unwrap().unwrap();
    }).await;
}

#[tokio::test]
async fn peer_without_voice_negotiates_legacy_permissions() {
    let mut pair = support::pair(Default::default()).await;
    authenticate(&mut pair, false).await;
}
