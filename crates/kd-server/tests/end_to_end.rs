use std::{sync::Arc, time::Duration};

use base64::{Engine, prelude::BASE64_STANDARD};
use bytes::Bytes;
use kd_crypto::{ChannelType, DeviceIdentity, ServerHandshake, SessionHandshake, StreamPreamble};
use kd_proto::v1::{AddressCandidate, ConnectErrorCode, PeerRole, Platform, RegisterStatus};
use kd_rendezvous::{
    ControlConnection, ControlStatus, Error, Event, ServerInfo, ServerPin, Transports, discover,
    discover_with_pin,
};
use kd_server::{Config, RunningServer};
use kd_transport::{
    Link, TransportKind,
    quic::{QuicEndpoint, QuicOptions},
};
use rustls::pki_types::{CertificateDer, pem::PemObject};
use tokio::io::{AsyncReadExt, AsyncWriteExt};

fn config(dir: &tempfile::TempDir) -> Config {
    Config {
        data_dir: dir.path().to_owned(),
        http_listen: "127.0.0.1:0".parse().unwrap(),
        quic_listen: Some("127.0.0.1:0".parse().unwrap()),
        public_url: "http://127.0.0.1:0".into(),
        ..Config::default()
    }
}

async fn info(server: &RunningServer) -> ServerInfo {
    discover_with_pin(
        &format!("http://{}", server.http_addr),
        &mut ServerPin::Manual(server.public_key()),
    )
    .await
    .unwrap()
    .0
}

fn quic(identity: &DeviceIdentity) -> Transports {
    Transports {
        quic: Some(
            QuicEndpoint::bind(
                "127.0.0.1:0".parse().unwrap(),
                *identity.to_seed(),
                QuicOptions::default(),
            )
            .unwrap(),
        ),
        websocket: false,
        quic_timeout: Duration::from_secs(3),
        websocket_timeout: Duration::from_secs(3),
    }
}

async fn invitation(
    events: &mut tokio::sync::broadcast::Receiver<Event>,
) -> kd_proto::v1::IncomingConnection {
    tokio::time::timeout(Duration::from_secs(5), async {
        loop {
            if let Event::IncomingConnection(incoming) = events.recv().await.unwrap() {
                return incoming;
            }
        }
    })
    .await
    .unwrap()
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn mixed_control_and_relay_streams_datagrams_ownership_and_persistence() {
    tokio::time::timeout(Duration::from_secs(40), async {
        let dir = tempfile::tempdir().unwrap();
        let server = kd_server::start(config(&dir)).await.unwrap();
        let server_key = server.public_key();
        let info = info(&server).await;
        let a_key = Arc::new(DeviceIdentity::generate().unwrap());
        let b_key = Arc::new(DeviceIdentity::generate().unwrap());
        let a = ControlConnection::connect(info.clone(), a_key.clone(), quic(&a_key))
            .await
            .unwrap();
        let mut events = a.events();
        let id = a
            .register(None, "Device A", Platform::Linux, vec![])
            .await
            .unwrap();
        assert_eq!(a.transport_kind(), Some(TransportKind::Quic));
        assert!(a.registration().unwrap().observed_candidate.is_some());
        let b =
            ControlConnection::connect(info.clone(), b_key.clone(), Transports::websocket_only())
                .await
                .unwrap();
        assert_eq!(b.transport_kind(), Some(TransportKind::WebSocket));
        // The public controller API registers automatically.
        let controller_candidate = AddressCandidate {
            address: "192.0.2.10".into(),
            port: 12345,
        };
        let plan = b
            .connect_request(id.to_uppercase(), vec![controller_candidate.clone()])
            .await
            .unwrap();
        let incoming = invitation(&mut events).await;
        assert_eq!(plan.token.len(), 16);
        assert_eq!(incoming.token, plan.token);
        assert_eq!(
            incoming.controller_public_key,
            b_key.public_identity().to_bytes()
        );
        assert_eq!(plan.device_public_key, a_key.public_identity().to_bytes());
        assert!(
            incoming
                .controller_candidates
                .contains(&controller_candidate)
        );
        assert!(!incoming.controller_id.is_empty());
        assert!(
            plan.device_candidates
                .contains(&a.registration().unwrap().observed_candidate.unwrap())
        );
        let (a_link, b_link) = tokio::join!(
            a.relay_bind(&plan.token, PeerRole::Device),
            b.relay_bind(&plan.token, PeerRole::Controller)
        );
        let a_link = Arc::<dyn Link>::from(a_link.unwrap());
        let b_link = Arc::<dyn Link>::from(b_link.unwrap());
        assert_eq!(a_link.metrics().kind, TransportKind::Quic);
        assert_eq!(b_link.metrics().kind, TransportKind::WebSocket);
        let mut data = vec![0; 1024 * 1024 + 37];
        getrandom::getrandom(&mut data).unwrap();
        let data = Arc::new(data);
        let mut flows = tokio::task::JoinSet::new();
        for (sender, receiver) in [
            (b_link.clone(), a_link.clone()),
            (a_link.clone(), b_link.clone()),
        ] {
            for _ in 0..3 {
                let sender = sender.clone();
                let receiver = receiver.clone();
                let data = data.clone();
                flows.spawn(async move {
                    let outgoing = async {
                        let (mut send, mut recv) = sender.open_stream().await.unwrap();
                        send.write_all(&data).await.unwrap();
                        send.shutdown().await.unwrap();
                        let mut echoed = Vec::new();
                        recv.read_to_end(&mut echoed).await.unwrap();
                        assert_eq!(echoed, *data);
                    };
                    let incoming = async {
                        let (mut send, mut recv) = receiver.accept_stream().await.unwrap();
                        let mut received = Vec::new();
                        recv.read_to_end(&mut received).await.unwrap();
                        assert_eq!(received, *data);
                        send.write_all(&received).await.unwrap();
                        send.shutdown().await.unwrap();
                    };
                    tokio::join!(outgoing, incoming);
                });
            }
        }
        while let Some(result) = flows.join_next().await {
            result.unwrap();
        }
        encrypted_session(&a_link, &b_link, &a_key, &b_key).await;
        for (from, to) in [(&a_link, &b_link), (&b_link, &a_link)] {
            for size in [0, 48, 900] {
                let payload = Bytes::from(data[..size].to_vec());
                // Datagram loss is allowed. Retry, preserving byte equality.
                let mut received = None;
                for _ in 0..5 {
                    from.send_datagram(payload.clone()).await.unwrap();
                    if let Ok(result) =
                        tokio::time::timeout(Duration::from_millis(200), to.recv_datagram()).await
                    {
                        received = Some(result.unwrap());
                        break;
                    }
                }
                assert_eq!(received, Some(payload));
            }
        }
        assert!(
            b.relay_bind(&plan.token, PeerRole::Controller)
                .await
                .is_err()
        );
        let wrong = ControlConnection::connect(
            info.clone(),
            Arc::new(DeviceIdentity::generate().unwrap()),
            Transports::websocket_only(),
        )
        .await
        .unwrap();
        assert!(matches!(
            wrong
                .register(Some(id.to_uppercase()), "Other", Platform::Linux, vec![])
                .await,
            Err(Error::RegistrationRejected(RegisterStatus::IdTaken))
        ));
        // Failed claims do not consume the legitimate participants' token.
        let plan = b.connect_request(&id, vec![]).await.unwrap();
        let _ = invitation(&mut events).await;
        assert!(
            wrong
                .relay_bind(&plan.token, PeerRole::Device)
                .await
                .is_err()
        );
        assert!(
            a.relay_bind(&plan.token, PeerRole::Controller)
                .await
                .is_err()
        );
        let (next_a, next_b) = tokio::join!(
            a.relay_bind(&plan.token, PeerRole::Device),
            b.relay_bind(&plan.token, PeerRole::Controller)
        );
        next_a.unwrap().close("test complete");
        next_b.unwrap().close("test complete");
        a_link.close("test complete");
        tokio::time::timeout(Duration::from_secs(3), b_link.closed())
            .await
            .unwrap();
        drop(a);
        drop(b);
        drop(wrong);
        drop(a_link);
        drop(b_link);
        server.shutdown().await.unwrap();
        let server = kd_server::start(config(&dir)).await.unwrap();
        assert_eq!(server.public_key(), server_key);
        let info = self::info(&server).await;
        let a = ControlConnection::connect(info.clone(), a_key, Transports::websocket_only())
            .await
            .unwrap();
        assert_eq!(
            a.register(None, "Device A", Platform::Linux, vec![])
                .await
                .unwrap(),
            id
        );
        let other = ControlConnection::connect(info, b_key, Transports::websocket_only())
            .await
            .unwrap();
        assert!(matches!(
            other
                .register(Some(id), "Other", Platform::Linux, vec![])
                .await,
            Err(Error::RegistrationRejected(RegisterStatus::IdTaken))
        ));
        drop(a);
        drop(other);
        server.shutdown().await.unwrap();
    })
    .await
    .unwrap();
}

async fn packet(send: &mut kd_transport::BoxSendStream, bytes: &[u8]) {
    send.write_u32(bytes.len() as u32).await.unwrap();
    send.write_all(bytes).await.unwrap();
}

async fn take_packet(recv: &mut kd_transport::BoxRecvStream) -> Vec<u8> {
    let length = recv.read_u32().await.unwrap() as usize;
    assert!(length <= 65535);
    let mut bytes = vec![0; length];
    recv.read_exact(&mut bytes).await.unwrap();
    bytes
}

async fn encrypted_session(
    device: &Arc<dyn Link>,
    controller: &Arc<dyn Link>,
    device_key: &DeviceIdentity,
    controller_key: &DeviceIdentity,
) {
    let plaintext = b"example application payload protected between endpoints";
    let device = async {
        let (mut send, mut recv) = device.accept_stream().await.unwrap();
        let mut handshake = SessionHandshake::responder(device_key).unwrap();
        handshake
            .read_message(&take_packet(&mut recv).await)
            .unwrap();
        packet(&mut send, &handshake.write_message(&[]).unwrap()).await;
        handshake
            .read_message(&take_packet(&mut recv).await)
            .unwrap();
        let mut session = handshake.finish().unwrap();
        let mut preamble = [0; 12];
        recv.read_exact(&mut preamble).await.unwrap();
        let (mut seal, mut open) = session
            .accept_stream(StreamPreamble::from_bytes(preamble).unwrap())
            .unwrap();
        let encrypted = take_packet(&mut recv).await;
        assert!(!encrypted.windows(plaintext.len()).any(|w| w == plaintext));
        assert_eq!(open.open(&encrypted).unwrap(), plaintext);
        packet(&mut send, &seal.seal(plaintext).unwrap()).await;
        send.shutdown().await.unwrap();
    };
    let controller = async {
        let (mut send, mut recv) = controller.open_stream().await.unwrap();
        let mut handshake =
            SessionHandshake::initiator(controller_key, Some(device_key.public_identity()))
                .unwrap();
        packet(&mut send, &handshake.write_message(&[]).unwrap()).await;
        handshake
            .read_message(&take_packet(&mut recv).await)
            .unwrap();
        packet(&mut send, &handshake.write_message(&[]).unwrap()).await;
        let mut session = handshake.finish().unwrap();
        let preamble = StreamPreamble::new(0, ChannelType::File);
        let (mut seal, mut open) = session.open_stream(preamble).unwrap();
        send.write_all(preamble.as_bytes()).await.unwrap();
        let encrypted = seal.seal(plaintext).unwrap();
        assert!(!encrypted.windows(plaintext.len()).any(|w| w == plaintext));
        packet(&mut send, &encrypted).await;
        assert_eq!(open.open(&take_packet(&mut recv).await).unwrap(), plaintext);
        send.shutdown().await.unwrap();
    };
    tokio::join!(device, controller);
}

#[tokio::test]
async fn rate_limited_datagrams_do_not_delay_link_shutdown() {
    tokio::time::timeout(Duration::from_secs(10), async {
        let dir = tempfile::tempdir().unwrap();
        let mut config = config(&dir);
        config.relay_bytes_per_second = 1;
        let server = kd_server::start(config).await.unwrap();
        let info = info(&server).await;
        let a_key = Arc::new(DeviceIdentity::generate().unwrap());
        let b_key = Arc::new(DeviceIdentity::generate().unwrap());
        let a = ControlConnection::connect(info.clone(), a_key.clone(), quic(&a_key))
            .await
            .unwrap();
        let id = a
            .register(None, "Device", Platform::Linux, vec![])
            .await
            .unwrap();
        let b = ControlConnection::connect(info, b_key, Transports::websocket_only())
            .await
            .unwrap();
        let plan = b.connect_request(id, vec![]).await.unwrap();
        let (a_link, b_link) = tokio::join!(
            a.relay_bind(&plan.token, PeerRole::Device),
            b.relay_bind(&plan.token, PeerRole::Controller)
        );
        let (a_link, b_link) = (a_link.unwrap(), b_link.unwrap());
        b_link
            .send_datagram(Bytes::from(vec![7; 900]))
            .await
            .unwrap();
        assert_eq!(
            a_link.recv_datagram().await.unwrap(),
            Bytes::from(vec![7; 900])
        );
        // This datagram exceeds the remaining burst budget and waits for tokens.
        b_link
            .send_datagram(Bytes::from(vec![8; 900]))
            .await
            .unwrap();
        assert!(
            tokio::time::timeout(Duration::from_millis(50), a_link.recv_datagram())
                .await
                .is_err()
        );
        b_link.close("test complete");
        tokio::time::timeout(Duration::from_secs(2), a_link.closed())
            .await
            .unwrap();
        drop(a);
        drop(b);
        server.shutdown().await.unwrap();
    })
    .await
    .unwrap();
}

/// A peer can recover a lost relay link, but a stream reset ends its logical
/// stream. When a leg or the whole server goes away, every bridged stream must
/// fail only once its link has closed.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn relay_closes_surviving_legs_before_their_streams() {
    use futures::FutureExt;

    // The old ordering only sometimes let a reset win, so repeat both cases.
    for server_shutdown in [false, true, false, true, false, true] {
        let dir = tempfile::tempdir().unwrap();
        let server = kd_server::start(config(&dir)).await.unwrap();
        let info = info(&server).await;
        let a_key = Arc::new(DeviceIdentity::generate().unwrap());
        let b_key = Arc::new(DeviceIdentity::generate().unwrap());
        let a = ControlConnection::connect(info.clone(), a_key, Transports::websocket_only())
            .await
            .unwrap();
        let id = a
            .register(None, "Device", Platform::Linux, vec![])
            .await
            .unwrap();
        let b = ControlConnection::connect(info, b_key, Transports::websocket_only())
            .await
            .unwrap();
        let plan = b.connect_request(id, vec![]).await.unwrap();
        let (a_link, b_link) = tokio::join!(
            a.relay_bind(&plan.token, PeerRole::Device),
            b.relay_bind(&plan.token, PeerRole::Controller)
        );
        let (a_link, b_link): (Arc<dyn Link>, Arc<dyn Link>) =
            (a_link.unwrap().into(), b_link.unwrap().into());
        let mut streams = Vec::new();
        for _ in 0..8 {
            let (mut b_send, b_recv) = b_link.open_stream().await.unwrap();
            b_send.write_all(b"x").await.unwrap();
            b_send.flush().await.unwrap();
            let (a_send, mut a_recv) = a_link.accept_stream().await.unwrap();
            a_recv.read_exact(&mut [0]).await.unwrap();
            streams.push(((a_send, a_recv), (b_send, b_recv)));
        }
        let mut failures = tokio::task::JoinSet::new();
        let mut lost = Vec::new();
        for ((a_send, mut a_recv), (b_send, mut b_recv)) in streams {
            let link = a_link.clone();
            failures.spawn(async move {
                let _keep = a_send;
                let failed = a_recv.read(&mut [0]).await;
                (failed.is_err(), link.closed().now_or_never().is_some())
            });
            if server_shutdown {
                let link = b_link.clone();
                failures.spawn(async move {
                    let _keep = b_send;
                    let failed = b_recv.read(&mut [0]).await;
                    (failed.is_err(), link.closed().now_or_never().is_some())
                });
            } else {
                // Dropping these first would reset the streams on purpose.
                lost.push((b_send, b_recv));
            }
        }
        if server_shutdown {
            server.shutdown().await.unwrap();
        } else {
            b_link.close("test leg lost");
        }
        let outcomes = tokio::time::timeout(Duration::from_secs(5), failures.join_all())
            .await
            .unwrap();
        assert!(
            outcomes.iter().all(|&outcome| outcome == (true, true)),
            "shutdown={server_shutdown}: (read failed, link closed) {outcomes:?}"
        );
    }
}

#[tokio::test]
async fn discovery_pin_fallback_and_connection_errors() {
    let dir = tempfile::tempdir().unwrap();
    let server = kd_server::start(config(&dir)).await.unwrap();
    let address = server.http_addr.to_string();
    // A bare address probes HTTPS before HTTP.
    let mut info = discover(&address).await.unwrap();
    let mut wrong = ServerPin::Manual(DeviceIdentity::generate().unwrap().public_identity());
    assert!(matches!(
        wrong.verify(&mut info),
        Err(Error::ServerKeyMismatch)
    ));
    assert!(discover(&format!("https://{address}")).await.is_err());
    let status = ServerPin::Tofu(None).verify(&mut info).unwrap();
    assert!(status.first_use);
    let identity = Arc::new(DeviceIdentity::generate().unwrap());
    let native = ControlConnection::connect(
        info.clone(),
        identity.clone(),
        Transports::new(&identity).unwrap(),
    )
    .await
    .unwrap();
    assert_eq!(native.transport_kind(), Some(TransportKind::Quic));
    drop(native);
    let mut transports = quic(&identity);
    transports.websocket = true;
    transports.quic_timeout = Duration::from_millis(100);
    let socket = std::net::UdpSocket::bind("127.0.0.1:0").unwrap();
    info.quic = socket.local_addr().unwrap().to_string();
    let connection = ControlConnection::connect(info.clone(), identity.clone(), transports)
        .await
        .unwrap();
    assert_eq!(connection.transport_kind(), Some(TransportKind::WebSocket));
    assert!(matches!(
        connection.connect_request("absent_id", vec![]).await,
        Err(Error::ConnectRejected(ConnectErrorCode::NotFound))
    ));
    let device = ControlConnection::connect(
        info,
        Arc::new(DeviceIdentity::generate().unwrap()),
        Transports::websocket_only(),
    )
    .await
    .unwrap();
    let id = device
        .register(None, "Device", Platform::Linux, vec![])
        .await
        .unwrap();
    drop(device);
    let mut offline = false;
    for _ in 0..20 {
        if matches!(
            connection.connect_request(&id, vec![]).await,
            Err(Error::ConnectRejected(ConnectErrorCode::Offline))
        ) {
            offline = true;
            break;
        }
        tokio::time::sleep(Duration::from_millis(10)).await;
    }
    assert!(offline);
    let mut health = tokio::net::TcpStream::connect(server.http_addr)
        .await
        .unwrap();
    health
        .write_all(b"GET /healthz HTTP/1.1\r\nHost: example.com\r\nConnection: close\r\n\r\n")
        .await
        .unwrap();
    let mut response = String::new();
    health.read_to_string(&mut response).await.unwrap();
    assert!(response.starts_with("HTTP/1.1 200"));
    assert!(response.ends_with("ok\n"));
    drop(connection);
    server.shutdown().await.unwrap();
}

#[tokio::test]
async fn control_reconnects_and_restores_registration_after_restart() {
    tokio::time::timeout(Duration::from_secs(20), async {
        let dir = tempfile::tempdir().unwrap();
        let server = kd_server::start(config(&dir)).await.unwrap();
        let mut restart = config(&dir);
        restart.http_listen = server.http_addr;
        restart.quic_listen = Some(server.quic_addr);
        let info = info(&server).await;
        let identity = Arc::new(DeviceIdentity::generate().unwrap());
        let connection =
            ControlConnection::connect(info.clone(), identity, Transports::websocket_only())
                .await
                .unwrap();
        let id = connection
            .register(None, "Device", Platform::Linux, vec![])
            .await
            .unwrap();
        let mut events = connection.events();
        let mut status = connection.status();
        connection.reconnect_now();
        connection.network_changed();
        assert!(
            tokio::time::timeout(Duration::from_millis(50), status.changed())
                .await
                .is_err()
        );
        server.shutdown().await.unwrap();
        loop {
            if matches!(events.recv().await.unwrap(), Event::Disconnected) {
                break;
            }
        }
        let retry_at = |status: &ControlStatus| match status {
            ControlStatus::Connecting { retry_at } => *retry_at,
            _ => None,
        };
        let deadline = loop {
            let update = status
                .wait_for(|status| retry_at(status).is_some())
                .await
                .unwrap();
            let deadline = retry_at(&update).unwrap();
            drop(update);
            if deadline.saturating_duration_since(tokio::time::Instant::now())
                > Duration::from_secs(3)
            {
                break deadline;
            }
            status.changed().await.unwrap();
        };
        let server = kd_server::start(restart).await.unwrap();
        connection.reconnect_now();
        tokio::time::timeout_at(deadline, async {
            loop {
                if matches!(events.recv().await.unwrap(), Event::Reconnected) {
                    break;
                }
            }
        })
        .await
        .expect("manual reconnect did not interrupt backoff");
        assert_eq!(connection.registration().unwrap().id, id);
        let controller = ControlConnection::connect(
            info,
            Arc::new(DeviceIdentity::generate().unwrap()),
            Transports::websocket_only(),
        )
        .await
        .unwrap();
        let plan = controller.connect_request(&id, vec![]).await.unwrap();
        assert_eq!(invitation(&mut events).await.token, plan.token);
        drop(controller);
        drop(connection);
        server.shutdown().await.unwrap();
    })
    .await
    .unwrap();
}

#[tokio::test]
async fn quic_rejects_different_tls_and_noise_identities() {
    let dir = tempfile::tempdir().unwrap();
    let server = kd_server::start(config(&dir)).await.unwrap();
    let tls = DeviceIdentity::generate().unwrap();
    let noise = DeviceIdentity::generate().unwrap();
    let endpoint = quic(&tls).quic.unwrap();
    let link = endpoint
        .connect(server.quic_addr, server.public_key().to_bytes())
        .await
        .unwrap();
    let (mut send, mut recv) = link.open_stream().await.unwrap();
    let mut handshake = ServerHandshake::initiator(&noise, server.public_key()).unwrap();
    let message = handshake.write_message(&[]).unwrap();
    send.write_u32(message.len() as u32).await.unwrap();
    send.write_all(&message).await.unwrap();
    assert!(
        tokio::time::timeout(Duration::from_secs(3), recv.read_u32())
            .await
            .unwrap()
            .is_err()
    );
    server.shutdown().await.unwrap();
}

#[tokio::test]
async fn https_serves_configured_certificates_and_system_discovery_rejects_untrusted_roots() {
    let dir = tempfile::tempdir().unwrap();
    let cert = rcgen::generate_simple_self_signed(vec!["127.0.0.1".into()]).unwrap();
    let cert_path = dir.path().join("cert.pem");
    let key_path = dir.path().join("key.pem");
    std::fs::write(&cert_path, cert.cert.pem()).unwrap();
    std::fs::write(&key_path, cert.signing_key.serialize_pem()).unwrap();
    let mut config = config(&dir);
    config.public_url = "https://127.0.0.1:0".into();
    config.tls_cert = Some(cert_path);
    config.tls_key = Some(key_path);
    let server = kd_server::start(config).await.unwrap();
    let url = format!("https://{}/.well-known/kubedesk", server.http_addr);
    assert!(
        discover(&format!("https://{}", server.http_addr))
            .await
            .is_err()
    );
    let mut roots = rustls::RootCertStore::empty();
    roots.add(cert.cert.der().clone()).unwrap();
    let tls = rustls::ClientConfig::builder_with_provider(Arc::new(
        rustls::crypto::ring::default_provider(),
    ))
    .with_safe_default_protocol_versions()
    .unwrap()
    .with_root_certificates(roots)
    .with_no_client_auth();
    let client = reqwest::Client::builder()
        .use_preconfigured_tls(tls)
        .build()
        .unwrap();
    let response = client.get(url).send().await.unwrap();
    assert!(response.status().is_success());
    let document: serde_json::Value =
        serde_json::from_slice(&response.bytes().await.unwrap()).unwrap();
    assert!(document.get("tls_binding").is_none());
    assert!(document["ws"].as_str().unwrap().starts_with("wss://"));
    assert!(document["api"].as_str().unwrap().starts_with("https://"));
    let mut info: ServerInfo = serde_json::from_value(document).unwrap();
    ServerPin::Manual(server.public_key())
        .verify(&mut info)
        .unwrap();
    let identity = Arc::new(DeviceIdentity::generate().unwrap());
    // The normal WSS connector also rejects the test-only root.
    assert!(
        ControlConnection::connect(info, identity, Transports::websocket_only())
            .await
            .is_err()
    );
    server.shutdown().await.unwrap();
}

#[tokio::test]
async fn discovery_binds_only_the_server_generated_tls_leaf() {
    let dir = tempfile::tempdir().unwrap();
    let plain = kd_server::start(config(&dir)).await.unwrap();
    let path = "/.well-known/kubedesk";
    assert!(plain.discovery_document().get("tls_binding").is_none());
    tokio::time::timeout(Duration::from_secs(5), plain.shutdown())
        .await
        .unwrap()
        .unwrap();

    let config = Config {
        public_url: "https://127.0.0.1:0".into(),
        tls_self_signed: true,
        ..config(&dir)
    };
    let server = kd_server::start(config.clone()).await.unwrap();
    let saved = CertificateDer::from_pem_file(dir.path().join("tls-self-signed.pem")).unwrap();
    let mut roots = rustls::RootCertStore::empty();
    roots.add(saved.clone()).unwrap();
    let tls = rustls::ClientConfig::builder_with_provider(Arc::new(
        rustls::crypto::ring::default_provider(),
    ))
    .with_safe_default_protocol_versions()
    .unwrap()
    .with_root_certificates(roots)
    .with_no_client_auth();
    let client = reqwest::Client::builder()
        .use_preconfigured_tls(tls)
        .tls_info(true)
        .timeout(Duration::from_secs(5))
        .build()
        .unwrap();
    let response = client
        .get(format!("https://{}{path}", server.http_addr))
        .send()
        .await
        .unwrap();
    let leaf = response
        .extensions()
        .get::<reqwest::tls::TlsInfo>()
        .unwrap()
        .peer_certificate()
        .unwrap();
    assert_eq!(leaf, saved.as_ref());
    let (_, cert) = x509_parser::parse_x509_certificate(leaf).unwrap();
    let spki = ring::digest::digest(&ring::digest::SHA256, cert.public_key().raw);
    let document: serde_json::Value =
        serde_json::from_slice(&response.bytes().await.unwrap()).unwrap();
    let binding = &document["tls_binding"];
    let decode =
        |value: &serde_json::Value| BASE64_STANDARD.decode(value.as_str().unwrap()).unwrap();
    assert_eq!(decode(&binding["spki_sha256"]), spki.as_ref());
    let mut message = b"kubedesk-tls-binding-v1\0".to_vec();
    message.extend_from_slice(spki.as_ref());
    ring::signature::UnparsedPublicKey::new(
        &ring::signature::ED25519,
        decode(&document["server_key"]),
    )
    .verify(&message, &decode(&binding["signature"]))
    .unwrap();
    server.shutdown().await.unwrap();

    let restarted = kd_server::start(config).await.unwrap();
    assert_eq!(restarted.discovery_document()["tls_binding"], *binding);
    tokio::time::timeout(Duration::from_secs(5), restarted.shutdown())
        .await
        .unwrap()
        .unwrap();
}
