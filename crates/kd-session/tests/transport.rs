#![cfg(feature = "runtime")]

mod support;

use std::{
    sync::{Arc, Mutex},
    time::Duration,
};

use async_trait::async_trait;
use bytes::Bytes;
use kd_proto::v1::{self as wire, CloseReason, Permission, session_message::Payload};
use kd_session::{
    HostSession, ViewerSession,
    core::{ApprovalDecision, ChannelKind},
    runtime::{ApprovalRequest, HostDelegate, SessionEnd, SessionEvent, SessionInfo},
};
use kd_testkit::{MemoryOptions, memory_link_pair};
use kd_transport::{
    BoxRecvStream, BoxSendStream, Link, LinkMetrics,
    quic::{QuicEndpoint, QuicOptions},
};
use support::*;
use tokio::{
    io::{AsyncReadExt, AsyncWriteExt},
    sync::Notify,
    task::JoinSet,
};

#[cfg(feature = "screen")]
#[tokio::test]
async fn video_read_diagnostics_count_only_successful_reads_in_each_window() {
    let mut pair = pair(Default::default()).await;
    let (host, viewer) = authenticate(
        &mut pair,
        policy(false),
        &HostUi::default(),
        &ViewerUi::default(),
        &[Permission::View],
    )
    .await;
    host.unwrap();
    viewer.unwrap();
    let (video, _host_receive) = pair.host.open_channel(ChannelKind::Video).await.unwrap();
    let (kind, _viewer_send, mut reader) = pair.viewer.accept_channel().await.unwrap();
    assert_eq!(kind, ChannelKind::Video);
    let (_viewer, handle, _) = ViewerSession::new(pair.viewer).unwrap();
    let read_max = || handle.take_diagnostics().unwrap().video_read_max;
    let mut read = Box::pin(reader.recv());
    assert!(futures::poll!(&mut read).is_pending());
    assert_eq!(read_max(), Duration::ZERO);
    assert_eq!(read_max(), Duration::ZERO);

    let frame = wire::SessionMessage {
        payload: Some(Payload::VideoFrame(wire::VideoFrame {
            display_id: 1,
            codec: wire::Codec::Vp9 as i32,
            keyframe: true,
            width: 2,
            height: 2,
            data: vec![1],
            ..Default::default()
        })),
    };
    let (sent, received) = tokio::join!(video.send_wait(frame.clone()), read);
    sent.unwrap();
    assert_eq!(received.unwrap(), frame);
    assert!(read_max() > Duration::ZERO);

    let mut read = Box::pin(reader.recv());
    assert!(futures::poll!(&mut read).is_pending());
    drop(read);
    assert_eq!(read_max(), Duration::ZERO);
    let (finished, received) = tokio::join!(video.finish(), reader.recv());
    finished.unwrap();
    assert!(received.is_err());
    assert_eq!(read_max(), Duration::ZERO);
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn paused_quic_video_reads_leave_control_responsive() {
    struct WaitingHost(Arc<Notify>);

    #[async_trait(?Send)]
    impl HostDelegate for WaitingHost {
        async fn approve(&self, request: ApprovalRequest) -> ApprovalDecision {
            ApprovalDecision::Allow(request.requested_permissions)
        }

        async fn session_started(&self, _: &SessionInfo, _: &[Permission]) {
            self.0.notified().await;
        }
    }

    tokio::time::timeout(Duration::from_secs(30), async {
        let addr = "127.0.0.1:0".parse().unwrap();
        let host = QuicEndpoint::bind_recovering(addr, [77; 32], QuicOptions::default()).unwrap();
        let viewer = QuicEndpoint::bind_recovering(addr, [78; 32], QuicOptions::default()).unwrap();
        let (dialed, accepted) = tokio::join!(
            viewer.connect(host.local_addr().unwrap(), host.public_key()),
            host.accept(),
        );
        let mut pair = establish_pair(
            Box::new(dialed.unwrap()), Box::new(accepted.unwrap()),
            &mut kd_crypto::MemoryKnownPeers::new(), true,
        ).await;
        let (host, viewer) = authenticate(
            &mut pair, policy(false), &HostUi::default(), &ViewerUi::default(), &[Permission::View],
        ).await;
        host.unwrap();
        viewer.unwrap();

        let (video, _receive) = pair.host.open_channel(ChannelKind::Video).await.unwrap();
        let (kind, _send, mut video_rx) = pair.viewer.accept_channel().await.unwrap();
        assert_eq!(kind, ChannelKind::Video);
        let traffic = pair.host.traffic();
        let ready = Arc::new(Notify::new());
        let (host, _) = HostSession::new(
            pair.host, resources(Arc::default(), 320, 180), Box::new(WaitingHost(ready.clone())),
        ).unwrap();
        let viewer = pair.viewer;
        let exercise = async {
            // More than the logical and physical per-stream receive windows.
            let frame = wire::SessionMessage {
                payload: Some(Payload::VideoFrame(wire::VideoFrame {
                    width: 320,
                    height: 180,
                    keyframe: true,
                    data: vec![9; 1024 * 1024],
                    ..Default::default()
                })),
            };
            let bytes_before = traffic.bytes_sent();
            let write = video.send_wait(frame.clone());
            tokio::pin!(write);
            assert!(futures::poll!(&mut write).is_pending());
            wait_for(|| traffic.bytes_sent() - bytes_before >= 256 * 1024).await;
            assert!(tokio::time::timeout(Duration::from_millis(150), &mut write).await.is_err());
            assert_eq!(video.queue_depth(), 1);

            let control = viewer.control_sender();
            let nonce = 42;
            control.send_wait(wire::SessionMessage {
                payload: Some(Payload::Ping(wire::Ping { timestamp_us: nonce, ..Default::default() })),
            }).await.unwrap();
            tokio::time::timeout(Duration::from_secs(1), async {
                loop {
                    if matches!(viewer.recv_control().await.unwrap().payload, Some(Payload::Pong(pong)) if pong.timestamp_us == nonce) {
                        break;
                    }
                }
            }).await.expect("control pong with the video window full and the host driver waiting");
            assert!(futures::poll!(&mut write).is_pending());

            ready.notify_one();
            let (sent, received) = tokio::join!(&mut write, video_rx.recv());
            sent.unwrap();
            assert_eq!(received.unwrap(), frame);
            viewer.close(CloseReason::Normal).await.unwrap();
            viewer.shutdown().await;
        };
        let (host, ()) = tokio::join!(host.run(), exercise);
        assert_eq!(host.unwrap(), SessionEnd::Closed(CloseReason::Normal));
    }).await.expect("loopback session completes");
}

#[test]
fn unopened_feature_receive_halves_can_be_dropped_outside_the_runtime() {
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap();
    let (pair, first, second) = runtime.block_on(async {
        let mut pair = pair(Default::default()).await;
        let (host, viewer) = authenticate(
            &mut pair,
            policy(false),
            &Default::default(),
            &Default::default(),
            &[Permission::View],
        )
        .await;
        host.unwrap();
        viewer.unwrap();
        let first = pair.viewer.open_channel(ChannelKind::Chat).await.unwrap();
        let second = pair.viewer.open_channel(ChannelKind::Chat).await.unwrap();
        (pair, first, second)
    });
    drop(first);
    drop(runtime);
    drop(second);
    drop(pair);
}

struct SharedLink(Arc<dyn Link>);
#[async_trait]
impl Link for SharedLink {
    async fn open_stream(&self) -> kd_transport::Result<(BoxSendStream, BoxRecvStream)> {
        self.0.open_stream().await
    }
    async fn accept_stream(&self) -> kd_transport::Result<(BoxSendStream, BoxRecvStream)> {
        self.0.accept_stream().await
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

#[tokio::test]
async fn disconnect_terminates_both_drivers_and_releases_input() {
    let (viewer, host) = memory_link_pair(MemoryOptions::default()).unwrap();
    let host_wire: Arc<dyn Link> = Arc::from(host);
    let mut pair = pair_on(
        viewer,
        Box::new(SharedLink(host_wire.clone())),
        &mut kd_crypto::MemoryKnownPeers::new(),
    )
    .await;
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
    let (host, _) = HostSession::new(
        pair.host,
        resources(actions.clone(), 320, 180),
        Box::new(host_ui),
    )
    .unwrap();
    let (viewer, handle, mut frames) = ViewerSession::new(pair.viewer).unwrap();
    let exercise = async {
        let displays = handle.wait_displays().await.unwrap();
        handle
            .select_display(displays.displays[0].id)
            .await
            .unwrap();
        frames.recv().await.unwrap();
        handle
            .send_input(Payload::KeyEvent(wire::KeyEvent {
                usage_code: 4,
                state: 1,
                mode: 1,
                ..Default::default()
            }))
            .await
            .unwrap();
        wait_for(|| !actions.lock().unwrap().is_empty()).await;
        host_wire.close("simulated cable loss");
    };
    let (host, viewer, _) = tokio::time::timeout(Duration::from_secs(10), async {
        tokio::join!(host.run(), viewer.run(), exercise)
    })
    .await
    .unwrap();
    assert!(matches!(host.unwrap(), SessionEnd::Disconnected(_)));
    assert!(matches!(viewer.unwrap(), SessionEnd::Disconnected(_)));
    assert!(actions.lock().unwrap().contains(&Action::Release));
}

#[tokio::test]
async fn recorded_disconnect_survives_an_already_closed_send_queue() {
    let (viewer, host) = memory_link_pair(MemoryOptions::default()).unwrap();
    let host_wire: Arc<dyn Link> = Arc::from(host);
    let mut pair = pair_on(
        viewer,
        Box::new(SharedLink(host_wire.clone())),
        &mut kd_crypto::MemoryKnownPeers::new(),
    )
    .await;
    let host_ui = HostUi::default();
    let (host, viewer) = authenticate(
        &mut pair,
        policy(false),
        &host_ui,
        &ViewerUi::default(),
        &[Permission::View],
    )
    .await;
    host.unwrap();
    viewer.unwrap();
    host_wire.close("simulated cable loss before driver startup");
    wait_for(|| pair.host.active_tasks() == 0 && pair.viewer.active_tasks() == 0).await;
    assert!(matches!(pair.host.end(), SessionEnd::Disconnected(_)));
    assert!(matches!(pair.viewer.end(), SessionEnd::Disconnected(_)));
    let actions = Arc::new(Mutex::new(Vec::new()));
    let (host, _) = HostSession::new(
        pair.host,
        resources(actions.clone(), 320, 180),
        Box::new(host_ui),
    )
    .unwrap();
    let (viewer, _handle, _frames) = ViewerSession::new(pair.viewer).unwrap();
    let (host, viewer) = tokio::time::timeout(Duration::from_secs(5), async {
        tokio::join!(host.run(), viewer.run())
    })
    .await
    .unwrap();
    assert!(matches!(host.unwrap(), SessionEnd::Disconnected(_)));
    assert!(matches!(viewer.unwrap(), SessionEnd::Disconnected(_)));
    assert!(actions.lock().unwrap().contains(&Action::Release));
}

#[tokio::test]
async fn unknown_channel_is_reset_without_closing_control() {
    let (viewer, host) = memory_link_pair(MemoryOptions::default()).unwrap();
    let viewer_wire: Arc<dyn Link> = Arc::from(viewer);
    let mut pair = pair_on(
        Box::new(SharedLink(viewer_wire.clone())),
        host,
        &mut kd_crypto::MemoryKnownPeers::new(),
    )
    .await;
    let (mut sender, mut receiver) = viewer_wire.open_stream().await.unwrap();
    let mut preamble = [0; 12];
    preamble[..8].copy_from_slice(&2_u64.to_be_bytes());
    preamble[8..].copy_from_slice(&999_u32.to_be_bytes());
    sender.write_all(&preamble).await.unwrap();
    sender.flush().await.unwrap();
    let mut byte = [0];
    let read = tokio::time::timeout(Duration::from_secs(2), receiver.read(&mut byte))
        .await
        .unwrap();
    assert!(read.is_err() || read.unwrap() == 0);
    assert_eq!(pair.host.end(), SessionEnd::Open);
    close_pair(&mut pair).await;
}

#[tokio::test]
async fn cancelled_reads_preserve_partial_encrypted_messages() {
    let mut pair = pair(MemoryOptions {
        one_way_latency: Duration::from_millis(10),
        ..Default::default()
    })
    .await;
    let (sender, _receiver) = pair.viewer.open_channel(ChannelKind::Input).await.unwrap();
    let (_, _sender, mut receiver) = pair.host.accept_channel().await.unwrap();
    let expected = wire::SessionMessage {
        payload: Some(Payload::TextInput(wire::TextInput {
            text: "z".repeat(200_000),
        })),
    };
    let sent = sender.send_wait(expected.clone());
    let receive = async {
        let mut cancelled = 0;
        loop {
            if let Ok(message) =
                tokio::time::timeout(Duration::from_millis(1), receiver.recv()).await
            {
                return (message.unwrap(), cancelled);
            }
            cancelled += 1;
        }
    };
    let (sent, received) = tokio::time::timeout(Duration::from_secs(5), async {
        tokio::join!(sent, receive)
    })
    .await
    .unwrap();
    sent.unwrap();
    assert_eq!(received.0, expected);
    assert!(received.1 > 0);
    close_pair(&mut pair).await;
}

#[tokio::test]
async fn cancelling_authentication_closes_the_link_and_joins_its_tasks() {
    let mut pair = pair(MemoryOptions::default()).await;
    let host_ui = HostUi::default();
    let auth = pair.host.authenticate_host(
        kd_session::runtime::host_hello(&kd_session::runtime::RegistryEncoderFactory),
        policy(false),
        &host_ui,
    );
    assert!(
        tokio::time::timeout(Duration::from_millis(20), auth)
            .await
            .is_err()
    );
    tokio::join!(pair.host.shutdown(), pair.viewer.shutdown());
    assert_eq!(pair.host.active_tasks(), 0);
    assert_eq!(pair.viewer.active_tasks(), 0);
    assert!(matches!(pair.viewer.end(), SessionEnd::Disconnected(_)));
}

async fn copy_tapped(
    mut reader: BoxRecvStream,
    mut writer: BoxSendStream,
    tape: Arc<Mutex<Vec<u8>>>,
) -> std::io::Result<()> {
    let mut buffer = [0; 8192];
    loop {
        let count = reader.read(&mut buffer).await?;
        if count == 0 {
            writer.shutdown().await?;
            return Ok(());
        }
        tape.lock().unwrap().extend_from_slice(&buffer[..count]);
        writer.write_all(&buffer[..count]).await?;
        writer.flush().await?;
    }
}

async fn bridge_tapped(
    (send, mut recv): (BoxSendStream, BoxRecvStream),
    peer: &dyn Link,
    tape: Arc<Mutex<Vec<u8>>>,
    order: Option<&Mutex<Vec<u64>>>,
    streams: &mut JoinSet<()>,
) -> kd_transport::Result<()> {
    let (mut peer_send, peer_recv) = peer.open_stream().await?;
    if let Some(order) = order {
        let mut preamble = [0; 12];
        recv.read_exact(&mut preamble).await?;
        peer_send.write_all(&preamble).await?;
        peer_send.flush().await?;
        tape.lock().unwrap().extend_from_slice(&preamble);
        order
            .lock()
            .unwrap()
            .push(u64::from_be_bytes(preamble[..8].try_into().unwrap()));
    }
    streams.spawn(async move {
        let _ = tokio::join!(
            copy_tapped(recv, peer_send, tape.clone()),
            copy_tapped(peer_recv, send, tape)
        );
    });
    Ok(())
}

async fn relay(
    left: Box<dyn Link>,
    right: Box<dyn Link>,
    tape: Arc<Mutex<Vec<u8>>>,
    order: Option<Arc<Mutex<Vec<u64>>>>,
) {
    let mut streams = JoinSet::new();
    let mut delayed = None;
    let mut reordered = false;
    loop {
        tokio::select! {
            incoming = left.accept_stream() => {
                let Ok(stream) = incoming else { break; };
                if bridge_tapped(stream, right.as_ref(), tape.clone(), None, &mut streams).await.is_err() { break; }
            }
            incoming = right.accept_stream() => {
                let Ok(stream) = incoming else { break; };
                if order.is_some() && !reordered {
                    if let Some(first) = delayed.take() {
                        // Forward the second new stream before opening the delayed first one.
                        if bridge_tapped(stream, left.as_ref(), tape.clone(), order.as_deref(), &mut streams).await.is_err() { break; }
                        if bridge_tapped(first, left.as_ref(), tape.clone(), order.as_deref(), &mut streams).await.is_err() { break; }
                        reordered = true;
                    } else {
                        delayed = Some(stream);
                    }
                } else if bridge_tapped(stream, left.as_ref(), tape.clone(), order.as_deref(), &mut streams).await.is_err() { break; }
            }
            packet = left.recv_datagram() => {
                let Ok(packet) = packet else { break; };
                tape.lock().unwrap().extend_from_slice(&packet);
                if right.send_datagram(packet).await.is_err() { break; }
            }
            packet = right.recv_datagram() => {
                let Ok(packet) = packet else { break; };
                tape.lock().unwrap().extend_from_slice(&packet);
                if left.send_datagram(packet).await.is_err() { break; }
            }
            _ = left.closed() => break,
            _ = right.closed() => break,
        }
    }
    left.close("relay stopped");
    right.close("relay stopped");
    streams.abort_all();
    while streams.join_next().await.is_some() {}
}

#[tokio::test]
async fn stable_high_latency_relay_does_not_mix_transport_and_session_rtt() {
    let _ = tracing_subscriber::fmt()
        .with_env_filter(tracing_subscriber::EnvFilter::from_default_env())
        .try_init();
    tokio::time::timeout(Duration::from_secs(30), async {
        let options = MemoryOptions {
            one_way_latency: Duration::from_millis(100),
            bandwidth_limit: Some(2_500_000),
            ..Default::default()
        };
        let (viewer, relay_left) = memory_link_pair(options.clone()).unwrap();
        let (relay_right, host) = memory_link_pair(options).unwrap();
        let relay = tokio::spawn(relay(
            relay_left,
            relay_right,
            Arc::new(Mutex::new(Vec::new())),
            None,
        ));
        let mut pair = pair_on(viewer, host, &mut kd_crypto::MemoryKnownPeers::new()).await;
        // Each transport sees only its own leg; Ping/Pong traverses both legs.
        assert_eq!(pair.host.metrics().rtt, Some(Duration::from_millis(200)));
        let host_ui = HostUi::default();
        let (host, viewer) = authenticate(
            &mut pair,
            policy(false),
            &host_ui,
            &ViewerUi::default(),
            &[Permission::View],
        )
        .await;
        host.unwrap();
        viewer.unwrap();
        let (host, host_handle) = HostSession::new(
            pair.host,
            resources(Arc::new(Mutex::new(Vec::new())), 320, 180),
            Box::new(host_ui),
        )
        .unwrap();
        let (viewer, handle, mut frames) = ViewerSession::new(pair.viewer).unwrap();
        let exercise = async {
            let displays = handle.wait_displays().await.unwrap();
            wait_for(|| host_handle.stats().rtt >= Duration::from_millis(400)).await;
            let sample = host_handle.stats();
            assert_eq!(sample.queue_depth, 0, "{sample:?}");
            assert_eq!(sample.fps, 30, "{sample:?}");
            assert_eq!(sample.bitrate_bps, 4_000_000, "{sample:?}");
            handle
                .select_display(displays.displays[0].id)
                .await
                .unwrap();
            let mut last = -1;
            for _ in 0..30 {
                let frame = frames.recv().await.unwrap();
                assert!(frame.pixels.pts > last);
                last = frame.pixels.pts;
            }
            handle.close(CloseReason::Normal).await.unwrap();
        };
        let (host, viewer, ()) = tokio::join!(host.run(), viewer.run(), exercise);
        assert_eq!(host.unwrap(), SessionEnd::Closed(CloseReason::Normal));
        assert_eq!(viewer.unwrap(), SessionEnd::Closed(CloseReason::Normal));
        relay.await.unwrap();
    })
    .await
    .unwrap();
}

#[tokio::test]
async fn relay_on_two_memory_links_cannot_read_input_plaintext() {
    let (viewer, relay_left) = memory_link_pair(MemoryOptions::default()).unwrap();
    let (relay_right, host) = memory_link_pair(MemoryOptions::default()).unwrap();
    let tape = Arc::new(Mutex::new(Vec::new()));
    let relay = tokio::spawn(relay(relay_left, relay_right, tape.clone(), None));
    let mut pair = pair_on(viewer, host, &mut kd_crypto::MemoryKnownPeers::new()).await;
    let (host, viewer) = authenticate(
        &mut pair,
        policy(true),
        &HostUi::default(),
        &ViewerUi::default(),
        &[Permission::View, Permission::Input],
    )
    .await;
    host.unwrap();
    viewer.unwrap();
    let (sender, _receiver) = pair.viewer.open_channel(ChannelKind::Input).await.unwrap();
    let (_, _sender, mut receiver) = pair.host.accept_channel().await.unwrap();
    let plaintext = "confidential-session-input-42-a-long-unique-marker-hello";
    let expected = wire::SessionMessage {
        payload: Some(Payload::TextInput(wire::TextInput {
            text: plaintext.into(),
        })),
    };
    sender.send_wait(expected.clone()).await.unwrap();
    assert_eq!(receiver.recv().await.unwrap(), expected);
    let position = wire::SessionMessage {
        payload: Some(Payload::CursorPosition(wire::CursorPosition {
            display_id: 1,
            x: 11,
            y: 12,
            external_move: false,
        })),
    };
    pair.host.send_datagram(&position).await.unwrap();
    assert_eq!(pair.viewer.recv_datagram().await.unwrap(), position);
    close_pair(&mut pair).await;
    tokio::time::timeout(Duration::from_secs(3), relay)
        .await
        .unwrap()
        .unwrap();
    let observed = tape.lock().unwrap();
    assert!(observed.len() > plaintext.len());
    assert!(
        !observed
            .windows(plaintext.len())
            .any(|window| window == plaintext.as_bytes())
    );
}

#[tokio::test]
async fn reordered_relay_delivers_early_datagrams_thirty_frames_and_input() {
    tokio::time::timeout(Duration::from_secs(20), async {
        let (viewer, relay_left) = memory_link_pair(MemoryOptions::default()).unwrap();
        let (relay_right, host) = memory_link_pair(MemoryOptions::default()).unwrap();
        let order = Arc::new(Mutex::new(Vec::new()));
        let relay = tokio::spawn(relay(
            relay_left,
            relay_right,
            Arc::new(Mutex::new(Vec::new())),
            Some(order.clone()),
        ));
        let mut pair = pair_on(viewer, host, &mut kd_crypto::MemoryKnownPeers::new()).await;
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
        let (host, _) = HostSession::new(
            pair.host,
            resources(actions.clone(), 320, 180),
            Box::new(host_ui),
        )
        .unwrap();
        let (viewer, handle, mut frames) = ViewerSession::new(pair.viewer).unwrap();
        let mut events = handle.subscribe();
        let exercise = async {
            let list = handle.wait_displays().await.unwrap();
            let id = list.displays[0].id;
            // Cursor datagrams must work while the reliable Cursor stream is held back.
            loop {
                if let SessionEvent::CursorPosition(position) = events.recv().await.unwrap() {
                    assert_eq!((position.display_id, position.x, position.y), (id, 17, 23));
                    break;
                }
            }
            assert!(order.lock().unwrap().is_empty());
            handle.select_display(id).await.unwrap();
            let mut last = None;
            for _ in 0..30 {
                let frame = frames.recv().await.unwrap();
                assert_eq!((frame.pixels.width, frame.pixels.height), (320, 180));
                assert!(last.is_none_or(|pts| frame.pixels.pts > pts));
                frame.pixels.as_raw().validate().unwrap();
                last = Some(frame.pixels.pts);
            }
            assert_eq!(*order.lock().unwrap(), [3, 1]);
            handle
                .send_input(Payload::TextInput(wire::TextInput {
                    text: "input through reordered relay".into(),
                }))
                .await
                .unwrap();
            wait_for(|| {
                actions
                    .lock()
                    .unwrap()
                    .contains(&Action::Text("input through reordered relay".into()))
            })
            .await;
            handle.close(CloseReason::Normal).await.unwrap();
        };
        let (host, viewer, _) = tokio::join!(host.run(), viewer.run(), exercise);
        assert_eq!(host.unwrap(), SessionEnd::Closed(CloseReason::Normal));
        assert_eq!(viewer.unwrap(), SessionEnd::Closed(CloseReason::Normal));
        assert!(actions.lock().unwrap().contains(&Action::Release));
        relay.await.unwrap();
    })
    .await
    .unwrap();
}

#[path = "support/cancel_open.rs"]
mod cancel_open;

#[tokio::test]
async fn cancelled_open_at_every_wait_preserves_video_and_input() {
    let (viewer, host) = memory_link_pair(MemoryOptions::default()).unwrap();
    let viewer_gate = Arc::new(cancel_open::Gate::default());
    let host_gate = Arc::new(cancel_open::Gate::default());
    let mut pair = pair_on(
        Box::new(cancel_open::GatedLink {
            link: viewer,
            gate: viewer_gate.clone(),
        }),
        Box::new(cancel_open::GatedLink {
            link: host,
            gate: host_gate.clone(),
        }),
        &mut kd_crypto::MemoryKnownPeers::new(),
    )
    .await;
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
    for (controller, expected) in [
        (true, ChannelKind::Input),
        (false, ChannelKind::Video),
        (false, ChannelKind::Cursor),
        (true, ChannelKind::File),
        (true, ChannelKind::Clipboard),
        (true, ChannelKind::Chat),
        (true, ChannelKind::Terminal),
        (true, ChannelKind::Tunnel),
    ] {
        let (opener, peer, gate) = if controller {
            (&pair.viewer, &pair.host, &viewer_gate)
        } else {
            (&pair.host, &pair.viewer, &host_gate)
        };
        for (stage, after_completion) in [(1, false), (2, false), (3, false), (4, false), (4, true)]
        {
            gate.arm(stage);
            let mut opening = Box::pin(opener.open_channel(expected));
            tokio::select! {biased;result=&mut opening=>panic!("opening passed gate: {}",result.is_ok()),_=gate.entered.notified()=>{}}
            if stage == 1 {
                let mut waiting = Box::pin(opener.open_channel(expected));
                assert!(futures::poll!(&mut waiting).is_pending());
                drop(waiting);
            }
            if after_completion {
                gate.release();
                gate.completed.notified().await;
            }
            drop(opening);
            gate.release();
            let (kind, sender, mut receiver) =
                tokio::time::timeout(Duration::from_secs(3), peer.accept_channel())
                    .await
                    .unwrap()
                    .unwrap();
            assert_eq!(kind, expected);
            let (finished, received) = tokio::time::timeout(Duration::from_secs(3), async {
                tokio::join!(sender.finish(), receiver.recv())
            })
            .await
            .unwrap();
            finished.unwrap();
            assert!(matches!(received, Err(kd_session::Error::EmptyChannel)));
            assert_eq!(pair.viewer.end(), SessionEnd::Open);
            assert_eq!(pair.host.end(), SessionEnd::Open);
        }
    }
    let actions = Arc::new(Mutex::new(Vec::new()));
    let (host, _) = HostSession::new(
        pair.host,
        resources(actions.clone(), 320, 180),
        Box::new(host_ui),
    )
    .unwrap();
    let (viewer, handle, mut frames) = ViewerSession::new(pair.viewer).unwrap();
    let exercise = async {
        let displays = handle.wait_displays().await.unwrap();
        handle
            .select_display(displays.displays[0].id)
            .await
            .unwrap();
        let mut previous = -1;
        for index in 0..30 {
            let frame = frames.recv().await.unwrap();
            assert!(frame.pixels.pts > previous);
            previous = frame.pixels.pts;
            let text = format!("after cancellation {index}");
            handle
                .send_input(Payload::TextInput(wire::TextInput { text: text.clone() }))
                .await
                .unwrap();
            wait_for(|| {
                actions
                    .lock()
                    .unwrap()
                    .contains(&Action::Text(text.clone()))
            })
            .await;
        }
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
async fn cancelling_feature_open_during_active_video_keeps_input_and_frames_flowing() {
    use kd_session::runtime::{FeatureEvent, FeatureOptions};
    let root = tempfile::tempdir().unwrap();
    let (viewer, host) = memory_link_pair(MemoryOptions::default()).unwrap();
    let gate = Arc::new(cancel_open::Gate::default());
    let mut pair = pair_on(
        Box::new(cancel_open::GatedLink {
            link: viewer,
            gate: gate.clone(),
        }),
        host,
        &mut kd_crypto::MemoryKnownPeers::new(),
    )
    .await;
    let host_ui = HostUi::default();
    let auth = policy(true);
    let grants = vec![
        Permission::View,
        Permission::Input,
        Permission::FileRead,
        Permission::FileWrite,
    ];
    auth.lock().unwrap().permissions = grants.clone();
    let (host, viewer) =
        authenticate(&mut pair, auth, &host_ui, &ViewerUi::default(), &grants).await;
    host.unwrap();
    viewer.unwrap();
    let actions = Arc::new(Mutex::new(Vec::new()));
    let (host, _) = HostSession::new(
        pair.host,
        resources(actions.clone(), 320, 180),
        Box::new(host_ui),
    )
    .unwrap();
    let (host, host_features) = host.with_features(FeatureOptions {
        file_root: Some(root.path().into()),
        ..Default::default()
    });
    let mut events = host_features.subscribe();
    let (viewer, handle, mut frames) = ViewerSession::new(pair.viewer).unwrap();
    let (viewer, features) = viewer.with_features(FeatureOptions::default());
    let exercise = async {
        let displays = handle.wait_displays().await.unwrap();
        handle
            .select_display(displays.displays[0].id)
            .await
            .unwrap();
        let mut previous = frames.recv().await.unwrap().pixels.pts;
        for (stage, completed) in [(1, false), (2, false), (3, false), (4, false), (4, true)] {
            gate.arm(stage);
            let mut opening = Box::pin(features.files(root.path()));
            tokio::select! {biased;result=&mut opening=>panic!("file opener missed gate: {}",result.is_ok()),_=gate.entered.notified()=>{}}
            if completed {
                gate.release();
                gate.completed.notified().await;
            }
            drop(opening);
            let frame = frames.recv().await.unwrap();
            assert!(frame.pixels.pts > previous);
            previous = frame.pixels.pts;
            let text = format!("input during cancelled open {stage}/{completed}");
            handle
                .send_input(Payload::TextInput(wire::TextInput { text: text.clone() }))
                .await
                .unwrap();
            wait_for(|| {
                actions
                    .lock()
                    .unwrap()
                    .contains(&Action::Text(text.clone()))
            })
            .await;
            gate.release();
            loop {
                if matches!(events.recv().await.unwrap(), FeatureEvent::Error(_)) {
                    break;
                }
            }
        }
        for index in 0..30 {
            let frame = frames.recv().await.unwrap();
            assert!(frame.pixels.pts > previous);
            previous = frame.pixels.pts;
            let text = format!("continued input {index}");
            handle
                .send_input(Payload::TextInput(wire::TextInput { text: text.clone() }))
                .await
                .unwrap();
            wait_for(|| {
                actions
                    .lock()
                    .unwrap()
                    .contains(&Action::Text(text.clone()))
            })
            .await;
        }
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
async fn abandoned_empty_media_channels_do_not_replace_active_input_or_video() {
    let (viewer, host) = memory_link_pair(MemoryOptions::default()).unwrap();
    let viewer_wire: Arc<dyn Link> = Arc::from(viewer);
    let host_wire: Arc<dyn Link> = Arc::from(host);
    let mut pair = pair_on(
        Box::new(SharedLink(viewer_wire.clone())),
        Box::new(SharedLink(host_wire.clone())),
        &mut kd_crypto::MemoryKnownPeers::new(),
    )
    .await;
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
    let (host, _) = HostSession::new(
        pair.host,
        resources(actions.clone(), 320, 180),
        Box::new(host_ui),
    )
    .unwrap();
    let (viewer, handle, mut frames) = ViewerSession::new(pair.viewer).unwrap();
    let exercise = async {
        let displays = handle.wait_displays().await.unwrap();
        handle
            .select_display(displays.displays[0].id)
            .await
            .unwrap();
        let mut previous = frames.recv().await.unwrap().pixels.pts;
        handle
            .send_input(Payload::TextInput(wire::TextInput {
                text: "active input".into(),
            }))
            .await
            .unwrap();
        wait_for(|| {
            actions
                .lock()
                .unwrap()
                .contains(&Action::Text("active input".into()))
        })
        .await;
        // Empty streams model an opener that completed its preamble and then
        // abandoned the channel. Reserve fresh role-correct IDs without records.
        for (wire, id, kind) in [
            (&viewer_wire, 100u64, ChannelKind::Input),
            (&host_wire, 101u64, ChannelKind::Video),
            (&host_wire, 103u64, ChannelKind::Cursor),
        ] {
            let (mut send, mut recv) = wire.open_stream().await.unwrap();
            send.write_all(&id.to_be_bytes()).await.unwrap();
            send.write_all(&(kind as u32).to_be_bytes()).await.unwrap();
            send.flush().await.unwrap();
            send.shutdown().await.unwrap();
            let mut discarded = Vec::new();
            let _ = tokio::time::timeout(Duration::from_secs(3), recv.read_to_end(&mut discarded))
                .await
                .unwrap();
            for index in 0..10 {
                let frame = frames.recv().await.unwrap();
                assert!(frame.pixels.pts > previous);
                previous = frame.pixels.pts;
                let text = format!("active stream {id}/{index}");
                handle
                    .send_input(Payload::TextInput(wire::TextInput { text: text.clone() }))
                    .await
                    .unwrap();
                wait_for(|| {
                    actions
                        .lock()
                        .unwrap()
                        .contains(&Action::Text(text.clone()))
                })
                .await;
            }
        }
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
async fn dropping_completed_open_preserves_an_unread_preamble() {
    let (viewer, host) = memory_link_pair(MemoryOptions::default()).unwrap();
    let gate = Arc::new(cancel_open::Gate::default());
    let mut pair = pair_on(
        viewer,
        Box::new(cancel_open::GatedLink {
            link: host,
            gate: gate.clone(),
        }),
        &mut kd_crypto::MemoryKnownPeers::new(),
    )
    .await;
    gate.arm(5);
    let (sender, receiver) = pair.viewer.open_channel(ChannelKind::Input).await.unwrap();
    gate.entered.notified().await;
    sender.finish().await.unwrap();
    drop(sender);
    drop(receiver);
    // A Control round trip orders all earlier physical frames while the peer's
    // preamble reader remains paused. An eager RESET would erase its prefix.
    let ping = wire::SessionMessage {
        payload: Some(Payload::Ping(wire::Ping {
            timestamp_us: 123,
            ..Default::default()
        })),
    };
    pair.viewer
        .control_sender()
        .send_wait(ping.clone())
        .await
        .unwrap();
    assert_eq!(pair.host.recv_control().await.unwrap(), ping);
    gate.release();
    let (_, sender, mut receiver) = pair.host.accept_channel().await.unwrap();
    assert!(matches!(
        receiver.recv().await,
        Err(kd_session::Error::EmptyChannel)
    ));
    sender.finish().await.unwrap();
    assert_eq!(pair.host.end(), SessionEnd::Open);
    assert_eq!(pair.viewer.end(), SessionEnd::Open);
    close_pair(&mut pair).await;
}
