//! Reusable behavioral checks for all link implementations.

use std::{future::Future, io, time::Duration};

use bytes::Bytes;
use futures::future::try_join_all;
use kd_transport::{
    BoxRecvStream, BoxSendStream, Error, Link, MAX_DATAGRAM_SIZE, Result, TransportKind,
};
use tokio::io::{AsyncReadExt, AsyncWriteExt};

/// A connected pair, ordered consistently for every factory invocation.
pub type LinkPair = (Box<dyn Link>, Box<dyn Link>);

/// Runs concurrency, content, flow control, datagram, metrics, and close checks.
///
/// The factory must return a fresh lossless pair each time. Every scenario has a
/// deadline so broken transports fail rather than hanging the test process.
pub async fn run_all<F, Fut>(mut make_pair: F) -> Result<()>
where
    F: FnMut() -> Fut,
    Fut: Future<Output = Result<LinkPair>>,
{
    within(async {
        let (a, b) = make_pair().await?;
        check_metrics(a.as_ref());
        check_metrics(b.as_ref());
        let left = try_join_all((1..=4).map(|tag| initiate(a.as_ref(), tag)));
        let right = try_join_all((5..=8).map(|tag| initiate(b.as_ref(), tag)));
        let accept_left = try_join_all((0..4).map(|_| respond(a.as_ref())));
        let accept_right = try_join_all((0..4).map(|_| respond(b.as_ref())));
        futures::try_join!(left, right, accept_left, accept_right)?;
        a.close("stream checks complete");
        Ok(())
    })
    .await?;
    within(async {
        let (a, b) = make_pair().await?;
        backpressure(a.as_ref(), b.as_ref()).await?;
        backpressure(b.as_ref(), a.as_ref()).await?;
        a.close("backpressure checks complete");
        Ok(())
    })
    .await?;
    within(async {
        let (a, b) = make_pair().await?;
        datagrams(a.as_ref(), b.as_ref()).await?;
        datagrams(b.as_ref(), a.as_ref()).await?;
        a.close("datagram checks complete");
        Ok(())
    })
    .await?;
    within(async {
        let (a, b) = make_pair().await?;
        closure(a.as_ref(), b.as_ref()).await
    })
    .await?;
    within(async {
        let (a, b) = make_pair().await?;
        closure(b.as_ref(), a.as_ref()).await
    })
    .await
}

async fn within(future: impl Future<Output = Result<()>>) -> Result<()> {
    tokio::time::timeout(Duration::from_secs(30), future)
        .await
        .map_err(|_| {
            Error::Io(io::Error::new(
                io::ErrorKind::TimedOut,
                "link conformance scenario timed out",
            ))
        })?
}

fn check_metrics(link: &dyn Link) {
    let metrics = link.metrics();
    if let Some(loss) = metrics.loss_rate {
        assert!((0.0..=1.0).contains(&loss));
    }
    if let Some(rtt) = metrics.rtt {
        assert!(rtt < Duration::from_secs(30));
    }
    if let Some(bandwidth) = metrics.estimated_bandwidth {
        assert!(bandwidth > 0);
    }
    if metrics.kind != TransportKind::Memory {
        let local = metrics.local_addr.expect("local socket address");
        let peer = metrics.peer_addr.expect("peer socket address");
        assert_ne!(local.port(), 0);
        assert_ne!(peer.port(), 0);
    }
    if metrics.kind == TransportKind::Quic {
        assert!(
            link.max_datagram_size()
                .is_some_and(|size| size > 0 && size <= MAX_DATAGRAM_SIZE)
        );
    } else {
        assert_eq!(link.max_datagram_size(), None);
    }
}

fn payload(tag: u8) -> Vec<u8> {
    (0..(1024 * 1024 + usize::from(tag & 15) * 7919))
        .map(|index| (index as u8).wrapping_mul(17).wrapping_add(tag))
        .collect()
}

async fn transfer(
    mut send: BoxSendStream,
    mut recv: BoxRecvStream,
    outgoing: Vec<u8>,
    expected: Vec<u8>,
) -> Result<()> {
    let writer = async {
        send.write_all(&outgoing).await?;
        send.shutdown().await?;
        Ok::<_, Error>(())
    };
    let reader = async {
        let mut received = Vec::new();
        recv.read_to_end(&mut received).await?;
        assert_eq!(received, expected, "stream content changed");
        Ok::<_, Error>(())
    };
    futures::try_join!(writer, reader)?;
    Ok(())
}

async fn initiate(link: &dyn Link, tag: u8) -> Result<()> {
    let (mut send, recv) = link.open_stream().await?;
    // Native QUIC streams become visible to their peer on the first write.
    send.write_u8(tag).await?;
    transfer(send, recv, payload(tag), payload(tag ^ 128)).await
}

async fn respond(link: &dyn Link) -> Result<()> {
    let (send, mut recv) = link.accept_stream().await?;
    let tag = recv.read_u8().await?;
    transfer(send, recv, payload(tag ^ 128), payload(tag)).await
}

async fn backpressure(a: &dyn Link, b: &dyn Link) -> Result<()> {
    let (mut send, mut recv) = a.open_stream().await?;
    send.write_u8(0x73).await?;
    let (mut peer_send, mut peer_recv) = b.accept_stream().await?;
    assert_eq!(peer_recv.read_u8().await?, 0x73);
    let bytes = vec![0x5a; 8 * 1024 * 1024];
    let write = async {
        send.write_all(&bytes).await?;
        send.shutdown().await?;
        Ok::<_, Error>(())
    };
    tokio::pin!(write);
    assert!(
        tokio::time::timeout(Duration::from_millis(100), &mut write)
            .await
            .is_err(),
        "writer completed despite a stalled reader"
    );
    // The stalled stream must not stop an independent stream from progressing.
    let independent = initiate(a, 9);
    let reply = respond(b);
    futures::try_join!(independent, reply)?;
    let read = async {
        let mut received = Vec::new();
        peer_recv.read_to_end(&mut received).await?;
        assert_eq!(received, bytes);
        peer_send.shutdown().await?;
        Ok::<_, Error>(())
    };
    futures::try_join!(write, read)?;
    let mut end = Vec::new();
    recv.read_to_end(&mut end).await?;
    assert!(end.is_empty());
    Ok(())
}

async fn datagrams(a: &dyn Link, b: &dyn Link) -> Result<()> {
    let max = a.max_datagram_size().unwrap_or(MAX_DATAGRAM_SIZE);
    for payload in [
        Bytes::new(),
        Bytes::from_static(b"datagram"),
        Bytes::from(vec![0xa5; max]),
    ] {
        a.send_datagram(payload.clone()).await?;
        assert_eq!(b.recv_datagram().await?, payload);
    }
    assert!(matches!(
        a.send_datagram(Bytes::from(vec![0; MAX_DATAGRAM_SIZE + 1]))
            .await,
        Err(Error::DatagramTooLarge { .. })
    ));
    // Saturating an unreliable queue must not wait for a receiver.
    for _ in 0..1024 {
        a.send_datagram(Bytes::from_static(b"loss is allowed"))
            .await?;
    }
    futures::try_join!(initiate(a, 10), respond(b))?;
    Ok(())
}

async fn closure(a: &dyn Link, b: &dyn Link) -> Result<()> {
    let (mut send, mut recv) = a.open_stream().await?;
    send.write_u8(1).await?;
    let (_peer_send, mut peer_recv) = b.accept_stream().await?;
    peer_recv.read_u8().await?;
    let (mut blocked_send, _blocked_recv) = a.open_stream().await?;
    blocked_send.write_u8(3).await?;
    let (_blocked_peer_send, mut blocked_peer_recv) = b.accept_stream().await?;
    blocked_peer_recv.read_u8().await?;
    let bytes = vec![0x6a; 8 * 1024 * 1024];
    let blocked_write = blocked_send.write_all(&bytes);
    tokio::pin!(blocked_write);
    assert!(
        tokio::time::timeout(Duration::from_millis(100), &mut blocked_write)
            .await
            .is_err()
    );
    let blocked_read = async {
        let mut byte = [0];
        peer_recv.read_exact(&mut byte).await
    };
    let close = async {
        tokio::task::yield_now().await;
        a.close("close conformance");
    };
    let (read, write, ()) = tokio::join!(blocked_read, blocked_write, close);
    assert!(read.is_err(), "pending read did not observe closure");
    assert!(write.is_err(), "pending write did not observe closure");
    futures::join!(a.closed(), b.closed(), a.closed(), b.closed());
    assert!(a.open_stream().await.is_err());
    assert!(b.open_stream().await.is_err());
    assert!(a.accept_stream().await.is_err());
    assert!(b.accept_stream().await.is_err());
    assert!(a.recv_datagram().await.is_err());
    assert!(b.recv_datagram().await.is_err());
    assert!(b.send_datagram(Bytes::new()).await.is_err());
    assert!(send.write_u8(2).await.is_err());
    assert!(recv.read_u8().await.is_err());
    Ok(())
}
