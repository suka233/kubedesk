#![cfg(feature = "runtime")]

mod support;

use std::{
    sync::{Arc, Mutex, atomic::Ordering},
    time::Duration,
};

use kd_input::{HidUsage, MouseButton, ScrollUnit};
use kd_proto::v1::{self as wire, CloseReason, Permission, session_message::Payload};
use kd_session::{
    Error, HostSession, ViewerSession,
    runtime::{CongestionController, SessionEnd, SessionEvent},
};
use kd_testkit::MemoryOptions;
use support::*;

#[cfg(all(feature = "screen", feature = "input", not(target_os = "ios")))]
#[tokio::test]
async fn slow_software_encoding_leaves_control_input_and_heartbeat_responsive() {
    use std::{cell::RefCell, sync::mpsc};

    use kd_codec::{CodecKind, EncodedPacket, EncoderConfig, RawFrame, VideoEncoder};
    use kd_session::{
        core::ChannelKind,
        runtime::{EncoderFactory, host_hello, prefer_video_codec, viewer_hello},
    };
    use tokio::sync::oneshot;

    struct Gate(oneshot::Sender<()>, mpsc::Receiver<()>);
    struct Factory(RefCell<Option<Gate>>);
    struct Encoder(Box<dyn VideoEncoder>, Option<Gate>);

    impl EncoderFactory for Factory {
        fn available(&self) -> &[CodecKind] {
            &[CodecKind::Vp9]
        }

        fn create(
            &self,
            kind: CodecKind,
            config: EncoderConfig,
        ) -> kd_codec::Result<Box<dyn VideoEncoder>> {
            Ok(Box::new(Encoder(
                kd_codec::create_encoder(kind, config)?,
                self.0.take(),
            )))
        }
    }

    impl VideoEncoder for Encoder {
        fn encode(
            &mut self,
            frame: &RawFrame<'_>,
            force: bool,
        ) -> kd_codec::Result<Vec<EncodedPacket>> {
            if let Some(Gate(entered, release)) = self.1.take() {
                let _ = entered.send(());
                let _ = release.recv_timeout(Duration::from_millis(1600));
            }
            self.0.encode(frame, force)
        }

        fn set_bitrate(&mut self, bitrate: u32) -> kd_codec::Result<()> {
            self.0.set_bitrate(bitrate)
        }
        fn set_framerate(&mut self, fps: u32) -> kd_codec::Result<()> {
            self.0.set_framerate(fps)
        }
        fn request_keyframe(&mut self) {
            self.0.request_keyframe();
        }
    }

    let mut pair = pair(MemoryOptions::default()).await;
    let grants = [Permission::View, Permission::Input];
    let (entered, started) = oneshot::channel();
    let (unblock, release) = mpsc::channel();
    let factory = Factory(RefCell::new(Some(Gate(entered, release))));
    let mut hello = viewer_hello(&grants);
    hello
        .capabilities
        .as_mut()
        .unwrap()
        .channels
        .retain(|&channel| channel != wire::ChannelKind::Cursor as i32);
    prefer_video_codec(&mut hello, wire::Codec::Vp9);
    let host_ui = HostUi::default();
    let viewer_ui = ViewerUi::default();
    let (host, viewer) = tokio::join!(
        pair.host
            .authenticate_host(host_hello(&factory), policy(true), &host_ui),
        pair.viewer
            .authenticate_viewer(hello, &viewer_ui, &mut pair.viewer_cache),
    );
    assert_eq!(host.unwrap().negotiated.codec, Some(wire::Codec::Vp9));
    viewer.unwrap();
    let actions = Arc::new(Mutex::new(Vec::new()));
    let mut host_resources = resources(actions.clone(), 320, 180);
    host_resources.encoders = Box::new(factory);
    let (host, handle) = HostSession::new(pair.host, host_resources, Box::new(host_ui)).unwrap();
    let exercise = async {
        let viewer = pair.viewer;
        let control = viewer.control_sender();
        let message = |payload| wire::SessionMessage {
            payload: Some(payload),
        };
        let mut display = None;
        let mut initial_ping = false;
        while display.is_none() || !initial_ping {
            match viewer.recv_control().await.unwrap().payload {
                Some(Payload::DisplayList(list)) => display = Some(list.displays[0].id),
                Some(Payload::Ping(ping)) => {
                    control
                        .send(message(Payload::Pong(wire::Pong {
                            timestamp_us: ping.timestamp_us,
                        })))
                        .await
                        .unwrap();
                    initial_ping = true;
                }
                _ => {}
            }
        }
        let (input, _input_rx) = viewer.open_channel(ChannelKind::Input).await.unwrap();
        control
            .send(message(Payload::SelectDisplay(wire::SelectDisplay {
                display_id: display.unwrap(),
            })))
            .await
            .unwrap();
        let (kind, _video_tx, mut video) = viewer.accept_channel().await.unwrap();
        assert_eq!(kind, ChannelKind::Video);
        started.await.unwrap();
        let text = "input during encoding".to_owned();
        let nonce = u64::MAX - 16;
        tokio::time::timeout(Duration::from_millis(1200), async {
            input
                .send(message(Payload::TextInput(wire::TextInput {
                    text: text.clone(),
                })))
                .await
                .unwrap();
            handle.set_permissions(grants.to_vec()).await.unwrap();
            control
                .send(message(Payload::Ping(wire::Ping {
                    timestamp_us: nonce,
                    ..Default::default()
                })))
                .await
                .unwrap();
            let (mut heartbeat, mut pong, mut permissions) = (false, false, false);
            while !(heartbeat && pong && permissions) {
                match viewer.recv_control().await.unwrap().payload {
                    Some(Payload::Ping(ping)) => {
                        control
                            .send(message(Payload::Pong(wire::Pong {
                                timestamp_us: ping.timestamp_us,
                            })))
                            .await
                            .unwrap();
                        heartbeat = true;
                    }
                    Some(Payload::Pong(reply)) if reply.timestamp_us == nonce => pong = true,
                    Some(Payload::Permissions(update)) => {
                        assert_eq!(
                            update.granted_permissions,
                            grants.map(|permission| permission as i32)
                        );
                        permissions = true;
                    }
                    _ => {}
                }
            }
            wait_for(|| {
                actions
                    .lock()
                    .unwrap()
                    .contains(&Action::Text(text.clone()))
            })
            .await;
        })
        .await
        .expect("input, a control reply, and heartbeat while the encoder is blocked");
        unblock
            .send(())
            .expect("the first encoding is still blocked");

        let mut decoder = kd_codec::create_decoder(CodecKind::Vp9).unwrap();
        let mut last_pts = None;
        for _ in 0..2 {
            let Some(Payload::VideoFrame(frame)) = video.recv().await.unwrap().payload else {
                panic!("expected a video frame");
            };
            assert_eq!(frame.codec(), wire::Codec::Vp9);
            assert!(last_pts.map_or(frame.keyframe, |last| frame.pts_us > last));
            last_pts = Some(frame.pts_us);
            let pixels = decoder
                .decode(&EncodedPacket {
                    data: frame.data,
                    keyframe: frame.keyframe,
                    pts: frame.pts_us as i64,
                })
                .unwrap()
                .unwrap();
            assert_eq!((pixels.width, pixels.height), (320, 180));
        }
        viewer.close(CloseReason::Normal).await.unwrap();
    };
    let (host, ()) = tokio::time::timeout(Duration::from_secs(10), async {
        tokio::join!(host.run(), exercise)
    })
    .await
    .unwrap();
    assert_eq!(host.unwrap(), SessionEnd::Closed(CloseReason::Normal));
}

#[cfg(feature = "input")]
#[tokio::test]
async fn keyboard_settings_preserve_input_order_and_filter_local_composition() {
    let mut pair = pair(MemoryOptions::default()).await;
    let host_ui = HostUi::default();
    let (host, viewer) = authenticate(
        &mut pair,
        policy(true),
        &host_ui,
        &ViewerUi::default(),
        &[Permission::Input],
    )
    .await;
    host.unwrap();
    viewer.unwrap();
    let actions = Arc::new(Mutex::new(Vec::new()));
    let (host, _handle) = HostSession::new(
        pair.host,
        resources(actions.clone(), 320, 180),
        Box::new(host_ui),
    )
    .unwrap();
    let (viewer, handle, _frames) = ViewerSession::new(pair.viewer).unwrap();
    let exercise = async {
        assert!(handle.mac_shortcut_mapping());
        assert_eq!(handle.input_method_mode(), wire::InputMethodMode::Local);
        let key = |state| {
            Payload::KeyEvent(wire::KeyEvent {
                usage_code: HidUsage::keyboard(0xe0).0,
                state: state as i32,
                mode: wire::KeyMode::Mapped as i32,
                ..Default::default()
            })
        };
        let text = |value: &str| Payload::TextInput(wire::TextInput { text: value.into() });
        handle.send_input(key(wire::KeyState::Down)).await.unwrap();
        handle.set_mac_shortcut_mapping(false).await.unwrap();
        handle
            .set_input_method_mode(wire::InputMethodMode::Remote)
            .await
            .unwrap();
        handle.switch_remote_input_source().await.unwrap();
        handle.send_input(text("discarded")).await.unwrap();
        handle.send_input(key(wire::KeyState::Down)).await.unwrap();
        handle.send_input(key(wire::KeyState::Up)).await.unwrap();
        handle
            .set_input_method_mode(wire::InputMethodMode::Local)
            .await
            .unwrap();
        handle.send_input(text("delivered")).await.unwrap();
        wait_for(|| {
            actions
                .lock()
                .unwrap()
                .contains(&Action::Text("delivered".into()))
        })
        .await;
        let control = HidUsage::keyboard(0xe0);
        assert_eq!(
            *actions.lock().unwrap(),
            [
                Action::Key(control, true),
                Action::Release,
                Action::Key(control, true),
                Action::Key(control, false),
                Action::Text("delivered".into()),
            ]
        );
        assert!(handle.remote_input_source().borrow().is_none());
        handle.close(CloseReason::Normal).await.unwrap();
    };
    let (host, viewer, ()) = tokio::time::timeout(Duration::from_secs(5), async {
        tokio::join!(host.run(), viewer.run(), exercise)
    })
    .await
    .unwrap();
    assert_eq!(host.unwrap(), SessionEnd::Closed(CloseReason::Normal));
    assert_eq!(viewer.unwrap(), SessionEnd::Closed(CloseReason::Normal));
}

struct LayoutCapturer {
    pattern: kd_testkit::pattern::PatternCapturer,
    changed: Arc<std::sync::atomic::AtomicBool>,
}
impl kd_capture::Capturer for LayoutCapturer {
    fn displays(&self) -> kd_capture::Result<Vec<kd_capture::DisplayInfo>> {
        let mut list = self.pattern.displays()?;
        if self.changed.load(Ordering::SeqCst) {
            list[0].scale_factor = 2.0;
            list[0].position_pixels.x = -200;
            list[0].position_points.x = -100.0;
            let mut second = list[0].clone();
            second.id = "secondary-display".into();
            list.push(second);
        }
        Ok(list)
    }
    fn start(
        &mut self,
        id: &str,
        options: kd_capture::CaptureOptions,
    ) -> kd_capture::Result<kd_capture::FrameReceiver> {
        self.pattern.start(id, options)
    }
    fn stop(&mut self) -> kd_capture::Result<()> {
        self.pattern.stop()
    }
}

#[tokio::test]
async fn slow_presentation_keeps_latest_frame_and_layout_change_rebuilds_input() {
    let mut pair = pair(MemoryOptions::default()).await;
    let host_ui = HostUi::default();
    let (host, viewer) = authenticate(
        &mut pair,
        policy(true),
        &host_ui,
        &ViewerUi::default(),
        &[Permission::View, Permission::Input],
    )
    .await;
    host.unwrap();
    viewer.unwrap();
    let actions = Arc::new(Mutex::new(Vec::new()));
    let changed = Arc::new(std::sync::atomic::AtomicBool::new(false));
    let rebuilt = Arc::new(Mutex::new(Vec::new()));
    let mut resources = resources(actions.clone(), 320, 180);
    resources.capturer = Box::new(LayoutCapturer {
        pattern: kd_testkit::pattern::PatternCapturer::new(320, 180).unwrap(),
        changed: changed.clone(),
    });
    let recorded = rebuilt.clone();
    let input_actions = actions.clone();
    resources.rebuild_input = Box::new(move |geometry| {
        *recorded.lock().unwrap() = geometry;
        Ok(Box::new(FakeInput(input_actions.clone())))
    });
    let (host, _) = HostSession::new(pair.host, resources, Box::new(host_ui)).unwrap();
    let (viewer, handle, mut frames) = ViewerSession::new(pair.viewer).unwrap();
    let mut events = handle.subscribe();
    let exercise = async {
        let list = handle.wait_displays().await.unwrap();
        handle.select_display(list.displays[0].id).await.unwrap();
        let first = frames.recv().await.unwrap();
        // Keep presentation idle until decoding has demonstrably advanced. A
        // wall-clock sleep alone cannot guarantee progress under build/CPU load.
        let observed = handle.stats().decoded_frames;
        wait_for(|| handle.stats().decoded_frames > observed).await;
        let checkpoint = handle.stats().decoded_frames;
        wait_for(|| handle.stats().decoded_frames >= checkpoint + 10).await;
        let latest = frames.recv().await.unwrap();
        assert!(latest.pixels.pts - first.pixels.pts > 200_000);
        handle
            .send_input(Payload::KeyEvent(wire::KeyEvent {
                usage_code: 4,
                state: 1,
                mode: 1,
                ..Default::default()
            }))
            .await
            .unwrap();
        wait_for(|| {
            actions
                .lock()
                .unwrap()
                .contains(&Action::Key(HidUsage::keyboard(4), true))
        })
        .await;
        changed.store(true, Ordering::SeqCst);
        wait_for(|| rebuilt.lock().unwrap().len() == 2).await;
        assert!(actions.lock().unwrap().contains(&Action::Release));
        let geometry = rebuilt.lock().unwrap().clone();
        assert_eq!(
            (geometry[0].pixel_width, geometry[0].pixel_height),
            (320, 180)
        );
        assert_eq!(
            geometry[0].origin_x,
            if cfg!(target_os = "macos") {
                -100.0
            } else {
                -200.0
            }
        );
        loop {
            match events.recv().await {
                Ok(SessionEvent::Displays(list)) if list.displays.len() == 2 => break,
                Ok(_) | Err(tokio::sync::broadcast::error::RecvError::Lagged(_)) => {}
                Err(error) => panic!("events closed: {error}"),
            }
        }
        assert!(frames.recv().await.unwrap().pixels.pts > latest.pixels.pts);
        handle.close(CloseReason::Normal).await.unwrap();
    };
    let (host, viewer, _) = tokio::time::timeout(Duration::from_secs(10), async {
        tokio::join!(host.run(), viewer.run(), exercise)
    })
    .await
    .unwrap();
    assert_eq!(host.unwrap(), SessionEnd::Closed(CloseReason::Normal));
    assert_eq!(viewer.unwrap(), SessionEnd::Closed(CloseReason::Normal));
}

#[tokio::test]
async fn password_video_input_cursor_and_clean_close() {
    let mut pair = pair(MemoryOptions::default()).await;
    assert_eq!(pair.viewer.info().sas, pair.host.info().sas);
    let policy = policy(true);
    policy.lock().unwrap().fixed_password =
        Some(kd_crypto::PasswordVerifier::new(b"correct-password").unwrap());
    let host_ui = HostUi::default();
    let viewer_ui = ViewerUi::default();
    let (host_auth, viewer_auth) = authenticate(
        &mut pair,
        policy,
        &host_ui,
        &viewer_ui,
        &[Permission::View, Permission::Input],
    )
    .await;
    let codec = host_auth.unwrap().negotiated.codec;
    let viewer_auth = viewer_auth.unwrap();
    assert!(codec.is_some());
    assert_eq!(codec, viewer_auth.negotiated.codec);
    assert_eq!(
        viewer_auth.permissions,
        [Permission::View, Permission::Input]
    );
    let actions = Arc::new(Mutex::new(Vec::new()));
    let (host, _) = HostSession::new(
        pair.host,
        resources(actions.clone(), 320, 180),
        Box::new(host_ui.clone()),
    )
    .unwrap();
    let (viewer, handle, mut frames) = ViewerSession::new(pair.viewer).unwrap();
    let mut events = handle.subscribe();
    let exercise = async {
        let displays = handle.wait_displays().await.unwrap();
        assert_eq!(
            (displays.displays[0].width, displays.displays[0].height),
            (320, 180)
        );
        let id = displays.displays[0].id;
        handle.select_display(id).await.unwrap();
        let mut shape = false;
        let mut position = false;
        while !shape || !position {
            match events.recv().await.unwrap() {
                SessionEvent::CursorShape(cursor) => {
                    assert_eq!(cursor.xor_mask, [0, 1, 0, 0]);
                    shape = true;
                }
                SessionEvent::CursorPosition(cursor) => {
                    assert_eq!((cursor.display_id, cursor.x, cursor.y), (id, 17, 23));
                    position = true;
                }
                _ => {}
            }
        }
        let mut previous_pts = None;
        for _ in 0..30 {
            let frame = frames.recv().await.unwrap();
            assert_eq!(
                (frame.display_id, frame.pixels.width, frame.pixels.height),
                (id, 320, 180)
            );
            assert!(previous_pts.is_none_or(|pts| frame.pixels.pts > pts));
            frame.pixels.as_raw().validate().unwrap();
            previous_pts = Some(frame.pixels.pts);
        }
        for payload in [
            Payload::KeyEvent(wire::KeyEvent {
                usage_code: 4,
                state: 1,
                modifiers: 0,
                character: None,
                mode: 1,
            }),
            Payload::MouseMove(wire::MouseMove {
                display_id: id,
                x: 13,
                y: 29,
            }),
            Payload::MouseButton(wire::MouseButton {
                button: 1,
                state: 1,
            }),
            Payload::MouseWheel(wire::MouseWheel {
                delta_x: 1.5,
                delta_y: 2.0,
                unit: 2,
                phase: None,
                momentum: None,
            }),
            Payload::MouseWheel(wire::MouseWheel {
                unit: wire::WheelUnit::Pixel as i32,
                phase: Some(wire::ScrollPhase::Began as i32),
                ..Default::default()
            }),
            Payload::MouseWheel(wire::MouseWheel {
                delta_x: -0.5,
                delta_y: 1.25,
                unit: wire::WheelUnit::Pixel as i32,
                momentum: Some(wire::MomentumPhase::Continued as i32),
                phase: Some(100),
            }),
            Payload::MouseWheel(wire::MouseWheel {
                delta_x: 0.25,
                delta_y: -0.125,
                unit: wire::WheelUnit::Pixel as i32,
                ..Default::default()
            }),
            Payload::KeyEvent(wire::KeyEvent {
                usage_code: HidUsage::consumer(0xe9).0,
                state: 1,
                modifiers: 0,
                character: None,
                mode: 1,
            }),
            Payload::KeyEvent(wire::KeyEvent {
                usage_code: 0,
                state: 1,
                modifiers: 0,
                character: Some("🙂".into()),
                mode: 2,
            }),
            Payload::TextInput(wire::TextInput {
                text: "ordered text".into(),
            }),
            Payload::KeyEvent(wire::KeyEvent {
                usage_code: 4,
                state: 2,
                modifiers: 0,
                character: None,
                mode: 1,
            }),
        ] {
            handle.send_input(payload).await.unwrap();
        }
        wait_for(|| actions.lock().unwrap().len() >= 11).await;
        assert_eq!(
            *actions.lock().unwrap(),
            [
                Action::Key(HidUsage::keyboard(4), true),
                Action::Move(id, 13.0, 29.0),
                Action::Button(MouseButton::Left, true),
                Action::Wheel(1.5, -2.0, ScrollUnit::Line),
                Action::Scroll(0.0, 0.0, Some(kd_input::ScrollPhase::Began), None),
                Action::Scroll(-0.5, -1.25, None, Some(kd_input::MomentumPhase::Continued)),
                Action::Wheel(0.25, 0.125, ScrollUnit::Pixel),
                Action::Key(HidUsage::consumer(0xe9), true),
                Action::Char('🙂', true),
                Action::Text("ordered text".into()),
                Action::Key(HidUsage::keyboard(4), false)
            ]
        );
        // Frame delivery can precede publication of the next stats snapshot.
        wait_for(|| handle.stats().decoded_frames >= 20).await;
        handle.close(CloseReason::Normal).await.unwrap();
    };
    let (host, viewer, _) = tokio::time::timeout(Duration::from_secs(20), async {
        tokio::join!(host.run(), viewer.run(), exercise)
    })
    .await
    .unwrap();
    assert_eq!(host.unwrap(), SessionEnd::Closed(CloseReason::Normal));
    assert_eq!(viewer.unwrap(), SessionEnd::Closed(CloseReason::Normal));
    assert!(actions.lock().unwrap().contains(&Action::Release));
    assert_eq!(host_ui.callbacks.started.load(Ordering::SeqCst), 1);
    assert_eq!(host_ui.callbacks.ended.load(Ordering::SeqCst), 1);
}

#[tokio::test]
async fn input_the_host_cannot_apply_is_dropped_without_ending_the_session() {
    let mut pair = pair(MemoryOptions::default()).await;
    let host_ui = HostUi::default();
    let (host_auth, viewer_auth) = authenticate(
        &mut pair,
        policy(true),
        &host_ui,
        &ViewerUi::default(),
        &[Permission::View, Permission::Input],
    )
    .await;
    host_auth.unwrap();
    viewer_auth.unwrap();
    let actions = Arc::new(Mutex::new(Vec::new()));
    let (host, _) = HostSession::new(
        pair.host,
        resources(actions.clone(), 320, 180),
        Box::new(host_ui),
    )
    .unwrap();
    let (viewer, handle, _frames) = ViewerSession::new(pair.viewer).unwrap();
    let exercise = async {
        let id = handle.wait_displays().await.unwrap().displays[0].id;
        let key = |usage_code| {
            Payload::KeyEvent(wire::KeyEvent {
                usage_code,
                state: 1,
                modifiers: 0,
                character: None,
                mode: 1,
            })
        };
        let pointer = |display_id, x, y| Payload::MouseMove(wire::MouseMove { display_id, x, y });
        for payload in [
            pointer(id, 320, -4),
            pointer(id + 999, 10, 10),
            key(FN_KEY.0),
            key(0xffff),
            pointer(id, 13, 29),
        ] {
            handle.send_input(payload).await.unwrap();
        }
        wait_for(|| actions.lock().unwrap().len() >= 2).await;
        assert_eq!(
            *actions.lock().unwrap(),
            [Action::Move(id, 319.0, 0.0), Action::Move(id, 13.0, 29.0)]
        );
        handle.close(CloseReason::Normal).await.unwrap();
    };
    let (host, viewer, _) = tokio::time::timeout(Duration::from_secs(20), async {
        tokio::join!(host.run(), viewer.run(), exercise)
    })
    .await
    .unwrap();
    assert_eq!(host.unwrap(), SessionEnd::Closed(CloseReason::Normal));
    assert_eq!(viewer.unwrap(), SessionEnd::Closed(CloseReason::Normal));
}

#[tokio::test]
async fn switch_message_sent_right_before_close_reaches_the_peer() {
    use kd_session::runtime::{RegistryEncoderFactory, host_hello, viewer_hello};

    let mut pair = pair(MemoryOptions::default()).await;
    let (host_ui, viewer_ui) = (HostUi::default(), ViewerUi::default());
    let with_switch = |mut hello: wire::Hello| {
        let features = &mut hello.capabilities.as_mut().unwrap().features;
        features.push(wire::Feature::ControlSwitch as i32);
        hello
    };
    let (host_auth, viewer_auth) = tokio::join!(
        pair.host.authenticate_host(
            with_switch(host_hello(&RegistryEncoderFactory)),
            policy(true),
            &host_ui
        ),
        pair.viewer.authenticate_viewer(
            with_switch(viewer_hello(&[Permission::View])),
            &viewer_ui,
            &mut pair.viewer_cache
        ),
    );
    host_auth.unwrap();
    viewer_auth.unwrap();
    pair.host.start_keepalive().await;
    pair.viewer.start_keepalive().await;
    let outcome = wire::ControlSwitch {
        request_id: 1,
        payload: Some(wire::control_switch::Payload::Outcome(
            wire::SwitchOutcome {
                session_id: "replacement".into(),
                failure: wire::SwitchFailure::Unspecified as i32,
            },
        )),
    };
    // Nothing reads the host's other Control messages, as when its session
    // driver is busy. The final switch message must still be delivered.
    let sender = pair.viewer.switch_channel().unwrap();
    sender.send(outcome.clone()).await.unwrap();
    pair.viewer.close(CloseReason::Normal).await.unwrap();
    let receiver = pair.host.switch_channel().unwrap();
    let received = tokio::time::timeout(Duration::from_secs(5), receiver.recv())
        .await
        .unwrap();
    assert_eq!(received.unwrap(), outcome);
}

#[cfg(all(
    feature = "screen",
    feature = "input",
    any(target_os = "macos", target_os = "windows", target_os = "linux")
))]
#[tokio::test]
async fn game_mode_restores_quality_and_orders_positionless_input() {
    use kd_session::runtime::{RegistryEncoderFactory, host_hello, viewer_hello};

    let mut pair = pair(MemoryOptions::default()).await;
    let host_ui = HostUi::default();
    let viewer_ui = ViewerUi::default();
    let mut host_hello = host_hello(&RegistryEncoderFactory);
    let mut viewer_hello = viewer_hello(&[Permission::View, Permission::Input]);
    host_hello.relative_mouse = true;
    viewer_hello.relative_mouse = true;
    let (host_auth, viewer_auth) = tokio::join!(
        pair.host
            .authenticate_host(host_hello, policy(true), &host_ui),
        pair.viewer
            .authenticate_viewer(viewer_hello, &viewer_ui, &mut pair.viewer_cache),
    );
    assert!(host_auth.unwrap().negotiated.relative_mouse);
    assert!(viewer_auth.unwrap().negotiated.game_mode);
    let actions = Arc::new(Mutex::new(Vec::new()));
    let (host, host_handle) = HostSession::new(
        pair.host,
        resources(actions.clone(), 320, 180),
        Box::new(host_ui),
    )
    .unwrap();
    let (viewer, handle, _) = ViewerSession::new(pair.viewer).unwrap();
    let exercise = async {
        let displays = handle.wait_displays().await.unwrap();
        let display_id = displays.displays[0].id;
        handle.select_display(display_id).await.unwrap();
        let mut changes = handle.game_mode_changes();
        handle
            .request_quality(wire::QualityRequest {
                target_fps: 24,
                max_bitrate_bps: 2_000_000,
                automatic: false,
                ..Default::default()
            })
            .await
            .unwrap();
        wait_for(|| host_handle.stats().fps == 24).await;
        assert!(matches!(
            handle.try_send_relative_mouse(1, 1),
            Err(Error::Unavailable)
        ));
        handle.set_game_mode(true, 200).await.unwrap();
        changes.changed().await.unwrap();
        let game = *changes.borrow_and_update();
        assert!(game.supported && game.enabled && game.relative_mouse_supported);
        assert_eq!((game.target_fps, game.max_bitrate_kbps), (120, 30_000));
        wait_for(|| host_handle.stats().fps == 120).await;
        assert_eq!(host_handle.stats().bitrate_bps, 30_000_000);

        handle.try_send_relative_mouse(-15, 23).unwrap();
        handle
            .send_input(Payload::MouseButton(wire::MouseButton {
                button: wire::MouseButtonKind::Left as i32,
                state: wire::KeyState::Down as i32,
            }))
            .await
            .unwrap();
        for offset in 1..=1000 {
            loop {
                match handle.try_send_relative_mouse(offset, -offset) {
                    Ok(()) => break,
                    Err(Error::QueueFull) => tokio::task::yield_now().await,
                    Err(error) => panic!("relative input failed: {error}"),
                }
            }
        }
        handle
            .send_input(Payload::MouseWheel(wire::MouseWheel {
                delta_x: -1.0,
                delta_y: 2.0,
                unit: wire::WheelUnit::Line as i32,
                ..Default::default()
            }))
            .await
            .unwrap();
        handle
            .send_input(Payload::MouseButton(wire::MouseButton {
                button: wire::MouseButtonKind::Left as i32,
                state: wire::KeyState::Up as i32,
            }))
            .await
            .unwrap();
        wait_for(|| {
            actions
                .lock()
                .unwrap()
                .contains(&Action::Button(MouseButton::Left, false))
        })
        .await;
        let mut expected = vec![
            Action::RelativeMove(display_id, -15, 23),
            Action::SyncPointer,
            Action::Button(MouseButton::Left, true),
        ];
        expected.extend((1..=1000).map(|offset| Action::RelativeMove(display_id, offset, -offset)));
        expected.extend([
            Action::SyncPointer,
            Action::Wheel(-1.0, -2.0, ScrollUnit::Line),
            Action::SyncPointer,
            Action::Button(MouseButton::Left, false),
        ]);
        assert_eq!(*actions.lock().unwrap(), expected);

        handle.set_game_mode(false, 0).await.unwrap();
        changes.changed().await.unwrap();
        assert!(!changes.borrow_and_update().enabled);
        wait_for(|| host_handle.stats().fps == 24).await;
        assert_eq!(host_handle.stats().bitrate_bps, 2_000_000);
        handle.close(CloseReason::Normal).await.unwrap();
    };
    let (host, viewer, _) = tokio::time::timeout(Duration::from_secs(15), async {
        tokio::join!(host.run(), viewer.run(), exercise)
    })
    .await
    .unwrap();
    assert_eq!(host.unwrap(), SessionEnd::Closed(CloseReason::Normal));
    assert_eq!(viewer.unwrap(), SessionEnd::Closed(CloseReason::Normal));
}

#[tokio::test]
async fn bandwidth_limited_link_reduces_bitrate_and_keeps_decoding_at_the_target_fps() {
    let mut pair = pair(MemoryOptions {
        one_way_latency: Duration::from_millis(50),
        bandwidth_limit: Some(250_000),
        ..Default::default()
    })
    .await;
    let host_ui = HostUi::default();
    let (host_auth, viewer_auth) = authenticate(
        &mut pair,
        policy(false),
        &host_ui,
        &ViewerUi::default(),
        &[Permission::View],
    )
    .await;
    host_auth.unwrap();
    viewer_auth.unwrap();
    let actions = Arc::new(Mutex::new(Vec::new()));
    let (host, host_handle) =
        HostSession::new(pair.host, resources(actions, 640, 360), Box::new(host_ui)).unwrap();
    let (viewer, handle, mut frames) = ViewerSession::new(pair.viewer).unwrap();
    let exercise = async {
        let displays = handle.wait_displays().await.unwrap();
        handle
            .request_quality(wire::QualityRequest {
                preset: 3,
                target_fps: 30,
                max_bitrate_bps: 8_000_000,
                automatic: true,
                game_mode: false,
            })
            .await
            .unwrap();
        handle
            .select_display(displays.displays[0].id)
            .await
            .unwrap();
        let mut last = -1;
        for _ in 0..35 {
            let frame = frames.recv().await.unwrap();
            assert!(frame.pixels.pts > last);
            last = frame.pixels.pts;
        }
        let congestion = host_handle.stats();
        assert!(congestion.bitrate_bps <= 1_600_000, "{congestion:?}");
        assert_eq!(congestion.fps, 30, "{congestion:?}");
        assert!(handle.stats().rtt >= Duration::from_millis(90));
        handle.close(CloseReason::Normal).await.unwrap();
    };
    let (host, viewer, _) = tokio::time::timeout(Duration::from_secs(20), async {
        tokio::join!(host.run(), viewer.run(), exercise)
    })
    .await
    .unwrap();
    assert!(matches!(
        host.unwrap(),
        SessionEnd::Closed(CloseReason::Normal)
    ));
    assert!(matches!(
        viewer.unwrap(),
        SessionEnd::Closed(CloseReason::Normal)
    ));
}

#[tokio::test]
async fn view_only_refuses_input_and_revocation_releases_held_keys() {
    for only_view in [true, false] {
        let mut pair = pair(MemoryOptions::default()).await;
        let host_ui = HostUi::default();
        let (host_auth, viewer_auth) = authenticate(
            &mut pair,
            policy(!only_view),
            &host_ui,
            &ViewerUi::default(),
            &[Permission::View, Permission::Input],
        )
        .await;
        host_auth.unwrap();
        viewer_auth.unwrap();
        let unauthorized_channel = if only_view {
            let channel = pair
                .viewer
                .open_channel(kd_session::core::ChannelKind::Input)
                .await
                .unwrap();
            channel
                .0
                .send_wait(wire::SessionMessage {
                    payload: Some(Payload::TextInput(wire::TextInput {
                        text: "must be refused".into(),
                    })),
                })
                .await
                .unwrap();
            Some(channel)
        } else {
            None
        };
        let actions = Arc::new(Mutex::new(Vec::new()));
        let (host, host_handle) = HostSession::new(
            pair.host,
            resources(actions.clone(), 160, 90),
            Box::new(host_ui),
        )
        .unwrap();
        let (viewer, handle, _) = ViewerSession::new(pair.viewer).unwrap();
        let mut host_events = host_handle.subscribe();
        let exercise = async {
            handle.wait_displays().await.unwrap();
            let key = || {
                Payload::KeyEvent(wire::KeyEvent {
                    usage_code: 4,
                    state: 1,
                    mode: 1,
                    ..Default::default()
                })
            };
            if only_view {
                loop {
                    if matches!(
                        host_events.recv().await.unwrap(),
                        SessionEvent::InputRejected
                    ) {
                        break;
                    }
                }
                assert!(matches!(
                    handle.send_input(key()).await,
                    Err(Error::PermissionDenied)
                ));
                assert!(actions.lock().unwrap().is_empty());
            } else {
                handle.send_input(key()).await.unwrap();
                wait_for(|| !actions.lock().unwrap().is_empty()).await;
                host_handle
                    .set_permissions(vec![Permission::View])
                    .await
                    .unwrap();
                wait_for(|| !handle.permissions().contains(&Permission::Input)).await;
                assert!(actions.lock().unwrap().contains(&Action::Release));
                assert!(matches!(
                    handle.send_input(key()).await,
                    Err(Error::PermissionDenied)
                ));
            }
            handle.close(CloseReason::Normal).await.unwrap();
        };
        let (host, viewer, _) = tokio::time::timeout(Duration::from_secs(10), async {
            tokio::join!(host.run(), viewer.run(), exercise)
        })
        .await
        .unwrap();
        host.unwrap();
        viewer.unwrap();
        drop(unauthorized_channel);
    }
}

#[test]
fn stable_high_rtt_does_not_reduce_targets() {
    for base_ms in [200, 400, 900] {
        let mut controller = CongestionController::default();
        for index in 0..60 {
            let sample = controller.observe(
                index % 2,
                Duration::from_millis(base_ms + (index % 3) as u64 * 10),
                Some(2_500_000),
            );
            assert_eq!(sample.fps, 30, "{sample:?}");
            assert_eq!(sample.bitrate_bps, 4_000_000, "{sample:?}");
        }
    }
}

#[test]
fn pressure_on_a_high_latency_path_must_repeat_before_decreasing_bitrate() {
    for queue_growth in [false, true] {
        let mut controller = CongestionController::default();
        for queue in [0, 1] {
            controller.observe(queue, Duration::from_millis(400), None);
        }
        let (queue, rtt_ms) = if queue_growth { (2, 400) } else { (0, 750) };
        let busy = |controller: &mut CongestionController| {
            controller.observe(queue, Duration::from_millis(rtt_ms), None)
        };
        let sample = busy(&mut controller);
        assert_eq!(sample.fps, 30, "{sample:?}");
        assert_eq!(sample.bitrate_bps, 4_000_000, "{sample:?}");
        controller.observe(1, Duration::from_millis(400), None);
        assert_eq!(busy(&mut controller).bitrate_bps, 4_000_000);
        let sample = busy(&mut controller);
        assert_eq!(sample.fps, 30, "{sample:?}");
        assert_eq!(sample.bitrate_bps, 3_000_000, "{sample:?}");
    }
}

#[test]
fn alternating_single_queue_and_rtt_spikes_leave_targets_unchanged() {
    let mut controller = CongestionController::default();
    controller.observe(0, Duration::from_millis(50), None);
    for index in 0..12 {
        let (queue, rtt_ms) = if index % 2 == 0 { (2, 50) } else { (0, 250) };
        let sample = controller.observe(queue, Duration::from_millis(rtt_ms), None);
        assert_eq!((sample.fps, sample.bitrate_bps), (30, 4_000_000));
    }
}

#[test]
fn sustained_congestion_lowers_fps_on_the_sixth_sample_and_respects_floors() {
    let mut controller = CongestionController::default();
    let rtt = Duration::from_millis(50);
    for _ in 0..5 {
        assert_eq!(controller.observe(3, rtt, None).fps, 30);
    }
    assert!(controller.sample().bitrate_bps > 128_000);
    assert_eq!(controller.observe(3, rtt, None).fps, 22);
    for _ in 0..100 {
        controller.observe(4, Duration::from_millis(500), None);
    }
    assert_eq!(controller.sample().bitrate_bps, 128_000);
    assert_eq!(controller.sample().fps, 5);
    assert_eq!(controller.observe(0, rtt, None).fps, 5);
    assert_eq!(controller.observe(0, rtt, None).fps, 6);
    for _ in 0..18 {
        controller.observe(0, rtt, None);
    }
    assert_eq!(controller.sample().fps, 30);
    assert_eq!(controller.sample().bitrate_bps, 128_000);
    for _ in 0..2 {
        controller.observe(0, rtt, None);
    }
    assert_eq!(controller.sample().bitrate_bps, 160_000);
    for _ in 0..30 {
        controller.observe(0, rtt, None);
    }
    assert_eq!(controller.sample().bitrate_bps, 4_000_000);
}

#[test]
fn frames_decrease_early_only_if_bitrate_was_already_at_its_floor() {
    let mut controller = CongestionController::default();
    controller
        .quality(
            &wire::QualityRequest {
                max_bitrate_bps: 200_000,
                automatic: true,
                ..Default::default()
            },
            false,
        )
        .unwrap();
    for (fps, bitrate) in [(30, 200_000), (30, 150_000), (30, 128_000), (22, 128_000)] {
        let sample = controller.observe(2, Duration::from_millis(50), None);
        assert_eq!((sample.fps, sample.bitrate_bps), (fps, bitrate));
    }
}

#[test]
fn recovery_restores_22_fps_to_30_in_four_healthy_samples_before_bitrate_rises() {
    let mut controller = CongestionController::default();
    let rtt = Duration::from_millis(50);
    for _ in 0..6 {
        controller.observe(3, rtt, None);
    }
    let reduced = controller.sample();
    assert_eq!(reduced.fps, 22);
    for fps in [22, 27, 27, 30, 30] {
        let sample = controller.observe(0, rtt, None);
        assert_eq!(sample.fps, fps);
        assert_eq!(sample.bitrate_bps, reduced.bitrate_bps);
    }
    let sample = controller.observe(0, rtt, None);
    assert_eq!(sample.fps, 30);
    assert_eq!(
        sample.bitrate_bps,
        reduced.bitrate_bps + reduced.bitrate_bps / 4
    );
}

#[test]
fn game_mode_starts_at_the_ceiling_ignores_low_lan_rtt_and_recovers_quickly() {
    let mut controller = CongestionController::default();
    let request = wire::QualityRequest {
        target_fps: 120,
        max_bitrate_bps: 100_000_000,
        automatic: true,
        game_mode: true,
        ..Default::default()
    };
    assert!(matches!(
        controller.quality(&request, false),
        Err(Error::Unsupported("game mode"))
    ));
    assert!(
        controller
            .quality(
                &wire::QualityRequest {
                    game_mode: false,
                    ..request
                },
                true
            )
            .is_err()
    );
    assert!(
        controller
            .quality(
                &wire::QualityRequest {
                    target_fps: 121,
                    ..request
                },
                true
            )
            .is_err()
    );
    assert!(
        controller
            .quality(
                &wire::QualityRequest {
                    max_bitrate_bps: 100_000_001,
                    ..request
                },
                true
            )
            .is_err()
    );
    controller.quality(&request, true).unwrap();
    assert_eq!(
        (controller.sample().fps, controller.sample().bitrate_bps),
        (120, 100_000_000)
    );
    let lan = Duration::from_millis(1);
    controller.observe(0, lan, None);
    for _ in 0..8 {
        let sample = controller.observe(0, Duration::from_millis(3), Some(100_000));
        assert_eq!((sample.fps, sample.bitrate_bps), (120, 100_000_000));
    }
    assert_eq!(controller.observe(2, lan, None).bitrate_bps, 100_000_000);
    assert_eq!(controller.observe(2, lan, None).bitrate_bps, 75_000_000);
    assert_eq!(controller.observe(0, lan, None).bitrate_bps, 100_000_000);
    assert_eq!(
        controller
            .observe(0, Duration::from_millis(20), None)
            .bitrate_bps,
        100_000_000
    );
    assert_eq!(
        controller
            .observe(0, Duration::from_millis(20), None)
            .bitrate_bps,
        75_000_000
    );
}

#[test]
fn bandwidth_estimate_immediately_caps_bitrate_and_respects_the_floor() {
    let mut controller = CongestionController::default();
    let rtt = Duration::from_millis(50);
    for _ in 0..5 {
        let sample = controller.observe(0, rtt, Some(50_000));
        assert_eq!((sample.fps, sample.bitrate_bps), (30, 320_000));
    }
    let sample = controller.observe(0, rtt, Some(10_000));
    assert_eq!((sample.fps, sample.bitrate_bps), (30, 128_000));
    let sample = controller.observe(0, rtt, Some(10_000));
    assert_eq!((sample.fps, sample.bitrate_bps), (22, 128_000));
}

#[test]
fn manual_targets_ignore_congestion_and_recovery() {
    let mut controller = CongestionController::default();
    controller
        .quality(
            &wire::QualityRequest {
                target_fps: 24,
                max_bitrate_bps: 2_000_000,
                automatic: false,
                ..Default::default()
            },
            false,
        )
        .unwrap();
    for (queue, bandwidth) in [(4, Some(1000)), (0, None)] {
        for _ in 0..12 {
            let sample = controller.observe(queue, Duration::from_secs(1), bandwidth);
            assert_eq!((sample.fps, sample.bitrate_bps), (24, 2_000_000));
        }
    }
}
