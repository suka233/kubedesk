use std::{sync::Arc, time::Duration};

use kd_core::{
    Approval, ConnectConfig, ConnectionPath, HostConfig, Node, NodeConfig, ProxyConfig, SessionPath,
};
use kd_crypto::DeviceIdentity;
use kd_proto::v1::{AddressCandidate, Platform};
use kd_rendezvous::{ControlConnection, ServerPin, Transports, discover_with_pin};
use kd_testkit::proxy::{Protocol, TestProxy};
use tokio::{
    net::{TcpSocket, UdpSocket},
    task::LocalSet,
    time::timeout,
};

#[tokio::test]
async fn socks5_and_http_connect_register_and_relay_without_udp() {
    LocalSet::new()
        .run_until(async {
            for protocol in [Protocol::Socks5, Protocol::Http] {
                let directory = tempfile::tempdir().unwrap();
                let udp = UdpSocket::bind("127.0.0.1:0").await.unwrap();
                let trap = udp.local_addr().unwrap();
                let server = kd_server::start(kd_server::Config {
                    data_dir: directory.path().join("server"),
                    http_listen: "127.0.0.1:0".parse().unwrap(),
                    quic_listen: Some("127.0.0.1:0".parse().unwrap()),
                    public_url: "http://127.0.0.1:0".into(),
                    public_quic_address: Some(trap.to_string()),
                    ..Default::default()
                })
                .await
                .unwrap();
                let address = format!("http://{}", server.http_addr);
                let proxy = TestProxy::start(protocol, server.http_addr, true).await;
                let settings: ProxyConfig = proxy.url(Some("user:pass")).parse().unwrap();
                let node = |name| {
                    Node::new(NodeConfig {
                        data_dir: Some(directory.path().join(name)),
                        server: Some(address.clone()),
                        server_key: Some(server.public_key().to_bytes()),
                        listen: trap,
                        proxy: Some(settings.clone()),
                        ..Default::default()
                    })
                    .unwrap()
                };
                let host_node = node("host");
                let viewer = node("viewer");
                assert!(host_node.local_candidates().unwrap().is_empty());
                assert!(viewer.local_addr().is_err());
                assert!(
                    viewer
                        .discover_lan(Duration::from_millis(200))
                        .await
                        .unwrap()
                        .is_empty()
                );
                assert!(
                    viewer
                        .connect_direct(trap, None, ConnectConfig::default())
                        .await
                        .is_err()
                );
                let mut host = host_node
                    .host(HostConfig {
                        id: Some("device-one".into()),
                        approval: Approval::Auto,
                        pattern: true,
                        ..Default::default()
                    })
                    .await
                    .unwrap();
                host.set_lan_discovery(true).unwrap();
                assert_eq!(host.id(), Some("device-one"));
                assert!(
                    viewer
                        .connect(
                            "device-one",
                            ConnectConfig {
                                path: ConnectionPath::DirectOnly,
                                ..Default::default()
                            }
                        )
                        .await
                        .is_err()
                );
                let mut session = timeout(
                    Duration::from_secs(10),
                    viewer.connect("device-one", ConnectConfig::default()),
                )
                .await
                .unwrap()
                .unwrap();
                assert_eq!(session.path(), &SessionPath::RelayWs);
                let frame = timeout(Duration::from_secs(5), session.next_frame())
                    .await
                    .unwrap()
                    .unwrap();
                assert_eq!((frame.pixels.width, frame.pixels.height), (320, 180));
                session.close().await.unwrap();
                let requests = proxy.requests();
                // The two identities share discovery through the same proxy.
                assert_eq!(
                    requests
                        .iter()
                        .filter(|line| line.starts_with("GET /.well-known/kubedesk "))
                        .count(),
                    1
                );
                assert_eq!(
                    requests
                        .iter()
                        .filter(|line| line.starts_with("GET /kd/ws "))
                        .count(),
                    4
                );

                // Another controller observes what the host actually announced and supplies
                // a direct candidate that would receive a QUIC packet if used.
                let (info, _) =
                    discover_with_pin(&address, &mut ServerPin::Manual(server.public_key()))
                        .await
                        .unwrap();
                let observer = ControlConnection::connect(
                    info,
                    Arc::new(DeviceIdentity::generate().unwrap()),
                    Transports::websocket_only(),
                )
                .await
                .unwrap();
                observer
                    .register(None, "Observer", Platform::Unspecified, Vec::new())
                    .await
                    .unwrap();
                let plan = observer
                    .connect_request(
                        "device-one",
                        vec![AddressCandidate {
                            address: trap.ip().to_string(),
                            port: u32::from(trap.port()),
                        }],
                    )
                    .await
                    .unwrap();
                assert!(plan.device_candidates.is_empty());
                assert!(
                    timeout(Duration::from_millis(450), udp.recv_from(&mut [0; 1200]))
                        .await
                        .is_err()
                );
                drop(observer);
                host.stop().await.unwrap();
                drop(viewer);
                drop(host_node);
                server.shutdown().await.unwrap();
            }
        })
        .await;
}

#[tokio::test]
async fn authentication_failure_and_unreachable_proxy_never_try_direct() {
    let directory = tempfile::tempdir().unwrap();
    let server = kd_server::start(kd_server::Config {
        data_dir: directory.path().join("server"),
        http_listen: "127.0.0.1:0".parse().unwrap(),
        quic_listen: Some("127.0.0.1:0".parse().unwrap()),
        public_url: "http://127.0.0.1:0".into(),
        ..Default::default()
    })
    .await
    .unwrap();
    let address = format!("http://{}", server.http_addr);
    let node = |name, proxy| {
        Node::new(NodeConfig {
            data_dir: Some(directory.path().join(name)),
            server: Some(address.clone()),
            server_key: Some(server.public_key().to_bytes()),
            proxy,
            ..Default::default()
        })
        .unwrap()
    };
    assert!(
        !node("direct", None)
            .initialize()
            .await
            .unwrap()
            .device_id
            .is_empty()
    );
    for protocol in [Protocol::Socks5, Protocol::Http] {
        let proxy = TestProxy::start(protocol, server.http_addr, true).await;
        let bad = node(
            "bad-auth",
            Some(proxy.url(Some("user:wrong")).parse().unwrap()),
        );
        let error = bad
            .initialize()
            .await
            .unwrap_err()
            .to_string()
            .to_lowercase();
        assert!(
            error.contains("proxy") && (error.contains("auth") || error.contains("credentials")),
            "{error}"
        );
        assert!(!error.contains("user:wrong"));
        assert!(proxy.requests().is_empty());
        let reserved = TcpSocket::new_v4().unwrap();
        reserved.bind("127.0.0.1:0".parse().unwrap()).unwrap();
        let scheme = match protocol {
            Protocol::Socks5 => "socks5",
            Protocol::Http => "http",
        };
        let url = format!("{scheme}://{}", reserved.local_addr().unwrap());
        let unavailable = node("unreachable", Some(url.parse().unwrap()));
        let error = unavailable.initialize().await.unwrap_err().to_string();
        assert!(error.contains("proxy connection"), "{error}");
    }
    server.shutdown().await.unwrap();
}
