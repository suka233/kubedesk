#![cfg(all(feature = "runtime", feature = "screen", feature = "input"))]

#[path = "support/clipboard.rs"]
mod clipboard;
mod support;

use std::{
    sync::{Arc, Mutex},
    time::Duration,
};

use kd_input::{HidUsage, MouseButton};
use kd_proto::v1::{self as wire, Permission, session_message::Payload};
use kd_session::{
    Error, HostSession, ViewerSession,
    core::ChannelKind,
    runtime::{
        AnnotationHost, AnnotationPoint, AnnotationSender, AnnotationStyle, AnnotationSubscription,
        AnnotationTool, AnnotationUpdate, CollaborationHost, ControlMode, FeatureEvent,
        FeatureHandle, FeatureOptions, HostCollaborationHandle, HostControl, HostHandle,
        PresenceEventKind, PresencePoint, PresenceState, RegistryEncoderFactory,
        SessionCollaboration, SessionEvent, ViewerHandle, advertise_annotation,
        advertise_match_window, advertise_multi_display, advertise_virtual_display, host_hello,
        prefer_video_codec, viewer_hello,
    },
};
use kd_testkit::MemoryOptions;
use support::*;
use tokio::{
    sync::broadcast::error::TryRecvError,
    task::{JoinHandle, LocalSet},
    time,
};

struct Client {
    viewer: ViewerHandle,
    features: FeatureHandle,
    control: HostHandle,
    host: JoinHandle<kd_session::Result<kd_session::runtime::SessionEnd>>,
    driver: JoinHandle<kd_session::Result<kd_session::runtime::SessionEnd>>,
}

struct Lab {
    collaboration: CollaborationHost,
    host: HostCollaborationHandle,
    actions: Arc<Mutex<Vec<Action>>>,
    board: Option<AnnotationHost>,
}

impl Lab {
    fn new() -> Self {
        let (collaboration, host) = CollaborationHost::new();
        let runner = collaboration.clone();
        tokio::task::spawn_local(async move { runner.run().await });
        Self {
            collaboration,
            host,
            actions: Arc::new(Mutex::new(Vec::new())),
            board: None,
        }
    }

    fn with_board() -> Self {
        Self {
            board: Some(AnnotationHost::shared_only()),
            ..Self::new()
        }
    }

    async fn connect(
        &self,
        name: &str,
        grants: &[Permission],
        legacy: bool,
        host_options: FeatureOptions,
        viewer_options: FeatureOptions,
    ) -> Client {
        let mut pair = pair(MemoryOptions::default()).await;
        self.authenticate(&mut pair, name, grants, legacy).await;
        let (host, control) = self.host_session(pair.host, name, host_options);
        let host = tokio::task::spawn_local(host.run());
        let (driver, viewer, _) = ViewerSession::new(pair.viewer).unwrap();
        let (driver, features) = driver.with_features(viewer_options);
        let driver = tokio::task::spawn_local(driver.run());
        Client {
            host,
            viewer,
            driver,
            features,
            control,
        }
    }

    async fn authenticate(&self, pair: &mut Pair, name: &str, grants: &[Permission], legacy: bool) {
        let mut hello = viewer_hello(grants);
        hello.relative_mouse = !legacy && grants.contains(&Permission::Input);
        hello.participant_name = name.into();
        prefer_video_codec(&mut hello, wire::Codec::Vp9);
        let caps = hello.capabilities.as_mut().unwrap();
        caps.channels
            .retain(|kind| *kind != wire::ChannelKind::Cursor as i32);
        if legacy {
            caps.channels
                .retain(|kind| *kind != wire::ChannelKind::Presence as i32);
            caps.features
                .retain(|feature| *feature != wire::Feature::Collaboration as i32);
        }
        let policy = policy(true);
        policy.lock().unwrap().permissions = grants.to_vec();
        let host = HostUi::default();
        let viewer = ViewerUi::default();
        let mut host_caps = host_hello(&RegistryEncoderFactory);
        host_caps.relative_mouse = true;
        host_caps.platform = wire::Platform::Macos as i32;
        advertise_multi_display(&mut host_caps);
        advertise_virtual_display(&mut host_caps);
        advertise_match_window(&mut host_caps);
        if self.board.is_some() {
            advertise_annotation(&mut host_caps);
        }
        let (host, viewer) = tokio::join!(
            pair.host.authenticate_host(host_caps, policy, &host),
            pair.viewer
                .authenticate_viewer(hello, &viewer, &mut pair.viewer_cache),
        );
        assert_eq!(host.unwrap().permissions, grants);
        assert_eq!(viewer.unwrap().permissions, grants);
    }

    fn start_host(
        &self,
        secure: kd_session::runtime::SecureSession,
        name: &str,
        options: FeatureOptions,
    ) -> JoinHandle<kd_session::Result<kd_session::runtime::SessionEnd>> {
        tokio::task::spawn_local(self.host_session(secure, name, options).0.run())
    }

    fn host_session(
        &self,
        secure: kd_session::runtime::SecureSession,
        name: &str,
        mut options: FeatureOptions,
    ) -> (HostSession, HostHandle) {
        if self.board.is_some() {
            options.annotation = self.board.clone();
        }
        let (host, control) = HostSession::new(
            secure,
            resources(self.actions.clone(), 320, 180),
            Box::new(HostUi::default()),
        )
        .unwrap();
        let (host, _) = host
            .with_collaboration(self.collaboration.clone(), name.into())
            .with_features(options);
        (host, control)
    }
}

impl Client {
    fn presence(&self) -> SessionCollaboration {
        self.viewer.collaboration().unwrap()
    }

    async fn ready(&self, count: usize) -> Arc<PresenceState> {
        let mut changes = self.presence().changes();
        let mut state = changes.latest();
        while state.participants.len() < count {
            state = changes.changed().await.unwrap();
        }
        state
    }

    async fn mouse(&self, x: i32, y: i32) {
        self.viewer
            .send_input(Payload::MouseMove(wire::MouseMove {
                display_id: 1,
                x,
                y,
            }))
            .await
            .unwrap();
    }

    async fn click(&self) {
        for state in [wire::KeyState::Down, wire::KeyState::Up] {
            self.viewer
                .send_input(Payload::MouseButton(wire::MouseButton {
                    button: wire::MouseButtonKind::Left as i32,
                    state: state as i32,
                }))
                .await
                .unwrap();
        }
    }

    async fn close(self) {
        self.viewer.close(wire::CloseReason::Normal).await.unwrap();
        self.driver.await.unwrap().unwrap();
        self.host.await.unwrap().unwrap();
    }

    async fn drawing(&self) -> (AnnotationSender, u64) {
        let sender = self.features.annotation().unwrap();
        sender
            .status()
            .wait_for(|state| state.available)
            .await
            .unwrap();
        let id = self.viewer.wait_displays().await.unwrap().displays[0].id;
        (sender, id)
    }
}

async fn ink_until(
    updates: &mut AnnotationSubscription,
    matches: impl Fn(&AnnotationUpdate) -> bool,
) -> Arc<AnnotationUpdate> {
    time::timeout(Duration::from_secs(3), async {
        loop {
            let update = updates.recv().await.unwrap();
            if matches(&update) {
                return update;
            }
        }
    })
    .await
    .expect("shared ink did not arrive")
}

fn pen(rgba: u32, fade_after_ms: u32) -> AnnotationStyle {
    AnnotationStyle {
        tool: AnnotationTool::Pen,
        rgba,
        width_px: 5.0,
        fade_after_ms,
    }
}

#[tokio::test(start_paused = true)]
async fn a_disconnect_by_another_controller_keeps_its_reason_without_an_acknowledgement() {
    LocalSet::new()
        .run_until(async {
            let lab = Lab::new();
            let mut pair = pair(MemoryOptions::default()).await;
            let grants = [Permission::View, Permission::Input];
            lab.authenticate(&mut pair, "Workstation", &grants, false)
                .await;
            let ui = HostUi::default();
            let callbacks = ui.callbacks.clone();
            let (host, control) = HostSession::new(
                pair.host,
                resources(lab.actions.clone(), 320, 180),
                Box::new(ui),
            )
            .unwrap();
            let host = tokio::task::spawn_local(
                host.with_collaboration(lab.collaboration.clone(), "Workstation".into())
                    .run(),
            );
            // The viewer never runs, like one whose network is gone.
            control.disconnect_by("Phone".into()).await.unwrap();
            assert!(matches!(host.await.unwrap(), Err(Error::Timeout)));
            assert_eq!(
                *callbacks.end.lock().unwrap(),
                Some(kd_session::runtime::SessionEnd::DisconnectedBy(
                    "Phone".into()
                ))
            );
        })
        .await;
}

#[tokio::test]
async fn only_the_host_names_who_disconnected_a_session() {
    use kd_session::runtime::SessionEnd;

    let close = wire::SessionMessage {
        payload: Some(Payload::Close(wire::Close {
            reason: wire::CloseReason::DisconnectedByHost as i32,
            disconnected_by: Some("Phone".into()),
        })),
    };
    for from_host in [true, false] {
        let pair = pair(MemoryOptions::default()).await;
        let (sender, receiver, expected) = if from_host {
            let end = SessionEnd::DisconnectedBy("Phone".into());
            (pair.host, pair.viewer, end)
        } else {
            let end = SessionEnd::Closed(wire::CloseReason::DisconnectedByHost);
            (pair.viewer, pair.host, end)
        };
        sender
            .control_sender()
            .send_wait(close.clone())
            .await
            .unwrap();
        receiver.recv_control().await.unwrap();
        let mut ended = receiver.ended();
        let ended = ended.wait_for(|end| *end != SessionEnd::Open).await;
        assert_eq!(*ended.unwrap(), expected);
    }
}

#[tokio::test(start_paused = true)]
async fn shared_ink_preserves_authors_snapshots_fades_and_clear_authority() {
    LocalSet::new().run_until(async {
        let lab = Lab::with_board();
        let drawing = [Permission::View, Permission::Input, Permission::Annotation];
        let a = lab.connect("A", &drawing, false, Default::default(), Default::default()).await;
        let b = lab.connect("B", &drawing, false, Default::default(), Default::default()).await;
        let c = lab.connect("C", &[Permission::View], false, Default::default(), Default::default()).await;
        let a_id = a.ready(4).await.self_id.unwrap();
        let b_id = b.ready(4).await.self_id.unwrap();
        assert_ne!(a.presence().my_color_index(), b.presence().my_color_index());
        assert!(c.features.annotation().is_none());
        let c_view = c.features.annotation_reader().unwrap();
        let mut updates = c_view.subscribe();
        let (a_pen, a_display) = a.drawing().await;
        let (b_pen, b_display) = b.drawing().await;
        // The reply arrives after the spectator's initial snapshot and live feed are ready.
        let mut status = c.features.annotation_status().unwrap();
        time::timeout(Duration::from_secs(3), status.wait_for(|status| status.revision != 0))
            .await.unwrap().unwrap();
        c.features.clear_my_annotations().await.unwrap();
        let first = AnnotationPoint { x: 0.1, y: 0.2 };
        let second = AnnotationPoint { x: 0.8, y: 0.9 };
        let colors = [0x2345bcff, 0x5366baff];
        let (r1, r2) = tokio::join!(
            a_pen.start(a_display, pen(colors[0], 0), first),
            b_pen.start(b_display, pen(colors[1], 0), first),
        );
        r1.unwrap();
        r2.unwrap();
        let mut observed = std::collections::BTreeMap::new();
        for _ in 0..2 {
            let update = ink_until(&mut updates, |event| matches!(event, AnnotationUpdate::Start { .. })).await;
            if let AnnotationUpdate::Start { participant_id, stroke_id, style, .. } = &*update {
                observed.insert(*participant_id, (*stroke_id, style.rgba));
            }
        }
        assert_eq!(observed[&a_id].1, colors[0]);
        assert_eq!(observed[&b_id].1, colors[1]);
        assert_ne!(observed[&a_id].0, observed[&b_id].0);
        for (pen, participant) in [(&a_pen, a_id), (&b_pen, b_id)] {
            pen.points(vec![second]).await.unwrap();
            pen.end().await.unwrap();
            let id = observed[&participant].0;
            ink_until(&mut updates, |event| matches!(event, AnnotationUpdate::Points { stroke_id, participant_id, points } if *stroke_id == id && *participant_id == participant && *points == [second])).await;
            ink_until(&mut updates, |event| matches!(event, AnnotationUpdate::End { stroke_id, participant_id } if *stroke_id == id && *participant_id == participant)).await;
        }

        a_pen.start(a_display, pen(colors[0], 40), first).await.unwrap();
        a_pen.end().await.unwrap();
        ink_until(&mut updates, |event| matches!(event, AnnotationUpdate::End { stroke_id, participant_id } if *participant_id == a_id && *stroke_id != observed[&a_id].0)).await;
        time::advance(Duration::from_millis(500)).await;
        let d = lab.connect("D", &[Permission::View], false, Default::default(), Default::default()).await;
        let d_view = d.features.annotation_reader().unwrap();
        let mut d_updates = d_view.subscribe();
        let snapshot = ink_until(&mut d_updates, |event| matches!(event, AnnotationUpdate::Snapshot { strokes } if strokes.len() == 2)).await;
        if let AnnotationUpdate::Snapshot { strokes } = &*snapshot {
            assert!(strokes.iter().all(|stroke| stroke.style.fade_after_ms == 0));
            assert_eq!(strokes.iter().map(|stroke| stroke.participant_id).collect::<std::collections::BTreeSet<_>>(), [a_id, b_id].into());
        }

        a.presence().request_control().await.unwrap();
        assert!(matches!(b_pen.clear().await, Err(Error::ControlRequired)));
        assert_eq!(c_view.snapshot().len(), 2);
        b_pen.clear_mine().await.unwrap();
        ink_until(&mut updates, |event| matches!(event, AnnotationUpdate::Clear { participant_id, all: false } if *participant_id == b_id)).await;
        assert_eq!(c_view.snapshot().iter().map(|stroke| stroke.participant_id).collect::<Vec<_>>(), [a_id]);
        c.features.clear_my_annotations().await.unwrap();
        assert_eq!(c_view.snapshot().len(), 1);

        a_pen.clear().await.unwrap();
        for receiver in [&mut updates, &mut d_updates] {
            ink_until(receiver, |event| matches!(event, AnnotationUpdate::Clear { participant_id, all: true } if *participant_id == a_id)).await;
        }
        assert!(c_view.snapshot().is_empty() && d_view.snapshot().is_empty());

        a_pen.start(a_display, pen(colors[0], 0), first).await.unwrap();
        ink_until(&mut updates, |event| matches!(event, AnnotationUpdate::Start { .. })).await;
        lab.board.as_ref().unwrap().clear().unwrap();
        ink_until(&mut updates, |event| matches!(event, AnnotationUpdate::Clear { participant_id: 0, all: true })).await;
        assert!(c_view.snapshot().is_empty());
        for client in [a, b, c, d] {
            client.close().await;
        }
    }).await;
}

#[tokio::test(start_paused = true)]
async fn chat_routes_live_messages_only_and_limits_each_sender() {
    LocalSet::new().run_until(async {
        let lab = Lab::new();
        let grants = [Permission::View, Permission::Chat];
        let a = lab.connect("A", &grants, false, Default::default(), Default::default()).await;
        let b = lab.connect("B", &grants, false, Default::default(), Default::default()).await;
        let c = lab.connect("C", &grants, false, Default::default(), Default::default()).await;
        let no_chat = lab.connect("No chat", &[Permission::View], false, Default::default(), Default::default()).await;
        let chat = |client: &Client| client.features.group_chat().unwrap();
        let host_chat = lab.host.group_chat();
        let mut local = host_chat.messages();
        let chatters = [chat(&a), chat(&b), chat(&c)];
        let mut deliveries = chatters.iter().map(|chat| chat.messages()).collect::<Vec<_>>();
        let mut denied = chat(&no_chat).messages();
        for chat in &chatters {
            assert_eq!(chat.state().wait_for(|state| state.is_some()).await.unwrap().unwrap().after_sequence, 0);
        }
        assert!(matches!(chat(&no_chat).send("denied").await, Err(Error::PermissionDenied)));
        for (chat, text) in chatters.iter().zip(["from A", "from B", "from C"]) {
            chat.send(text).await.unwrap();
        }
        host_chat.send(0, "host").unwrap();
        let people = &a.ready(5).await.participants;
        for (i, name) in ["A", "B", "C", "Local"].into_iter().enumerate() {
            let author = people.iter().find(|person| person.display_name == name).unwrap();
            for messages in &mut deliveries {
                let message = messages.recv().await.unwrap();
                assert_eq!(message.sequence, i as u64 + 1);
                assert_eq!(message.sender.as_ref(), Some(author));
                assert!(message.sent_at_ms != 0);
            }
            assert_eq!(local.recv().await.unwrap().message.sender.as_ref(), Some(author));
        }
        assert_eq!(denied.try_recv().unwrap_err(), TryRecvError::Empty);

        let d = lab.connect("D", &grants, false, Default::default(), Default::default()).await;
        let d_chat = chat(&d);
        let mut d_messages = d_chat.messages();
        let boundary = d_chat.state().wait_for(|state| state.is_some()).await.unwrap().unwrap();
        assert_eq!(boundary.after_sequence, 4);
        assert!(boundary.at_ms > 0);
        assert_eq!(d_messages.try_recv().unwrap_err(), TryRecvError::Empty);
        let old = lab.connect("Legacy", &grants, true, Default::default(), Default::default()).await;
        assert!(old.features.group_chat().is_none());
        let mut old_messages = old.features.subscribe();
        let a_chat = &chatters[0];
        a_chat.send("modern").await.unwrap();
        assert!(matches!(old_messages.recv().await.unwrap(), FeatureEvent::Chat(text) if text == "A：modern"));
        assert_eq!(d_messages.recv().await.unwrap().text, "modern");
        old.features.send_chat("legacy").await.unwrap();
        let message = d_messages.recv().await.unwrap();
        assert_eq!(message.sender.as_ref().unwrap().display_name, "Legacy");
        assert_eq!(message.text, "legacy");

        time::advance(Duration::from_secs(1)).await;
        for index in 0..5 {
            a_chat.send(format!("burst {index}")).await.unwrap();
        }
        assert!(matches!(a_chat.send("dropped").await, Err(Error::RateLimited)));
        chatters[1].send("B still chats").await.unwrap();
        for index in 0..5 {
            assert_eq!(d_messages.recv().await.unwrap().text, format!("burst {index}"));
        }
        assert_eq!(d_messages.recv().await.unwrap().text, "B still chats");
        time::advance(Duration::from_secs(1)).await;
        let max = "é".repeat(kd_proto::MAX_CHAT_TEXT_BYTES / 2);
        a_chat.send(max.clone()).await.unwrap();
        assert_eq!(d_messages.recv().await.unwrap().text, max);
        assert!(matches!(a_chat.send(max + "a").await, Err(Error::Protocol(_))));

        d.control.set_permissions(vec![Permission::View]).await.unwrap();
        d_chat.state().wait_for(|state| state.is_none()).await.unwrap();
        host_chat.send(0, "private while D's grant is off").unwrap();
        d.control.set_permissions(grants.to_vec()).await.unwrap();
        d_chat.state().wait_for(|state| state.is_some()).await.unwrap();
        host_chat.send(0, "a new message after D regains chat").unwrap();
        assert_eq!(d_messages.recv().await.unwrap().text, "a new message after D regains chat");
        for client in [a, b, c, d, no_chat, old] {
            client.close().await;
        }
    }).await;
}

#[tokio::test(start_paused = true)]
async fn spectator_motion_does_not_fill_the_host_session_events() {
    LocalSet::new()
        .run_until(async {
            let lab = Lab::new();
            let grants = [Permission::View, Permission::Input];
            let a = lab
                .connect("A", &grants, false, Default::default(), Default::default())
                .await;
            a.ready(2).await;
            a.presence().request_control().await.unwrap();
            a.presence().set_locked(true).await.unwrap();

            let mut b = pair(MemoryOptions::default()).await;
            lab.authenticate(&mut b, "B", &grants, false).await;
            let mut host_events = b.host.subscribe();
            let host = lab.start_host(b.host, "B", Default::default());
            let state = a.ready(3).await;
            assert_eq!(state.mode(), ControlMode::Locked);
            assert_eq!(state.holder_id, state.self_id);
            let mut signals = a.presence().signals();

            // Send on the wire so the viewer's mouse-move coalescing cannot shorten the burst.
            let (input, _response) = b.viewer.open_channel(ChannelKind::Input).await.unwrap();
            for x in 0..200 {
                input
                    .send_wait(wire::SessionMessage {
                        payload: Some(Payload::MouseMove(wire::MouseMove {
                            display_id: 1,
                            x,
                            y: 40,
                        })),
                    })
                    .await
                    .unwrap();
            }
            // The signal in response to the following click proves the host handled the burst.
            input
                .send_wait(wire::SessionMessage {
                    payload: Some(Payload::MouseButton(wire::MouseButton {
                        button: wire::MouseButtonKind::Left as i32,
                        state: wire::KeyState::Down as i32,
                    })),
                })
                .await
                .unwrap();
            let signal = time::timeout(Duration::from_secs(3), signals.recv())
                .await
                .unwrap()
                .unwrap();
            assert!((signal.point.unwrap().x - 199.0 / 319.0).abs() < 0.001);

            loop {
                match host_events.try_recv() {
                    Ok(event) => assert!(!matches!(event, SessionEvent::InputRejected)),
                    Err(TryRecvError::Empty) => break,
                    Err(error) => panic!("could not read host session events: {error}"),
                }
            }
            b.viewer.close(wire::CloseReason::Normal).await.unwrap();
            host.await.unwrap().unwrap();
            a.close().await;
        })
        .await;
}

#[tokio::test(start_paused = true)]
async fn physical_activity_pauses_remote_input_until_the_last_event_is_idle() {
    LocalSet::new()
        .run_until(async {
            let lab = Lab::new();
            let (activity, physical) = tokio::sync::watch::channel(None);
            lab.collaboration.set_local_activity(0, physical);
            let grants = [Permission::View, Permission::Input];
            let a = lab
                .connect("A", &grants, false, Default::default(), Default::default())
                .await;
            let b = lab
                .connect("B", &grants, false, Default::default(), Default::default())
                .await;
            let a_id = a.ready(3).await.self_id.unwrap();
            let b_id = b.ready(3).await.self_id.unwrap();
            a.presence().request_control().await.unwrap();
            a.presence().set_locked(true).await.unwrap();
            a.viewer
                .send_input(Payload::MouseButton(wire::MouseButton {
                    button: wire::MouseButtonKind::Left as i32,
                    state: wire::KeyState::Down as i32,
                }))
                .await
                .unwrap();
            wait_for(|| {
                lab.actions
                    .lock()
                    .unwrap()
                    .contains(&Action::Button(MouseButton::Left, true))
            })
            .await;

            activity.send_replace(Some(time::Instant::now()));
            wait_for(|| lab.host.changes().latest()[0].state.mode() == ControlMode::Local).await;
            assert_eq!(lab.host.changes().latest()[0].state.holder_id, Some(0));
            assert_eq!(lab.actions.lock().unwrap().last(), Some(&Action::Release));
            let mut notices = b.presence().events();
            let mut signals = a.presence().signals();
            b.mouse(24, 30).await;
            let before = lab.actions.lock().unwrap().len();
            b.click().await;
            assert_eq!(signals.recv().await.unwrap().participant_id, b_id);
            let notice = notices.recv().await.unwrap();
            assert_eq!(notice.kind(), PresenceEventKind::Blocked);
            assert_eq!(notice.participant.unwrap().id, 0);
            assert_eq!(lab.actions.lock().unwrap().len(), before);

            time::advance(Duration::from_secs(1)).await;
            let last_event = time::Instant::now();
            activity.send_replace(Some(last_event));
            time::sleep_until(last_event + Duration::from_millis(1499)).await;
            b.click().await;
            assert_eq!(signals.recv().await.unwrap().participant_id, b_id);
            assert_eq!(
                lab.host.changes().latest()[0].state.mode(),
                ControlMode::Local
            );

            time::sleep_until(last_event + Duration::from_millis(1520)).await;
            wait_for(|| lab.host.changes().latest()[0].state.mode() == ControlMode::Locked).await;
            assert_eq!(lab.host.changes().latest()[0].state.holder_id, Some(a_id));
            a.mouse(33, 44).await;
            wait_for(|| {
                lab.actions
                    .lock()
                    .unwrap()
                    .contains(&Action::Move(1, 33.0, 44.0))
            })
            .await;
            b.close().await;
            a.close().await;
        })
        .await;
}

#[cfg(any(target_os = "macos", target_os = "windows", target_os = "linux"))]
#[tokio::test(start_paused = true)]
async fn game_click_takes_control_without_replaying_the_spectator_pointer() {
    LocalSet::new()
        .run_until(async {
            let lab = Lab::new();
            let grants = [Permission::View, Permission::Input];
            let holder = lab
                .connect(
                    "Holder",
                    &grants,
                    false,
                    Default::default(),
                    Default::default(),
                )
                .await;
            holder.ready(2).await;
            holder.mouse(10, 11).await;
            wait_for(|| {
                lab.actions
                    .lock()
                    .unwrap()
                    .contains(&Action::Move(1, 10.0, 11.0))
            })
            .await;
            let spectator = lab
                .connect(
                    "Spectator",
                    &grants,
                    false,
                    Default::default(),
                    Default::default(),
                )
                .await;
            let spectator_id = spectator.ready(3).await.self_id.unwrap();
            let mut pointers = holder.presence().pointers();
            spectator.mouse(125, 134).await;
            assert_eq!(pointers.recv().await.unwrap().participant_id, spectator_id);
            assert!(spectator.viewer.game_mode().relative_mouse_supported);
            spectator.viewer.wait_displays().await.unwrap();
            spectator.viewer.set_game_mode(true, 120).await.unwrap();
            time::advance(Duration::from_millis(1501)).await;

            spectator.click().await;
            wait_for(|| {
                lab.actions
                    .lock()
                    .unwrap()
                    .contains(&Action::Button(MouseButton::Left, false))
            })
            .await;
            let actions = lab.actions.lock().unwrap().clone();
            assert!(
                actions.windows(2).any(|events| events
                    == [Action::SyncPointer, Action::Button(MouseButton::Left, true),])
            );
            assert!(
                !actions.contains(&Action::Move(1, 125.0, 134.0)),
                "{actions:?}"
            );
            assert_eq!(
                lab.host.changes().latest()[0].state.holder_id,
                Some(spectator_id)
            );
            spectator.close().await;
            holder.close().await;
        })
        .await;
}

#[tokio::test(start_paused = true)]
async fn input_handoff_old_controller_viewer_pointers_and_host_transfer_share_one_arbiter() {
    LocalSet::new()
        .run_until(async {
            let lab = Lab::new();
            let grants = [Permission::View, Permission::Input];
            let a = lab
                .connect("A", &grants, false, Default::default(), Default::default())
                .await;
            let a_id = a.ready(2).await.self_id.unwrap();
            a.mouse(10, 11).await;
            wait_for(|| {
                lab.actions
                    .lock()
                    .unwrap()
                    .contains(&Action::Move(1, 10.0, 11.0))
            })
            .await;

            let b = lab
                .connect("B", &grants, false, Default::default(), Default::default())
                .await;
            let c = lab
                .connect(
                    "C",
                    &[Permission::View],
                    false,
                    Default::default(),
                    Default::default(),
                )
                .await;
            let b_id = b.ready(4).await.self_id.unwrap();
            let c_id = c.ready(4).await.self_id.unwrap();
            let mut a_pointer = a.presence().pointers();
            let mut c_pointer = c.presence().pointers();
            let mut a_signal = a.presence().signals();
            let mut b_signal = b.presence().signals();
            let mut c_signal = c.presence().signals();
            let mut b_notice = b.presence().events();
            let mut a_notice = a.presence().events();
            let shift = wire::KeyEvent {
                usage_code: HidUsage::keyboard(0xe1).0,
                mode: wire::KeyMode::Mapped as i32,
                state: wire::KeyState::Down as i32,
                ..Default::default()
            };
            a.viewer.send_input(Payload::KeyEvent(shift)).await.unwrap();
            wait_for(|| {
                lab.actions
                    .lock()
                    .unwrap()
                    .contains(&Action::Key(HidUsage::keyboard(0xe1), true))
            })
            .await;
            let held_at = time::Instant::now();
            b.mouse(125, 134).await;
            for pointer in [&mut a_pointer, &mut c_pointer] {
                let value = pointer.recv().await.unwrap();
                assert_eq!(value.participant_id, b_id);
                assert!((value.point.unwrap().x - 125.0 / 319.0).abs() < 0.001);
            }
            assert!(
                !lab.actions
                    .lock()
                    .unwrap()
                    .contains(&Action::Move(1, 125.0, 134.0))
            );
            c.presence()
                .move_pointer(PresencePoint {
                    display_id: 1,
                    x: 0.5,
                    y: 0.5,
                })
                .unwrap();
            assert_eq!(a_pointer.recv().await.unwrap().participant_id, c_id);
            c.presence().hide_pointer().await.unwrap();
            assert!(a_pointer.recv().await.unwrap().point.is_none());
            assert!(matches!(
                c.presence().request_control().await,
                Err(Error::PermissionDenied)
            ));

            b.click().await;
            for signals in [&mut a_signal, &mut b_signal, &mut c_signal] {
                assert_eq!(signals.recv().await.unwrap().participant_id, b_id);
            }
            let blocked = b_notice.recv().await.unwrap();
            assert_eq!(blocked.kind(), PresenceEventKind::Blocked);
            assert_eq!(blocked.participant.unwrap().id, a_id);
            assert!(matches!(
                b.viewer.add_virtual_display(640, 480).await,
                Err(Error::ControlRequired)
            ));
            assert!(matches!(
                b.viewer
                    .start_match_window(wire::MatchWindowSize {
                        width: 640,
                        height: 480,
                        max_width: 1920,
                        max_height: 1080,
                        hi_dpi: false,
                    })
                    .await,
                Err(Error::ControlRequired)
            ));
            assert!(
                !lab.actions
                    .lock()
                    .unwrap()
                    .contains(&Action::Button(MouseButton::Left, true))
            );
            time::sleep_until(held_at + Duration::from_millis(1501)).await;
            let before = lab.actions.lock().unwrap().len();
            b.click().await;
            wait_for(|| lab.actions.lock().unwrap().len() >= before + 4).await;
            assert_eq!(
                &lab.actions.lock().unwrap()[before..before + 4],
                &[
                    Action::Release,
                    Action::Move(1, 125.0, 134.0),
                    Action::Button(MouseButton::Left, true),
                    Action::Button(MouseButton::Left, false),
                ]
            );
            b.presence().set_locked(true).await.unwrap();
            let legacy = lab
                .connect(
                    "Legacy",
                    &grants,
                    true,
                    Default::default(),
                    Default::default(),
                )
                .await;
            assert!(legacy.viewer.collaboration().is_none());
            let legacy_state = b.ready(5).await;
            let legacy_id = legacy_state
                .participants
                .iter()
                .find(|p| p.display_name == "Legacy")
                .unwrap()
                .id;
            let before = lab.actions.lock().unwrap().len();
            legacy.mouse(225, 145).await;
            legacy.click().await;
            assert_eq!(a_signal.recv().await.unwrap().participant_id, legacy_id);
            assert_eq!(lab.actions.lock().unwrap().len(), before);
            a.presence().request_control().await.unwrap();
            b.presence().answer(a_id, false).await.unwrap();
            while a_notice.recv().await.unwrap().kind() != PresenceEventKind::RequestRejected {}
            a.presence().request_control().await.unwrap();
            b.presence().answer(a_id, true).await.unwrap();
            lab.host.control(0, HostControl::Reclaim).await.unwrap();
            assert_eq!(
                lab.host.changes().latest()[0].state.mode(),
                ControlMode::Local
            );
            lab.host
                .control(0, HostControl::Transfer(b_id))
                .await
                .unwrap();
            time::advance(Duration::from_millis(1520)).await;
            wait_for(|| lab.host.changes().latest()[0].state.mode() == ControlMode::Automatic)
                .await;
            assert_eq!(lab.host.changes().latest()[0].state.holder_id, Some(b_id));
            b.presence().set_locked(true).await.unwrap();
            b.close().await;
            assert_eq!(
                lab.host.changes().latest()[0].state.mode(),
                ControlMode::Idle
            );
            legacy.close().await;
            c.close().await;
            a.close().await;
        })
        .await;
}

#[cfg(all(feature = "clipboard", feature = "assist"))]
#[tokio::test(start_paused = true)]
async fn clipboard_follows_recent_holder_and_power_confirmation_rechecks_the_room() {
    use kd_assist::system::PowerAction;
    use kd_clipboard::ClipboardContent;
    use kd_session::runtime::SystemBackend;

    #[derive(Default)]
    struct Power(Mutex<Vec<PowerAction>>);
    impl SystemBackend for Power {
        fn power(&self, action: PowerAction) -> kd_assist::Result<()> {
            self.0.lock().unwrap().push(action);
            Ok(())
        }
        fn macs(&self) -> kd_assist::Result<Vec<[u8; 6]>> {
            Ok(Vec::new())
        }
        fn privacy(&self, _: bool) -> kd_assist::Result<Box<dyn kd_assist::system::PrivacyGuard>> {
            Err(kd_assist::Error::Unsupported("privacy"))
        }
    }

    LocalSet::new()
        .run_until(async {
            let lab = Lab::new();
            let host_clip = Arc::new(clipboard::FakeClipboard::default());
            let a_clip = Arc::new(clipboard::FakeClipboard::default());
            let b_clip = Arc::new(clipboard::FakeClipboard::default());
            let power = Arc::new(Power::default());
            let host = || FeatureOptions {
                clipboard: Some(host_clip.clone()),
                system: power.clone(),
                ..Default::default()
            };
            let grants = [
                Permission::View,
                Permission::Input,
                Permission::ClipboardRead,
                Permission::ClipboardWrite,
                Permission::Restart,
            ];
            let a = lab
                .connect(
                    "A",
                    &grants,
                    false,
                    host(),
                    FeatureOptions {
                        clipboard: Some(a_clip.clone()),
                        ..Default::default()
                    },
                )
                .await;
            let b = lab
                .connect(
                    "B",
                    &grants,
                    false,
                    host(),
                    FeatureOptions {
                        clipboard: Some(b_clip.clone()),
                        ..Default::default()
                    },
                )
                .await;
            a.ready(3).await;
            b.ready(3).await;
            a.presence().request_control().await.unwrap();
            a.features.set_clipboard_enabled(true).await.unwrap();
            b.features.set_clipboard_enabled(true).await.unwrap();
            wait_for(|| host_clip.watchers.load(std::sync::atomic::Ordering::SeqCst) == 2).await;
            let text = |text: &str| vec![ClipboardContent::Text(text.into())];
            host_clip.external(text("to the operator"), None);
            wait_for(|| a_clip.contents() == text("to the operator")).await;
            assert!(b_clip.contents().is_empty());
            a.presence().give_back().await.unwrap();
            a_clip.external(text("from the recent operator"), None);
            b_clip.external(text("from the spectator"), None);
            wait_for(|| host_clip.contents() == text("from the recent operator")).await;
            for action in [PowerAction::Lock, PowerAction::Logout, PowerAction::Restart] {
                assert!(matches!(
                    b.features.power(action).await,
                    Err(Error::ControlRequired)
                ));
            }
            b.presence().request_control().await.unwrap();
            assert_eq!(
                b.features.power_impact(PowerAction::Restart).await.unwrap(),
                1
            );
            let c = lab
                .connect("C", &[Permission::View], false, host(), Default::default())
                .await;
            b.ready(4).await;
            assert!(matches!(
                b.features.confirmed_power(PowerAction::Restart, 1).await,
                Err(Error::ConfirmationChanged)
            ));
            assert!(power.0.lock().unwrap().is_empty());
            let mut notice = c.presence().events();
            b.features
                .confirmed_power(PowerAction::Restart, 2)
                .await
                .unwrap();
            assert_eq!(
                notice.recv().await.unwrap().shared_action(),
                wire::SharedAction::Restart
            );
            assert_eq!(&*power.0.lock().unwrap(), &[PowerAction::Restart]);
            c.close().await;
            b.close().await;
            a.close().await;
        })
        .await;
}

#[cfg(feature = "agent")]
#[tokio::test(start_paused = true)]
async fn a_human_press_follows_a_running_agent_without_waiting_for_idle() {
    LocalSet::new()
        .run_until(async {
            let lab = Lab::new();
            let mut agent = pair(MemoryOptions::default()).await;
            lab.authenticate(
                &mut agent,
                "Agent",
                &[Permission::View, Permission::Input, Permission::Agent],
                false,
            )
            .await;
            let (driver, _) = HostSession::new(
                agent.host,
                resources(lab.actions.clone(), 320, 180),
                Box::new(HostUi::default()),
            )
            .unwrap();
            let (driver, coordinates) = driver
                .with_collaboration(lab.collaboration.clone(), "Agent".into())
                .with_agent_collaboration(Some(0));
            let host = tokio::task::spawn_local(driver.run());
            let human = lab
                .connect(
                    "Human",
                    &[Permission::View, Permission::Input],
                    false,
                    Default::default(),
                    Default::default(),
                )
                .await;
            let state = human.ready(3).await;
            let human_id = state.self_id.unwrap();
            let agent_id = state
                .participants
                .iter()
                .find(|participant| participant.kind() == wire::ParticipantKind::Agent)
                .unwrap()
                .id;
            let busy_since = time::Instant::now();
            let operation = coordinates.coordinate_input(0).unwrap();
            human.mouse(40, 60).await;
            human.click().await;
            time::advance(Duration::from_millis(100)).await;
            assert_eq!(
                lab.host.changes().latest()[0].state.holder_id,
                Some(agent_id)
            );
            assert!(
                !lab.actions
                    .lock()
                    .unwrap()
                    .contains(&Action::Button(MouseButton::Left, true))
            );
            drop(operation);
            wait_for(|| {
                lab.actions
                    .lock()
                    .unwrap()
                    .contains(&Action::Button(MouseButton::Left, true))
            })
            .await;
            assert!(time::Instant::now().duration_since(busy_since) < Duration::from_millis(1500));
            assert_eq!(
                lab.host.changes().latest()[0].state.holder_id,
                Some(human_id)
            );
            assert!(matches!(
                coordinates.coordinate_input(0),
                Err(Error::ControlRequired)
            ));
            human.close().await;
            agent.viewer.close(wire::CloseReason::Normal).await.unwrap();
            host.await.unwrap().unwrap();
        })
        .await;
}

#[tokio::test]
async fn an_unwritable_presence_stream_does_not_stop_heartbeat_or_video() {
    verify_unwritable_stream(ChannelKind::Presence).await;
}

#[tokio::test]
async fn slow_shared_ink_and_chat_receivers_do_not_stop_heartbeat_or_video() {
    verify_unwritable_stream(ChannelKind::Annotation).await;
    verify_unwritable_stream(ChannelKind::Chat).await;
}

#[tokio::test]
async fn a_blocked_encoder_cannot_stop_another_viewer_of_the_same_display() {
    use kd_codec::{CodecKind, EncodedPacket, EncoderConfig, RawFrame, VideoEncoder};
    use kd_session::runtime::EncoderFactory;
    use std::{cell::RefCell, sync::mpsc};
    use tokio::sync::Notify;

    struct Gate {
        entered: Arc<Notify>,
        receive: mpsc::Receiver<()>,
    }
    struct Factory(RefCell<Option<Gate>>);
    impl EncoderFactory for Factory {
        fn available(&self) -> &[CodecKind] {
            &[CodecKind::Vp9]
        }
        fn create(
            &self,
            kind: CodecKind,
            config: EncoderConfig,
        ) -> kd_codec::Result<Box<dyn VideoEncoder>> {
            Ok(Box::new(Encoder {
                codec: RegistryEncoderFactory.create(kind, config)?,
                gate: self.0.borrow_mut().take(),
            }))
        }
    }
    struct Encoder {
        codec: Box<dyn VideoEncoder>,
        gate: Option<Gate>,
    }
    impl VideoEncoder for Encoder {
        fn encode(
            &mut self,
            frame: &RawFrame<'_>,
            force_keyframe: bool,
        ) -> kd_codec::Result<Vec<EncodedPacket>> {
            if let Some(gate) = self.gate.take() {
                gate.entered.notify_one();
                assert!(gate.receive.recv_timeout(Duration::from_secs(5)).is_ok());
            }
            self.codec.encode(frame, force_keyframe)
        }
        fn set_bitrate(&mut self, rate: u32) -> kd_codec::Result<()> {
            self.codec.set_bitrate(rate)
        }
        fn set_framerate(&mut self, rate: u32) -> kd_codec::Result<()> {
            self.codec.set_framerate(rate)
        }
        fn request_keyframe(&mut self) {
            self.codec.request_keyframe()
        }
    }

    LocalSet::new()
        .run_until(async {
            let lab = Lab::new();
            let grants = [Permission::View, Permission::Input];
            let mut slow = pair(MemoryOptions::default()).await;
            lab.authenticate(&mut slow, "Slow viewer", &grants, false)
                .await;
            let entered = Arc::new(Notify::new());
            let (release, receive) = mpsc::channel();
            let mut slow_resources = resources(lab.actions.clone(), 320, 180);
            slow_resources.encoders = Box::new(Factory(RefCell::new(Some(Gate {
                entered: entered.clone(),
                receive,
            }))));
            let (host, _) =
                HostSession::new(slow.host, slow_resources, Box::new(HostUi::default())).unwrap();
            let host = tokio::task::spawn_local(
                host.with_collaboration(lab.collaboration.clone(), "slow".into())
                    .run(),
            );
            let (driver, slow, _) = ViewerSession::new(slow.viewer).unwrap();
            let runner = tokio::task::spawn_local(driver.run());
            let display = slow.wait_displays().await.unwrap().displays[0].id;
            slow.select_display(display).await.unwrap();
            time::timeout(Duration::from_secs(3), entered.notified())
                .await
                .unwrap();

            let fast = lab
                .connect(
                    "Fast viewer",
                    &grants,
                    false,
                    Default::default(),
                    Default::default(),
                )
                .await;
            let ready = fast.ready(3).await;
            assert_eq!(ready.participants.len(), 3);
            fast.viewer.select_display(display).await.unwrap();
            let mut fast_frames = fast.viewer.frames_for_display(display);
            let mut slow_frames = slow.frames_for_display(display);
            time::timeout(Duration::from_secs(3), async {
                slow.collaboration()
                    .unwrap()
                    .request_control()
                    .await
                    .unwrap();
                for _ in 0..6 {
                    fast_frames.recv().await.unwrap();
                }
            })
            .await
            .expect("one blocked encoder must leave both control and other video responsive");
            assert!(slow_frames.latest().is_none());
            release.send(()).unwrap();
            time::timeout(Duration::from_secs(3), slow_frames.recv())
                .await
                .unwrap()
                .unwrap();
            slow.close(wire::CloseReason::Normal).await.unwrap();
            runner.await.unwrap().unwrap();
            host.await.unwrap().unwrap();
            fast.close().await;
        })
        .await;
}

async fn verify_unwritable_stream(channel: ChannelKind) {
    use async_trait::async_trait;
    use bytes::Bytes;
    use kd_transport::{BoxRecvStream, BoxSendStream, Link, LinkMetrics};
    use std::{
        pin::Pin,
        sync::atomic::{AtomicBool, Ordering},
        task::{Context, Poll},
    };
    use tokio::{io::AsyncWrite, sync::Notify};

    #[derive(Default)]
    struct Gate {
        armed: AtomicBool,
        waiting: Notify,
    }
    struct Stall(BoxSendStream, Arc<Gate>);
    impl AsyncWrite for Stall {
        fn poll_write(
            self: Pin<&mut Self>,
            _: &mut Context<'_>,
            _: &[u8],
        ) -> Poll<std::io::Result<usize>> {
            self.1.waiting.notify_one();
            Poll::Pending
        }
        fn poll_flush(mut self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<std::io::Result<()>> {
            Pin::new(&mut self.0).poll_flush(cx)
        }
        fn poll_shutdown(
            mut self: Pin<&mut Self>,
            cx: &mut Context<'_>,
        ) -> Poll<std::io::Result<()>> {
            Pin::new(&mut self.0).poll_shutdown(cx)
        }
    }
    struct SlowLink(Box<dyn Link>, Arc<Gate>);
    #[async_trait]
    impl Link for SlowLink {
        async fn open_stream(&self) -> kd_transport::Result<(BoxSendStream, BoxRecvStream)> {
            self.0.open_stream().await
        }
        async fn accept_stream(&self) -> kd_transport::Result<(BoxSendStream, BoxRecvStream)> {
            let (write, read) = self.0.accept_stream().await?;
            if self.1.armed.swap(false, Ordering::AcqRel) {
                return Ok((Box::new(Stall(write, self.1.clone())), read));
            }
            Ok((write, read))
        }
        fn max_datagram_size(&self) -> Option<usize> {
            self.0.max_datagram_size()
        }
        async fn send_datagram(&self, bytes: Bytes) -> kd_transport::Result<()> {
            self.0.send_datagram(bytes).await
        }
        async fn recv_datagram(&self) -> kd_transport::Result<Bytes> {
            self.0.recv_datagram().await
        }
        fn metrics(&self) -> LinkMetrics {
            self.0.metrics()
        }
        fn close(&self, reason: &str) {
            self.0.close(reason);
        }
        async fn closed(&self) {
            self.0.closed().await;
        }
    }

    LocalSet::new()
        .run_until(async {
            let lab = if channel == ChannelKind::Annotation { Lab::with_board() } else { Lab::new() };
            let gate = Arc::new(Gate::default());
            let (raw, host) = kd_testkit::memory_link_pair(MemoryOptions::default()).unwrap();
            let mut pair = pair_on(
                raw,
                Box::new(SlowLink(host, gate.clone())),
                &mut Default::default(),
            )
            .await;
            lab.authenticate(&mut pair, "Slow viewer", &[Permission::View, Permission::Chat], false)
                .await;
            gate.armed.store(true, Ordering::Release);
            let host = lab.start_host(pair.host, "Slow viewer", Default::default());
            let raw = pair.viewer;
            let ctrl = raw.control_sender();
            let wrap = |payload| wire::SessionMessage {
                payload: Some(payload),
            };
            let (_feature_tx, _feature_rx) = raw.open_channel(channel).await.unwrap();
            time::timeout(Duration::from_secs(3), gate.waiting.notified())
                .await
                .unwrap();

            let mut grants = vec![Permission::View, Permission::Input, Permission::Chat];
            if channel == ChannelKind::Annotation {
                grants.push(Permission::Annotation);
            }
            let fast = lab
                .connect(
                    "Live operator",
                    &grants,
                    false,
                    Default::default(),
                    Default::default(),
                )
                .await;
            fast.ready(3).await;
            fast.presence().request_control().await.unwrap();
            let exercise = async {
                match channel {
                    ChannelKind::Presence => {
                        for index in 0..100 {
                            fast.presence().set_locked(index % 2 == 0).await.unwrap();
                        }
                    }
                    ChannelKind::Annotation => {
                        let (pen_send, display) = fast.drawing().await;
                        let viewer = fast.features.annotation_reader().unwrap();
                        let point = AnnotationPoint { x: 0.25, y: 0.25 };
                        for _ in 0..150 {
                            pen_send.start(display, pen(0x35c3eaff, 0), point).await.unwrap();
                            pen_send.end().await.unwrap();
                        }
                        wait_for(|| viewer.snapshot().len() == 150).await;
                        let mut updates = viewer.subscribe();
                        pen_send.clear().await.unwrap();
                        let author = fast.ready(3).await.self_id.unwrap();
                        ink_until(&mut updates, |event| matches!(event, AnnotationUpdate::Clear { participant_id, all: true } if *participant_id == author)).await;
                        assert!(viewer.snapshot().is_empty());
                    }
                    ChannelKind::Chat => {
                        let chat = fast.features.group_chat().unwrap();
                        let mut messages = chat.messages();
                        chat.send("still live").await.unwrap();
                        assert_eq!(messages.recv().await.unwrap().text, "still live");
                        lab.host.group_chat().send(0, "host also live").unwrap();
                        assert_eq!(messages.recv().await.unwrap().text, "host also live");
                    }
                    _ => unreachable!("unwritable feature under test"),
                }
            };
            let verified = async {
                let nonce = 3100;
                let mut display = None;
                let mut replied = false;
                let mut heartbeat = false;
                ctrl.send(wrap(Payload::Ping(wire::Ping {
                    timestamp_us: nonce,
                    ..Default::default()
                })))
                .await
                .unwrap();
                while display.is_none() || !heartbeat || !replied {
                    match raw.recv_control().await.unwrap().payload {
                        Some(Payload::DisplayList(list)) => display = Some(list.displays[0].id),
                        Some(Payload::Ping(ping)) => {
                            heartbeat = true;
                            ctrl.send(wrap(Payload::Pong(wire::Pong {
                                timestamp_us: ping.timestamp_us,
                            })))
                            .await
                            .unwrap();
                        }
                        Some(Payload::Pong(pong)) if pong.timestamp_us == nonce => replied = true,
                        _ => {}
                    }
                }
                ctrl.send(wrap(Payload::SelectDisplay(wire::SelectDisplay {
                    display_id: display.unwrap(),
                })))
                .await
                .unwrap();
                let (kind, tx, mut video) = raw.accept_channel().await.unwrap();
                assert_eq!(kind, ChannelKind::Video);
                for _ in 0..2 {
                    assert!(matches!(
                        video.recv().await.unwrap().payload,
                        Some(Payload::VideoFrame(_))
                    ));
                }
                (tx, video)
            };
            let ((), _video) = time::timeout(Duration::from_secs(9), async {
                tokio::join!(exercise, verified)
            })
            .await
            .expect(
                "a stalled feature writer must leave video and the control heartbeat responsive",
            );
            raw.close(wire::CloseReason::Normal).await.unwrap();
            host.await.unwrap().unwrap();
            fast.close().await;
        })
        .await;
}
