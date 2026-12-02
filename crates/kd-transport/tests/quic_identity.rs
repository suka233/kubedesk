use std::{sync::Arc, time::Duration};

use bytes::Bytes;
use kd_transport::{
    Link,
    quic::{QuicEndpoint, QuicOptions},
};
use tokio::{
    io::{AsyncReadExt, AsyncWriteExt},
    net::UdpSocket,
    sync::Notify,
};

fn endpoint(seed: u8) -> QuicEndpoint {
    QuicEndpoint::bind(
        "127.0.0.1:0".parse().unwrap(),
        [seed; 32],
        QuicOptions::default(),
    )
    .unwrap()
}

#[test]
fn binding_without_an_async_runtime_returns_an_error() {
    let result = QuicEndpoint::bind(
        "127.0.0.1:0".parse().unwrap(),
        [32; 32],
        QuicOptions::default(),
    );
    assert!(matches!(result, Err(kd_transport::Error::Io(_))));
}

#[tokio::test]
async fn dual_stack_endpoint_connects_to_and_accepts_ipv4() {
    let dual =
        QuicEndpoint::bind("[::]:0".parse().unwrap(), [30; 32], QuicOptions::default()).unwrap();
    let ipv4 = endpoint(31);
    let dual_address = format!("127.0.0.1:{}", dual.local_addr().unwrap().port())
        .parse()
        .unwrap();
    tokio::time::timeout(Duration::from_secs(5), async {
        for outbound in [true, false] {
            let (a, b) = if outbound {
                tokio::join!(
                    dual.connect(ipv4.local_addr().unwrap(), ipv4.public_key()),
                    ipv4.accept()
                )
            } else {
                tokio::join!(ipv4.connect(dual_address, dual.public_key()), dual.accept())
            };
            let (a, b) = (a.unwrap(), b.unwrap());
            a.send_datagram(Bytes::from_static(b"IPv4 over shared UDP"))
                .await
                .unwrap();
            assert_eq!(
                b.recv_datagram().await.unwrap(),
                b"IPv4 over shared UDP"[..]
            );
            b.send_datagram(Bytes::from_static(b"reply")).await.unwrap();
            assert_eq!(a.recv_datagram().await.unwrap(), b"reply"[..]);
            a.close("test complete");
            b.close("test complete");
        }
    })
    .await
    .unwrap();
}

#[tokio::test]
async fn sparse_quic_traffic_does_not_claim_a_path_bandwidth_estimate() {
    let a = endpoint(33);
    let b = endpoint(34);
    let (a, b) = tokio::time::timeout(Duration::from_secs(5), async {
        tokio::join!(
            a.connect(b.local_addr().unwrap(), b.public_key()),
            b.accept()
        )
    })
    .await
    .unwrap();
    let (a, b) = (a.unwrap(), b.unwrap());
    a.send_datagram(Bytes::from_static(b"small update"))
        .await
        .unwrap();
    assert_eq!(b.recv_datagram().await.unwrap(), b"small update"[..]);
    for link in [&a, &b] {
        let metrics = link.metrics();
        assert!(metrics.rtt.is_some());
        assert!(metrics.loss_rate.is_some());
        assert!(metrics.estimated_bandwidth.is_none());
        let path = link.quic_path_stats().unwrap();
        assert!(path.cwnd > 0);
        assert!((1200..=1452).contains(&path.mtu));
    }
    a.close("test complete");
    b.close("test complete");
}

#[tokio::test]
async fn oversized_probes_do_not_interrupt_a_quic_stream_on_a_small_path() {
    const MAX_UDP_PAYLOAD: usize = 1232;
    let a = endpoint(35);
    let b = endpoint(36);
    let a_address = a.local_addr().unwrap();
    let b_address = b.local_addr().unwrap();
    let relay = UdpSocket::bind("127.0.0.1:0").await.unwrap();
    let relay_address = relay.local_addr().unwrap();
    let oversized = Arc::new(Notify::new());
    let signal = oversized.clone();
    let forwarding = tokio::spawn(async move {
        let mut packet = [0; 2048];
        loop {
            let (len, from) = relay.recv_from(&mut packet).await.unwrap();
            if len > MAX_UDP_PAYLOAD {
                if len == 1326 {
                    signal.notify_one();
                }
                continue;
            }
            let to = if from == a_address {
                b_address
            } else {
                a_address
            };
            relay.send_to(&packet[..len], to).await.unwrap();
        }
    });
    let result = tokio::time::timeout(Duration::from_secs(5), async {
        let (a, b) = tokio::join!(a.connect(relay_address, b.public_key()), b.accept());
        let (a, b) = (a.unwrap(), b.unwrap());
        oversized.notified().await;
        let payload = vec![42; 128 * 1024];
        let send = async {
            let (mut send, mut recv) = a.open_stream().await.unwrap();
            send.write_all(&payload).await.unwrap();
            send.shutdown().await.unwrap();
            assert_eq!(recv.read_u8().await.unwrap(), 7);
        };
        let receive = async {
            let (mut send, mut recv) = b.accept_stream().await.unwrap();
            let mut received = Vec::new();
            recv.read_to_end(&mut received).await.unwrap();
            assert_eq!(received, payload);
            send.write_u8(7).await.unwrap();
            send.shutdown().await.unwrap();
        };
        tokio::join!(send, receive);
        for link in [&a, &b] {
            assert!(usize::from(link.quic_path_stats().unwrap().mtu) <= MAX_UDP_PAYLOAD);
        }
    })
    .await;
    forwarding.abort();
    result.unwrap();
}

#[tokio::test]
async fn wrong_pinned_key_is_rejected() {
    let a = endpoint(10);
    let b = endpoint(11);
    let (outgoing, incoming) = tokio::time::timeout(Duration::from_secs(5), async {
        tokio::join!(a.connect(b.local_addr().unwrap(), [0; 32]), b.accept())
    })
    .await
    .unwrap();
    assert!(outgoing.is_err());
    assert!(incoming.is_err());
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn simultaneous_opens_share_sockets_and_deduplicate_by_initiator_key() {
    let a = endpoint(20);
    let b = endpoint(21);
    let a_address = a.local_addr().unwrap();
    let b_address = b.local_addr().unwrap();
    let (a_out, b_out, a_in, b_in) = tokio::time::timeout(Duration::from_secs(5), async {
        tokio::join!(
            a.connect(b_address, b.public_key()),
            b.connect(a_address, a.public_key()),
            a.accept(),
            b.accept()
        )
    })
    .await
    .unwrap();
    let (a_out, b_out, a_in, b_in) = (a_out.unwrap(), b_out.unwrap(), a_in.unwrap(), b_in.unwrap());
    assert_eq!(a_out.peer_public_key(), b.public_key());
    assert_eq!(a_in.peer_public_key(), b.public_key());
    assert_eq!(b_out.peer_public_key(), a.public_key());
    assert_eq!(b_in.peer_public_key(), a.public_key());
    // Both ends make the same choice: retain the smaller key's outgoing link.
    let (left, right) = if a.public_key() < b.public_key() {
        b_out.close("duplicate connection");
        a_in.close("duplicate connection");
        (a_out, b_in)
    } else {
        a_out.close("duplicate connection");
        b_in.close("duplicate connection");
        (a_in, b_out)
    };
    assert_eq!(left.metrics().local_addr, Some(a_address));
    assert_eq!(left.metrics().peer_addr, Some(b_address));
    assert_eq!(right.metrics().local_addr, Some(b_address));
    assert_eq!(right.metrics().peer_addr, Some(a_address));
    tokio::time::timeout(Duration::from_secs(5), async {
        let local = async {
            let (mut send, mut recv) = left.open_stream().await.unwrap();
            send.write_all(b"simultaneous open").await.unwrap();
            send.shutdown().await.unwrap();
            let mut response = Vec::new();
            recv.read_to_end(&mut response).await.unwrap();
            assert_eq!(response, b"reply");
        };
        let peer = async {
            let (mut send, mut recv) = right.accept_stream().await.unwrap();
            let mut request = Vec::new();
            recv.read_to_end(&mut request).await.unwrap();
            assert_eq!(request, b"simultaneous open");
            send.write_all(b"reply").await.unwrap();
            send.shutdown().await.unwrap();
        };
        tokio::join!(local, peer);
        right
            .send_datagram(Bytes::from_static(b"same socket"))
            .await
            .unwrap();
        assert_eq!(
            left.recv_datagram().await.unwrap(),
            Bytes::from_static(b"same socket")
        );
    })
    .await
    .unwrap();
}
