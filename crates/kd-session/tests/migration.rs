#![cfg(feature = "runtime")]

mod support;

use std::{
    io,
    pin::Pin,
    sync::{
        Arc, Mutex,
        atomic::{AtomicBool, Ordering},
    },
    task::{Context, Poll},
    time::Duration,
};

use async_trait::async_trait;
use bytes::Bytes;
use kd_crypto::{DeviceIdentity, MemoryKnownPeers};
use kd_proto::v1::{self as wire, Permission, SessionMessage, session_message::Payload};
use kd_session::{
    HostSession, Role, SecureSession, ViewerSession,
    core::ChannelKind,
    runtime::{ExpectedPeer, PathPreference, SessionEnd, SessionIdentity, TransferEvent},
};
use kd_testkit::{MemoryOptions, memory_link_pair};
use kd_transport::{BoxRecvStream, BoxSendStream, Link, LinkMetrics};
use support::*;

// The video latency assertion measures a controlled migration with concurrent
// file/input load inside that test, without a second bulk-crypto workload.
static SERIAL: tokio::sync::Mutex<()> = tokio::sync::Mutex::const_new(());
use tokio::io::{AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt, ReadBuf};

struct Shared(Arc<dyn Link>);
#[async_trait]
impl Link for Shared {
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

enum ReplacementFault {
    StalledControl,
    FailedControlRead,
    FailedHandshakeFin,
}

struct FaultyReplacement {
    link: Box<dyn Link>,
    opened: AtomicBool,
    fault: ReplacementFault,
}

impl FaultyReplacement {
    fn new(link: Box<dyn Link>, fault: ReplacementFault) -> Self {
        Self {
            link,
            opened: AtomicBool::new(false),
            fault,
        }
    }
}

#[async_trait]
impl Link for FaultyReplacement {
    async fn open_stream(&self) -> kd_transport::Result<(BoxSendStream, BoxRecvStream)> {
        let first = !self.opened.swap(true, Ordering::Relaxed);
        if !first && matches!(self.fault, ReplacementFault::StalledControl) {
            return std::future::pending().await;
        }
        let (send, recv) = self.link.open_stream().await?;
        if first && matches!(self.fault, ReplacementFault::FailedHandshakeFin) {
            return Ok((Box::new(FailedFin(send)), recv));
        }
        if !first && matches!(self.fault, ReplacementFault::FailedControlRead) {
            return Ok((send, Box::new(FailedRead)));
        }
        Ok((send, recv))
    }
    async fn accept_stream(&self) -> kd_transport::Result<(BoxSendStream, BoxRecvStream)> {
        self.link.accept_stream().await
    }
    fn max_datagram_size(&self) -> Option<usize> {
        self.link.max_datagram_size()
    }
    async fn send_datagram(&self, bytes: Bytes) -> kd_transport::Result<()> {
        self.link.send_datagram(bytes).await
    }
    async fn recv_datagram(&self) -> kd_transport::Result<Bytes> {
        self.link.recv_datagram().await
    }
    fn metrics(&self) -> LinkMetrics {
        self.link.metrics()
    }
    fn close(&self, reason: &str) {
        self.link.close(reason);
    }
    async fn closed(&self) {
        self.link.closed().await;
    }
}

struct FailedFin(BoxSendStream);

impl AsyncWrite for FailedFin {
    fn poll_write(
        mut self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        bytes: &[u8],
    ) -> Poll<io::Result<usize>> {
        Pin::new(&mut self.0).poll_write(cx, bytes)
    }
    fn poll_flush(mut self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<io::Result<()>> {
        Pin::new(&mut self.0).poll_flush(cx)
    }
    fn poll_shutdown(self: Pin<&mut Self>, _: &mut Context<'_>) -> Poll<io::Result<()>> {
        Poll::Ready(Err(io::ErrorKind::ConnectionReset.into()))
    }
}

struct FailedRead;

impl AsyncRead for FailedRead {
    fn poll_read(
        self: Pin<&mut Self>,
        _: &mut Context<'_>,
        _: &mut ReadBuf<'_>,
    ) -> Poll<io::Result<()>> {
        Poll::Ready(Err(io::ErrorKind::ConnectionReset.into()))
    }
}

async fn resumable_pair(options: MemoryOptions) -> (Pair, Arc<dyn Link>) {
    let _ = tracing_subscriber::fmt()
        .with_env_filter(tracing_subscriber::EnvFilter::from_default_env())
        .try_init();
    let (a, b) = memory_link_pair(options).unwrap();
    let raw: Arc<dyn Link> = Arc::from(a);
    let a = DeviceIdentity::from_seed([11; 32]);
    let b_id = DeviceIdentity::from_seed([22; 32]);
    let mut viewer_cache = MemoryKnownPeers::new();
    let mut host_cache = MemoryKnownPeers::new();
    let (viewer, host) = tokio::join!(
        SecureSession::establish_resumable(
            Box::new(Shared(raw.clone())),
            Role::Controller,
            SessionIdentity {
                key: &a,
                id: "viewer-one",
                name: "Viewer"
            },
            ExpectedPeer {
                id: "host-one",
                public_key: Some(b_id.public_identity())
            },
            &mut viewer_cache,
            PathPreference::Relay
        ),
        SecureSession::establish_resumable(
            b,
            Role::Device,
            SessionIdentity {
                key: &b_id,
                id: "host-one",
                name: "Host"
            },
            ExpectedPeer {
                id: "viewer-one",
                public_key: Some(a.public_identity())
            },
            &mut host_cache,
            PathPreference::Relay
        ),
    );
    (
        Pair {
            viewer: viewer.unwrap(),
            host: host.unwrap(),
            viewer_cache,
        },
        raw,
    )
}

async fn authenticated(options: MemoryOptions) -> (Pair, Arc<dyn Link>) {
    let (mut pair, raw) = resumable_pair(options).await;
    assert!(pair.viewer.recovery_handle().is_none());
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
    (pair, raw)
}

#[tokio::test(start_paused = true)]
async fn overlay_that_passes_recovery_proof_can_return_to_relay_when_control_fails() {
    for fault in [
        ReplacementFault::StalledControl,
        ReplacementFault::FailedControlRead,
    ] {
        recover_relay_after_overlay_fault(fault).await;
    }
}

async fn recover_relay_after_overlay_fault(fault: ReplacementFault) {
    let (mut pair, _) = authenticated(Default::default()).await;
    let controller = pair.viewer.recovery_handle().unwrap();
    let device = pair.host.recovery_handle().unwrap();
    let mut controller_path = controller.subscribe().unwrap();
    let mut device_path = device.subscribe().unwrap();
    let (candidate, accepted) = memory_link_pair(Default::default()).unwrap();
    let candidate = FaultyReplacement::new(candidate, fault);
    let started = tokio::time::Instant::now();
    let (sent, accepted) = tokio::join!(
        controller.initiate(Box::new(candidate), PathPreference::Overlay),
        device.accept(accepted),
    );
    sent.unwrap();
    accepted.unwrap();
    let stalled = controller.status().unwrap();
    assert_eq!(stalled.preference, PathPreference::Overlay);

    let ping = message(Payload::Ping(wire::Ping {
        timestamp_us: 7,
        ..Default::default()
    }));
    pair.viewer
        .control_sender()
        .send(ping.clone())
        .await
        .unwrap();
    tokio::time::timeout(Duration::from_secs(6), async {
        let (left, right) = tokio::join!(
            controller_path.wait_for(|path| !path.connected),
            device_path.wait_for(|path| !path.connected),
        );
        assert_eq!(left.unwrap().generation, stalled.generation);
        assert_eq!(right.unwrap().generation, stalled.generation);
    })
    .await
    .unwrap();
    assert_eq!(pair.viewer.end(), SessionEnd::Open);
    assert_eq!(pair.host.end(), SessionEnd::Open);

    let (relay, incoming) = memory_link_pair(Default::default()).unwrap();
    let (sent, accepted) = tokio::join!(
        controller.initiate(relay, PathPreference::Relay),
        device.accept(incoming)
    );
    sent.unwrap();
    accepted.unwrap();
    assert_eq!(pair.host.recv_control().await.unwrap(), ping);
    let recovered = controller.status().unwrap();
    assert!(recovered.connected && recovered.generation > stalled.generation);
    assert_eq!(recovered.preference, PathPreference::Relay);
    assert!(started.elapsed() < Duration::from_secs(30));
    close_pair(&mut pair).await;
}

#[tokio::test(start_paused = true)]
async fn recovery_handshake_fin_error_leaves_the_committed_path_live() {
    let (mut pair, _) = authenticated(Default::default()).await;
    let controller = pair.viewer.recovery_handle().unwrap();
    let device = pair.host.recovery_handle().unwrap();
    let (candidate, incoming) = memory_link_pair(Default::default()).unwrap();
    let candidate = FaultyReplacement::new(candidate, ReplacementFault::FailedHandshakeFin);
    let (sent, accepted) = tokio::join!(
        controller.initiate(Box::new(candidate), PathPreference::Overlay),
        device.accept(incoming)
    );
    sent.unwrap();
    accepted.unwrap();
    tokio::time::sleep(Duration::from_secs(6)).await;
    let ping = message(Payload::Ping(wire::Ping {
        timestamp_us: 7,
        ..Default::default()
    }));
    pair.viewer
        .control_sender()
        .send(ping.clone())
        .await
        .unwrap();
    assert_eq!(pair.host.recv_control().await.unwrap(), ping);
    assert!(controller.status().unwrap().connected);
    assert!(device.status().unwrap().connected);
    close_pair(&mut pair).await;
}

#[tokio::test(start_paused = true)]
async fn close_completes_while_the_replacement_commit_is_in_flight() {
    let (pair, _) = authenticated(Default::default()).await;
    let controller = pair.viewer.recovery_handle().unwrap();
    let device = pair.host.recovery_handle().unwrap();
    let mut controller_path = controller.subscribe().unwrap();
    let mut device_path = device.subscribe().unwrap();
    let (candidate, accepted) = memory_link_pair(MemoryOptions {
        one_way_latency: Duration::from_millis(25),
        ..Default::default()
    })
    .unwrap();
    let close = async {
        device_path
            .wait_for(|path| path.generation == 1)
            .await
            .unwrap();
        assert_eq!(controller_path.borrow_and_update().generation, 0);
        pair.viewer.close(wire::CloseReason::Normal).await.unwrap();
        assert_eq!(controller_path.borrow().generation, 1);
    };
    let echo = async {
        loop {
            if let Some(Payload::Close(_)) = pair.host.recv_control().await.unwrap().payload {
                break;
            }
        }
        pair.host.shutdown().await;
        assert_eq!(
            pair.host.end(),
            SessionEnd::Closed(wire::CloseReason::Normal)
        );
    };
    let _ = tokio::join!(
        close,
        echo,
        controller.initiate(candidate, PathPreference::Lan),
        device.accept(accepted)
    );
}

#[tokio::test]
async fn viewer_reports_real_recovery_rounds_and_returns_to_good() {
    use kd_session::runtime::LinkHealth;
    let _serial = SERIAL.lock().await;
    let (pair, old) = authenticated(Default::default()).await;
    let controller = pair.viewer.recovery_handle().unwrap();
    let device = pair.host.recovery_handle().unwrap();
    let (host, _) = HostSession::new(
        pair.host,
        resources(Arc::default(), 320, 180),
        Box::new(HostUi::default()),
    )
    .unwrap();
    let (viewer, handle, _) = ViewerSession::new(pair.viewer).unwrap();
    let exercise = async {
        handle.wait_displays().await.unwrap();
        old.close("test path outage");
        wait_for(|| handle.link_status().health == LinkHealth::Reconnecting).await;
        controller.begin_attempt();
        controller.begin_attempt();
        wait_for(|| handle.link_status().attempt == Some(2)).await;
        let (a, b) = memory_link_pair(Default::default()).unwrap();
        let (a, b) = tokio::join!(
            controller.initiate(a, PathPreference::Lan),
            device.accept(b)
        );
        a.unwrap();
        b.unwrap();
        wait_for(|| handle.link_status().health == LinkHealth::Good).await;
        handle.close(wire::CloseReason::Normal).await.unwrap();
    };
    let (a, b, _) = tokio::time::timeout(Duration::from_secs(10), async {
        tokio::join!(host.run(), viewer.run(), exercise)
    })
    .await
    .unwrap();
    a.unwrap();
    b.unwrap();
}

#[tokio::test(start_paused = true)]
async fn viewer_close_cancels_an_in_flight_recovery() {
    let _serial = SERIAL.lock().await;
    let (pair, old) = authenticated(Default::default()).await;
    let recovery = pair.viewer.recovery_handle().unwrap();
    let mut path = recovery.subscribe().unwrap();
    let (viewer, handle, _) = ViewerSession::new(pair.viewer).unwrap();
    let exercise = async {
        let _input = pair.host.accept_channel().await.unwrap();
        old.close("test path outage");
        path.wait_for(|status| !status.connected).await.unwrap();
        let (candidate, peer) = memory_link_pair(Default::default()).unwrap();
        let request = recovery.initiate(candidate, PathPreference::Lan);
        let close = async {
            let (_send, mut recv) = peer.accept_stream().await.unwrap();
            // Let the recovery start, then leave it waiting for a response.
            recv.read_u8().await.unwrap();
            handle.close(wire::CloseReason::Normal).await.unwrap();
            peer.closed().await;
        };
        let (attempt, ()) = tokio::join!(request, close);
        assert!(matches!(attempt, Err(kd_session::Error::Closed)));
        assert!(recovery.status().is_none());
    };
    let (end, ()) = tokio::time::timeout(Duration::from_millis(500), async {
        tokio::join!(viewer.run(), exercise)
    })
    .await
    .expect("closing cannot wait for the input barrier or the recovery window");
    assert_eq!(end.unwrap(), SessionEnd::Closed(wire::CloseReason::Normal));
    pair.host.shutdown().await;
}

fn message(payload: Payload) -> SessionMessage {
    SessionMessage {
        payload: Some(payload),
    }
}

#[tokio::test(start_paused = true)]
async fn directional_bytes_include_encrypted_streams_and_datagrams_across_migration() {
    let (pair, _) = authenticated(Default::default()).await;
    let viewer = pair.viewer.traffic();
    let host = pair.host.traffic();
    let controller = pair.viewer.recovery_handle().unwrap();
    let device = pair.host.recovery_handle().unwrap();
    let ping = message(Payload::Ping(wire::Ping {
        timestamp_us: 17,
        ..Default::default()
    }));
    let pong = message(Payload::Pong(wire::Pong { timestamp_us: 17 }));
    for generation in 0..2 {
        let before = [
            viewer.bytes_sent(),
            viewer.bytes_received(),
            host.bytes_sent(),
            host.bytes_received(),
        ];
        if generation == 1 {
            let (a, b) = memory_link_pair(Default::default()).unwrap();
            let (a, b) = tokio::join!(
                controller.initiate(a, PathPreference::Public),
                device.accept(b)
            );
            a.unwrap();
            b.unwrap();
            assert_eq!(
                before,
                [
                    viewer.bytes_sent(),
                    viewer.bytes_received(),
                    host.bytes_sent(),
                    host.bytes_received()
                ]
            );
        }
        pair.viewer
            .control_sender()
            .send_wait(ping.clone())
            .await
            .unwrap();
        assert_eq!(pair.host.recv_control().await.unwrap(), ping);
        pair.host.send_datagram(&pong).await.unwrap();
        assert_eq!(pair.viewer.recv_datagram().await.unwrap(), pong);
        let sent = viewer.bytes_sent() - before[0];
        let received = viewer.bytes_received() - before[1];
        assert!(sent >= 20 && received >= 24);
        assert_eq!(host.bytes_received() - before[3], sent);
        assert_eq!(host.bytes_sent() - before[2], received);
        assert_eq!(
            pair.host.transferred_bytes(),
            host.bytes_sent() + host.bytes_received()
        );
        assert_eq!(
            pair.viewer.transferred_bytes(),
            viewer.bytes_sent() + viewer.bytes_received()
        );
    }
}

#[tokio::test]
async fn relay_to_direct_preserves_bidirectional_input_and_file_exactly_once() {
    let _serial = SERIAL.lock().await;
    let (mut pair, old) = authenticated(MemoryOptions {
        one_way_latency: Duration::from_millis(5),
        ..Default::default()
    })
    .await;
    let controller = pair.viewer.recovery_handle().unwrap();
    let device = pair.host.recovery_handle().unwrap();
    let (input, _input_keepalive) = pair.viewer.open_channel(ChannelKind::Input).await.unwrap();
    let (_, _input_reply, mut received_input) = pair.host.accept_channel().await.unwrap();
    let (files, mut file_echo) = pair.viewer.open_channel(ChannelKind::File).await.unwrap();
    let (_, echoes, mut received_files) = pair.host.accept_channel().await.unwrap();
    let send = async {
        for index in 0..180u64 {
            input
                .send_wait(message(Payload::TextInput(wire::TextInput {
                    text: index.to_string(),
                })))
                .await
                .unwrap();
            files
                .send_wait(message(Payload::FileChunk(wire::FileChunk {
                    offset: index * 4096,
                    data: vec![(index % 251) as u8; 4096],
                    ..Default::default()
                })))
                .await
                .unwrap();
            if index % 60 == 59 {
                eprintln!("sent {} records", index + 1);
            }
            tokio::time::sleep(Duration::from_millis(1)).await;
        }
    };
    let receive_input = async {
        for index in 0..180u64 {
            assert_eq!(
                received_input.recv().await.unwrap(),
                message(Payload::TextInput(wire::TextInput {
                    text: index.to_string()
                }))
            );
        }
    };
    let receive_file = async {
        for index in 0..180u64 {
            let chunk = received_files.recv().await.unwrap();
            assert_eq!(
                chunk,
                message(Payload::FileChunk(wire::FileChunk {
                    offset: index * 4096,
                    data: vec![(index % 251) as u8; 4096],
                    ..Default::default()
                }))
            );
            echoes.send(chunk).await.unwrap();
            if index % 60 == 59 {
                eprintln!("received {} file records", index + 1);
            }
        }
    };
    let receive_echo = async {
        for index in 0..180u64 {
            assert_eq!(
                file_echo.recv().await.unwrap(),
                message(Payload::FileChunk(wire::FileChunk {
                    offset: index * 4096,
                    data: vec![(index % 251) as u8; 4096],
                    ..Default::default()
                }))
            );
        }
    };
    let migrate = async {
        tokio::time::sleep(Duration::from_millis(70)).await;
        let (a, b) = memory_link_pair(MemoryOptions::default()).unwrap();
        let (a, b) = tokio::join!(
            controller.initiate(a, PathPreference::Lan),
            device.accept(b)
        );
        a.unwrap();
        b.unwrap();
        eprintln!("replacement handshake complete");
        assert_eq!(controller.status().unwrap().generation, 1);
        assert_eq!(controller.status().unwrap().preference, PathPreference::Lan);
        tokio::time::timeout(Duration::from_secs(1), old.closed())
            .await
            .unwrap();
    };
    tokio::time::timeout(Duration::from_secs(30), async {
        tokio::join!(send, receive_input, receive_file, receive_echo, migrate);
    })
    .await
    .unwrap();
    assert!(
        tokio::time::timeout(Duration::from_millis(30), received_input.recv())
            .await
            .is_err(),
        "input was duplicated"
    );
    assert!(
        tokio::time::timeout(Duration::from_millis(30), received_files.recv())
            .await
            .is_err(),
        "file bytes were duplicated"
    );
    close_pair(&mut pair).await;
    eprintln!("migration: 180 inputs and 737,280 file bytes each direction, no loss or duplicates");
}

#[tokio::test(start_paused = true)]
async fn disconnected_link_resumes_after_ten_seconds_and_expires_at_thirty() {
    let _serial = SERIAL.lock().await;
    let (pair, old) = authenticated(MemoryOptions::default()).await;
    let a = pair.viewer.recovery_handle().unwrap();
    let b = pair.host.recovery_handle().unwrap();
    let (input, _keepalive) = pair.viewer.open_channel(ChannelKind::Input).await.unwrap();
    let (_, _reply, mut receive) = pair.host.accept_channel().await.unwrap();
    old.close("simulated network change");
    for _ in 0..20 {
        tokio::task::yield_now().await;
    }
    assert!(!a.status().unwrap().connected);
    input
        .send(message(Payload::TextInput(wire::TextInput {
            text: "during outage".into(),
        })))
        .await
        .unwrap();
    tokio::time::advance(Duration::from_secs(10)).await;
    assert_eq!(pair.viewer.end(), SessionEnd::Open);
    let (left, right) = memory_link_pair(MemoryOptions::default()).unwrap();
    let new_raw: Arc<dyn Link> = Arc::from(left);
    let (left, right) = tokio::join!(
        a.initiate(Box::new(Shared(new_raw.clone())), PathPreference::Overlay),
        b.accept(right)
    );
    left.unwrap();
    right.unwrap();
    assert_eq!(
        receive.recv().await.unwrap(),
        message(Payload::TextInput(wire::TextInput {
            text: "during outage".into()
        }))
    );
    new_raw.close("second outage");
    for _ in 0..20 {
        tokio::task::yield_now().await;
    }
    tokio::time::advance(Duration::from_secs(29)).await;
    assert_eq!(pair.viewer.end(), SessionEnd::Open);
    tokio::time::advance(Duration::from_secs(1)).await;
    for _ in 0..20 {
        tokio::task::yield_now().await;
    }
    assert!(matches!(pair.viewer.end(), SessionEnd::Disconnected(_)));
    assert!(a.status().is_none());
    tokio::join!(pair.viewer.shutdown(), pair.host.shutdown());
    assert_eq!(pair.viewer.active_tasks(), 0);
    assert_eq!(pair.host.active_tasks(), 0);
    // An expired session cannot be resurrected by a later link.
    let (late, _) = memory_link_pair(MemoryOptions::default()).unwrap();
    assert!(a.initiate(late, PathPreference::Lan).await.is_err());
    eprintln!("recovery: pending input delivered after 10 seconds; session expired at 30 seconds");
}

#[tokio::test]
async fn migrating_to_a_slower_path_relearns_the_end_to_end_rtt_baseline() {
    let _serial = SERIAL.lock().await;
    let (pair, _) = authenticated(MemoryOptions {
        one_way_latency: Duration::from_millis(5),
        ..Default::default()
    })
    .await;
    let controller = pair.viewer.recovery_handle().unwrap();
    let device = pair.host.recovery_handle().unwrap();
    let (host, host_handle) = HostSession::new(
        pair.host,
        resources(Arc::new(Mutex::new(Vec::new())), 320, 180),
        Box::new(HostUi::default()),
    )
    .unwrap();
    let (viewer, handle, mut frames) = ViewerSession::new(pair.viewer).unwrap();
    let exercise = async {
        let displays = handle.wait_displays().await.unwrap();
        // Establish the fast-path baseline before injecting the slower link.
        wait_for(|| {
            let rtt = host_handle.stats().rtt;
            !rtt.is_zero() && rtt < Duration::from_millis(150)
        })
        .await;
        let (a, b) = memory_link_pair(MemoryOptions {
            one_way_latency: Duration::from_millis(200),
            bandwidth_limit: Some(2_500_000),
            ..Default::default()
        })
        .unwrap();
        let (a, b) = tokio::join!(
            controller.initiate(a, PathPreference::Lan),
            device.accept(b)
        );
        a.unwrap();
        b.unwrap();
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
        handle.close(wire::CloseReason::Normal).await.unwrap();
    };
    let (host, viewer, ()) = tokio::time::timeout(Duration::from_secs(30), async {
        tokio::join!(host.run(), viewer.run(), exercise)
    })
    .await
    .unwrap();
    assert_eq!(host.unwrap(), SessionEnd::Closed(wire::CloseReason::Normal));
    assert_eq!(
        viewer.unwrap(),
        SessionEnd::Closed(wire::CloseReason::Normal)
    );
}

#[tokio::test]
async fn recovery_rejects_other_session_and_preserves_working_path() {
    let _serial = SERIAL.lock().await;
    let (mut pair, _) = authenticated(MemoryOptions::default()).await;
    let (mut other, _) = authenticated(MemoryOptions::default()).await;
    let (a, b) = memory_link_pair(MemoryOptions::default()).unwrap();
    let left = pair.viewer.recovery_handle().unwrap();
    let wrong = other.host.recovery_handle().unwrap();
    let (a, b) = tokio::join!(left.initiate(a, PathPreference::Lan), wrong.accept(b));
    assert!(a.is_err());
    assert!(b.is_err());
    assert_eq!(left.status().unwrap().generation, 0);
    assert!(left.status().unwrap().connected);
    let right = pair.host.recovery_handle().unwrap();
    let (a, b) = memory_link_pair(MemoryOptions::default()).unwrap();
    let (a, b) = tokio::join!(left.initiate(a, PathPreference::Lan), right.accept(b));
    a.unwrap();
    b.unwrap();
    assert_eq!(
        left.status().unwrap().generation,
        2,
        "failed attempts also consume a generation"
    );
    // Replaying an old generation cannot replace a live authenticated path.
    let (attacker, candidate) = memory_link_pair(MemoryOptions::default()).unwrap();
    let attack = async {
        let (mut send, _recv) = attacker.open_stream().await.unwrap();
        let mut hello = b"KDR1".to_vec();
        hello.extend_from_slice(&right.id().unwrap());
        hello.extend_from_slice(&2u64.to_be_bytes());
        hello.push(0);
        hello.extend_from_slice(&[0; 32]);
        send.write_all(&hello).await.unwrap();
        send.flush().await.unwrap();
        attacker.closed().await;
    };
    let (_, rejected) = tokio::join!(attack, right.accept(candidate));
    assert!(rejected.is_err());
    // A responder proof is not a valid controller proof, even on the same link.
    let (attacker, candidate) = memory_link_pair(MemoryOptions::default()).unwrap();
    let reflect = async {
        let (mut send, mut recv) = attacker.open_stream().await.unwrap();
        let mut hello = b"KDR1".to_vec();
        hello.extend_from_slice(&right.id().unwrap());
        hello.extend_from_slice(&3u64.to_be_bytes());
        hello.push(0);
        hello.extend_from_slice(&[7; 32]);
        send.write_all(&hello).await.unwrap();
        send.flush().await.unwrap();
        let mut proof = [0; 64];
        recv.read_exact(&mut proof).await.unwrap();
        send.write_all(&proof[32..]).await.unwrap();
        send.flush().await.unwrap();
        attacker.closed().await;
    };
    let (_, rejected) = tokio::join!(reflect, right.accept(candidate));
    assert!(rejected.is_err());
    assert_eq!(right.status().unwrap().generation, 2);
    assert!(right.status().unwrap().connected);
    pair.viewer
        .control_sender()
        .send_wait(message(Payload::Ping(wire::Ping {
            timestamp_us: 17,
            ..Default::default()
        })))
        .await
        .unwrap();
    assert_eq!(
        pair.host.recv_control().await.unwrap(),
        message(Payload::Ping(wire::Ping {
            timestamp_us: 17,
            ..Default::default()
        }))
    );
    close_pair(&mut pair).await;
    close_pair(&mut other).await;
}

#[tokio::test]
async fn video_keyframe_and_real_file_upload_survive_upgrade_with_continuous_input() {
    let _serial = SERIAL.lock().await;
    tokio::task::LocalSet::new().run_until(async {
        let (mut pair, _) = resumable_pair(MemoryOptions { one_way_latency: Duration::from_millis(2), bandwidth_limit: Some(700_000), ..Default::default() }).await;
        let policy = policy(true);
        let permissions = vec![Permission::View, Permission::Input, Permission::FileRead, Permission::FileWrite];
        policy.lock().unwrap().permissions = permissions.clone();
        let host_ui = HostUi::default();
        let (a, b) = authenticate(&mut pair, policy, &host_ui, &ViewerUi::default(), &permissions).await; a.unwrap(); b.unwrap();
        let controller = pair.viewer.recovery_handle().unwrap(); let device = pair.host.recovery_handle().unwrap();
        let actions = Arc::new(Mutex::new(Vec::new()));
        let remote = tempfile::tempdir().unwrap(); let local = tempfile::tempdir().unwrap();
        let bytes: Vec<_> = (0..1_000_000).map(|index| (index % 251) as u8).collect();
        std::fs::write(local.path().join("sample.bin"), &bytes).unwrap();
        let (host, _) = HostSession::new(pair.host, resources(actions.clone(), 320, 180), Box::new(host_ui)).unwrap();
        let (host, _) = host.with_features(kd_session::runtime::FeatureOptions { file_root: Some(remote.path().into()), ..Default::default() });
        let (viewer, handle, mut frames) = ViewerSession::new(pair.viewer).unwrap();
        let (viewer, features) = viewer.with_features(Default::default());
        let exercise = async {
            let inventory = handle.wait_displays().await.unwrap(); handle.select_display(inventory.displays[0].id).await.unwrap();
            for _ in 0..3 { frames.recv().await.unwrap(); }
            eprintln!("runtime: initial video decoded");
            let files = features.files(local.path()).await.unwrap(); let mut events = files.subscribe();
            let job = files.upload(vec!["sample.bin".into()], String::new(), wire::ConflictPolicy::Overwrite).unwrap();
            loop { if matches!(events.recv().await.unwrap(), TransferEvent::Progress(progress) if progress.task_id == job.id && progress.transferred_bytes > 0) { break; } }
            eprintln!("runtime: file upload in progress");
            let input = async {
                for index in 0..100 { handle.send_input(Payload::TextInput(wire::TextInput { text: index.to_string() })).await.unwrap(); tokio::time::sleep(Duration::from_millis(3)).await; }
            };
            let migrate = async {
                tokio::time::sleep(Duration::from_millis(20)).await;
                let before = frames.recv().await.unwrap(); let started = std::time::Instant::now();
                let (a, b) = memory_link_pair(MemoryOptions::default()).unwrap();
                let resume = async {
                    let (a, b) = tokio::join!(controller.initiate(a, PathPreference::Lan), device.accept(b)); a.unwrap(); b.unwrap();
                };
                let presented = async {
                    loop {
                        let frame = frames.recv().await.unwrap();
                        if frame.path_generation == 1 && frame.pixels.pts > before.pixels.pts { break; }
                    }
                    let elapsed = started.elapsed();
                    assert!(elapsed < Duration::from_secs(1), "video recovery took {elapsed:?}");
                    eprintln!("video: decoded new-generation keyframe in {elapsed:?}");
                };
                tokio::join!(resume, presented);
            };
            let completed = async {
                loop { match events.recv().await.unwrap() { TransferEvent::Completed { task_id, .. } if task_id == job.id => break, TransferEvent::Failed { message, .. } => panic!("{message}"), _ => {} } }
            };
            tokio::join!(input, migrate, completed);
            wait_for(|| actions.lock().unwrap().iter().filter(|action| matches!(action, Action::Text(_))).count() == 100).await;
            let texts: Vec<_> = actions.lock().unwrap().iter().filter_map(|action| if let Action::Text(text) = action { Some(text.clone()) } else { None }).collect();
            assert_eq!(texts, (0..100).map(|index| index.to_string()).collect::<Vec<_>>());
            assert_eq!(std::fs::read(remote.path().join("sample.bin")).unwrap(), bytes);
            handle.close(wire::CloseReason::Normal).await.unwrap();
        };
        let (a, b, _) = tokio::time::timeout(Duration::from_secs(30), async { tokio::join!(host.run(), viewer.run(), exercise) }).await.unwrap();
        assert_eq!(a.unwrap(), SessionEnd::Closed(wire::CloseReason::Normal));
        assert_eq!(b.unwrap(), SessionEnd::Closed(wire::CloseReason::Normal));
        eprintln!("runtime migration: 100 exact inputs and a verified 1,000,000-byte file");
    }).await;
}
