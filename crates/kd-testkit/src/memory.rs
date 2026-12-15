use std::{collections::VecDeque, time::Duration};

use futures::{SinkExt, StreamExt, channel::mpsc};
use kd_transport::{
    Error, Link, LinkMetrics, Result, TransportKind,
    framed::{self, Frame, FrameKind, Role},
};
use tokio::time::Instant;

/// Symmetric link simulation settings. Bandwidth is bytes/s, including frame headers.
#[derive(Clone, Debug, Default)]
pub struct MemoryOptions {
    pub one_way_latency: Duration,
    pub datagram_loss_rate: f64,
    pub bandwidth_limit: Option<u64>,
}

/// Creates two connected, bounded links with optional latency, loss, and bandwidth.
///
/// Only datagrams are dropped. Reliable frames remain ordered. Simulation queues
/// are bounded to 64 frames per stage; stalled readers eventually stall writers.
pub fn memory_link_pair(options: MemoryOptions) -> Result<(Box<dyn Link>, Box<dyn Link>)> {
    if !(0.0..=1.0).contains(&options.datagram_loss_rate) || options.bandwidth_limit == Some(0) {
        return Err(Error::Protocol("invalid memory link options".into()));
    }
    if Instant::now()
        .checked_add(options.one_way_latency)
        .is_none()
    {
        return Err(Error::Protocol("memory latency is too large".into()));
    }
    let (a_out, a_wire) = mpsc::channel(64);
    let (b_out, b_wire) = mpsc::channel(64);
    let (a_in, a_read) = mpsc::channel(64);
    let (b_in, b_read) = mpsc::channel(64);
    tokio::spawn(pump(a_wire, b_in, options.clone()));
    tokio::spawn(pump(b_wire, a_in, options.clone()));
    let metrics = LinkMetrics {
        rtt: Some(options.one_way_latency.saturating_mul(2)),
        loss_rate: Some(options.datagram_loss_rate),
        estimated_bandwidth: options.bandwidth_limit,
        local_addr: None,
        peer_addr: None,
        kind: TransportKind::Memory,
    };
    let a = framed::from_frame_io(
        a_read.map(Ok),
        a_out.sink_map_err(|_| Error::Closed("memory wire closed".into())),
        Role::Client,
        metrics.clone(),
    );
    let b = framed::from_frame_io(
        b_read.map(Ok),
        b_out.sink_map_err(|_| Error::Closed("memory wire closed".into())),
        Role::Server,
        metrics,
    );
    Ok((a, b))
}

async fn pump(
    mut incoming: mpsc::Receiver<Frame>,
    mut outgoing: mpsc::Sender<Frame>,
    options: MemoryOptions,
) {
    let mut pending: VecDeque<(Instant, Frame)> = VecDeque::new();
    let mut wire_free = Instant::now();
    loop {
        let deadline = pending.front().map(|(deadline, _)| *deadline);
        let frame = if let Some(deadline) = deadline {
            tokio::select! {
                frame = incoming.next(), if pending.len() < 64 => frame,
                _ = async {
                    // An already due frame should not wait for the next timer tick.
                    if deadline > Instant::now() {
                        tokio::time::sleep_until(deadline).await;
                    }
                } => {
                    let (_, frame) = pending.pop_front().expect("scheduled frame");
                    if outgoing.send(frame).await.is_err() { return; }
                    continue;
                }
            }
        } else {
            incoming.next().await
        };
        let Some(frame) = frame else {
            return;
        };
        if frame.kind == FrameKind::Datagram && rand::random::<f64>() < options.datagram_loss_rate {
            continue;
        }
        let transmission = options.bandwidth_limit.map_or(Duration::ZERO, |rate| {
            Duration::from_secs_f64((frame.payload.len() + 9) as f64 / rate as f64)
        });
        wire_free = wire_free.max(Instant::now()) + transmission;
        pending.push_back((wire_free + options.one_way_latency, frame));
    }
}

#[cfg(test)]
mod tests {
    use bytes::Bytes;
    use tokio::io::{AsyncReadExt, AsyncWriteExt};

    use super::*;

    #[tokio::test(start_paused = true)]
    async fn zero_latency_frames_do_not_wait_for_a_timer_tick() {
        let (a, b) = memory_link_pair(MemoryOptions::default()).unwrap();
        tokio::time::advance(Duration::from_micros(500)).await;
        let start = Instant::now();

        a.send_datagram(Bytes::from_static(b"frame")).await.unwrap();
        assert_eq!(b.recv_datagram().await.unwrap(), b"frame"[..]);
        assert_eq!(start.elapsed(), Duration::ZERO);
    }

    #[tokio::test(start_paused = true)]
    async fn latency_and_serialized_bandwidth_are_applied() {
        let (a, b) = memory_link_pair(MemoryOptions {
            one_way_latency: Duration::from_millis(50),
            bandwidth_limit: Some(1000),
            ..Default::default()
        })
        .unwrap();
        let start = Instant::now();
        a.send_datagram(Bytes::from(vec![7; 1000])).await.unwrap();
        a.send_datagram(Bytes::from(vec![8; 1000])).await.unwrap();
        assert_eq!(b.recv_datagram().await.unwrap(), Bytes::from(vec![7; 1000]));
        assert!(start.elapsed() >= Duration::from_millis(1059));
        assert_eq!(b.recv_datagram().await.unwrap(), Bytes::from(vec![8; 1000]));
        assert!(start.elapsed() >= Duration::from_millis(2068));
        assert_eq!(a.metrics().estimated_bandwidth, Some(1000));
    }

    #[tokio::test(start_paused = true)]
    async fn total_datagram_loss_preserves_reliable_streams() {
        let (a, b) = memory_link_pair(MemoryOptions {
            datagram_loss_rate: 1.0,
            ..Default::default()
        })
        .unwrap();
        a.send_datagram(Bytes::from_static(b"discard"))
            .await
            .unwrap();
        assert!(
            tokio::time::timeout(Duration::from_millis(100), b.recv_datagram())
                .await
                .is_err()
        );
        let (mut send, mut recv) = a.open_stream().await.unwrap();
        let peer = async {
            let (mut send, mut recv) = b.accept_stream().await.unwrap();
            assert_eq!(recv.read_u8().await.unwrap(), 42);
            send.write_u8(43).await.unwrap();
            send.shutdown().await.unwrap();
        };
        let local = async {
            send.write_u8(42).await.unwrap();
            send.shutdown().await.unwrap();
            assert_eq!(recv.read_u8().await.unwrap(), 43);
        };
        tokio::join!(peer, local);
    }

    #[tokio::test]
    async fn invalid_options_are_rejected() {
        for rate in [f64::NAN, -0.1, 1.1] {
            assert!(
                memory_link_pair(MemoryOptions {
                    datagram_loss_rate: rate,
                    ..Default::default()
                })
                .is_err()
            );
        }
        assert!(
            memory_link_pair(MemoryOptions {
                bandwidth_limit: Some(0),
                ..Default::default()
            })
            .is_err()
        );
    }
}
