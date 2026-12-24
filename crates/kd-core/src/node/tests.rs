use super::*;

const DEFAULT_SERVER: &str = "https://example.com";
const OTHER_SERVER: &str = "https://192.0.2.1";
const EMBEDDED_KEY: &str = "iojj3XQJ8ZX9UtstPLpdcspnCb8dlBIb83SIAbQPb1w=";

fn embedded(default_server: &'static str, server_public_key: &'static str) -> BuildConfig {
    BuildConfig {
        default_server,
        server_public_key,
        ..*build_config()
    }
}

fn key(seed: u8) -> PublicIdentity {
    DeviceIdentity::from_seed([seed; 32]).public_identity()
}

#[test]
fn embedded_address_uses_manual_pin_with_normalized_addresses() {
    for address in [
        DEFAULT_SERVER,
        "HTTPS://EXAMPLE.COM/",
        "https://Example.Com///",
    ] {
        for default in [DEFAULT_SERVER, "HTTPS://EXAMPLE.COM///"] {
            let pin = select_server_pin(
                Some(address),
                None,
                Some(key(2).to_bytes()),
                &embedded(default, EMBEDDED_KEY),
            )
            .unwrap();
            assert!(matches!(pin, ServerPin::Manual(actual) if actual == key(1)));
        }
    }
}

#[test]
fn remembered_server_uses_saved_pin_after_channel_change() {
    let pin = select_server_pin(
        Some(OTHER_SERVER),
        None,
        Some(key(2).to_bytes()),
        &embedded(DEFAULT_SERVER, EMBEDDED_KEY),
    )
    .unwrap();
    assert!(
        matches!(pin, ServerPin::Tofu(Some(actual)) if actual == key(2)),
        "remembered server must retain its saved pin: {pin:?}"
    );
}

#[test]
fn remembered_server_without_saved_pin_uses_tofu_after_channel_change() {
    let pin = select_server_pin(
        Some(OTHER_SERVER),
        None,
        None,
        &embedded(DEFAULT_SERVER, EMBEDDED_KEY),
    )
    .unwrap();
    assert!(matches!(pin, ServerPin::Tofu(None)), "{pin:?}");
}

#[test]
fn explicit_server_uses_its_own_pin_or_tofu() {
    let config = NodeConfig {
        server: Some(OTHER_SERVER.into()),
        ..Default::default()
    };
    for stored in [Some(key(2)), None] {
        let pin = select_server_pin(
            config.server.as_deref(),
            config.server_key,
            stored.map(|key| key.to_bytes()),
            &embedded(DEFAULT_SERVER, EMBEDDED_KEY),
        )
        .unwrap();
        assert!(matches!(pin, ServerPin::Tofu(actual) if actual == stored));
    }
}

#[test]
fn explicit_key_takes_priority_over_embedded_and_saved_pins() {
    for server in [Some(DEFAULT_SERVER), Some(OTHER_SERVER), None] {
        let pin = select_server_pin(
            server,
            Some(key(3).to_bytes()),
            Some(key(2).to_bytes()),
            &embedded(DEFAULT_SERVER, EMBEDDED_KEY),
        )
        .unwrap();
        assert!(matches!(pin, ServerPin::Manual(actual) if actual == key(3)));
    }
}

#[test]
fn builds_without_embedded_keys_keep_existing_pin_behavior() {
    let build = embedded(DEFAULT_SERVER, "");
    for server in [Some(DEFAULT_SERVER), Some(OTHER_SERVER), None] {
        for stored in [Some(key(2)), None] {
            let pin =
                select_server_pin(server, None, stored.map(|key| key.to_bytes()), &build).unwrap();
            assert!(matches!(pin, ServerPin::Tofu(actual) if actual == stored));
            let pin = select_server_pin(server, Some(key(3).to_bytes()), None, &build).unwrap();
            assert!(matches!(pin, ServerPin::Manual(actual) if actual == key(3)));
        }
    }
}

#[test]
fn unrelated_embedded_keys_are_not_decoded() {
    let build = embedded(DEFAULT_SERVER, "invalid base64");
    for server in [Some(OTHER_SERVER), None] {
        let pin = select_server_pin(server, None, None, &build).unwrap();
        assert!(matches!(pin, ServerPin::Tofu(None)));
    }
    let pin =
        select_server_pin(Some(DEFAULT_SERVER), Some(key(3).to_bytes()), None, &build).unwrap();
    assert!(matches!(pin, ServerPin::Manual(actual) if actual == key(3)));
    assert!(select_server_pin(Some(DEFAULT_SERVER), None, None, &build).is_err());
}

fn local_build(address: &str, key: PublicIdentity) -> BuildConfig {
    embedded(
        Box::leak(address.to_owned().into_boxed_str()),
        Box::leak(BASE64_STANDARD.encode(key.as_bytes()).into_boxed_str()),
    )
}

fn node_config(data_dir: std::path::PathBuf, server: Option<&str>) -> NodeConfig {
    NodeConfig {
        data_dir: Some(data_dir),
        server: server.map(str::to_owned),
        listen: "127.0.0.1:0".parse().unwrap(),
        ..Default::default()
    }
}

#[tokio::test]
async fn server_replaces_host_control_without_ending_the_direct_session() {
    use crate::{
        Approval, ConnectConfig, ConnectionPath, HostConfig, HostEvent, Permission, SessionPath,
    };
    use axum::{
        body::{Body, to_bytes},
        extract::ConnectInfo,
        http::Request,
    };
    use kd_rendezvous::Event;
    use tokio::task::LocalSet;
    use tower::ServiceExt;

    const TOKEN: &str = "example-platform-token";
    tokio::time::timeout(
        Duration::from_secs(25),
        LocalSet::new().run_until(async {
            let directory = tempfile::tempdir().unwrap();
            let token = directory.path().join("platform-token");
            std::fs::write(&token, TOKEN).unwrap();
            let server = kd_server::start(kd_server::Config {
                data_dir: directory.path().join("server"),
                http_listen: "127.0.0.1:0".parse().unwrap(),
                quic_listen: Some("127.0.0.1:0".parse().unwrap()),
                public_url: "http://127.0.0.1:0".into(),
                platform_token_file: Some(token),
                ..Default::default()
            })
            .await
            .unwrap();
            let router = server.router();
            let get = async |path: &str| {
                let mut request = Request::builder()
                    .uri(path)
                    .header("Authorization", format!("Bearer {TOKEN}"))
                    .body(Body::empty())
                    .unwrap();
                request.extensions_mut().insert(ConnectInfo(
                    "127.0.0.1:12345".parse::<SocketAddr>().unwrap(),
                ));
                let response = router.clone().oneshot(request).await.unwrap();
                assert_eq!(response.status(), 200);
                let body = to_bytes(response.into_body(), 128 * 1024).await.unwrap();
                serde_json::from_slice::<serde_json::Value>(&body).unwrap()
            };
            let address = format!("http://{}", server.http_addr);
            let host_node =
                Node::new(node_config(directory.path().join("host"), Some(&address))).unwrap();
            let mut host = host_node
                .clone()
                .host(HostConfig {
                    id: Some("device-test".into()),
                    approval: Approval::Auto,
                    pattern: true,
                    ..Default::default()
                })
                .await
                .unwrap();
            let controller = Node::new(node_config(
                directory.path().join("controller"),
                Some(&address),
            ))
            .unwrap();
            let mut session = controller
                .connect(
                    "device-test",
                    ConnectConfig {
                        path: ConnectionPath::DirectOnly,
                        permissions: vec![Permission::Chat],
                        ..Default::default()
                    },
                )
                .await
                .unwrap();
            assert!(matches!(session.path(), SessionPath::Direct(_)));
            let id = session.server_session_id().unwrap();
            session.send_chat("before reconnect").await.unwrap();
            assert_eq!(session.recv_chat().await.unwrap(), "before reconnect");
            let confirmed = get("/api/platform/sessions?active=true").await;
            assert_eq!(confirmed["items"][0]["id"], id);
            assert_eq!(confirmed["items"][0]["confirmed"], true);
            assert_eq!(confirmed["items"][0]["path"], "direct");
            {
                let active_ids = host_node.hosted_session_ids.lock().unwrap();
                assert_eq!(active_ids.len(), 1);
                assert_eq!(
                    active_ids[0].1.lock().unwrap().as_deref(),
                    Some(id.as_str())
                );
            }

            // The server closes only the old host control link when replacing its registration.
            let control = host_node.server_control().await.unwrap();
            let mut events = control.events();
            let (info, _) = kd_rendezvous::discover_with_pin(
                &address,
                &mut ServerPin::Manual(server.public_key()),
            )
            .await
            .unwrap();
            let replacement = ControlConnection::connect(
                info,
                host_node.identity.clone(),
                Transports::websocket_only(),
            )
            .await
            .unwrap();
            replacement
                .register(
                    Some("device-test".into()),
                    "Replacement",
                    Platform::Linux,
                    vec![],
                )
                .await
                .unwrap();
            replacement.disconnect();
            while !matches!(events.recv().await.unwrap(), Event::Disconnected) {}
            while !matches!(events.recv().await.unwrap(), Event::Reconnected) {}

            let active = get("/api/platform/sessions?active=true").await;
            assert_eq!(active["items"], confirmed["items"]);
            assert_eq!(session.server_session_id().as_deref(), Some(id.as_str()));
            session.send_chat("after reconnect").await.unwrap();
            assert_eq!(session.recv_chat().await.unwrap(), "after reconnect");
            assert!(
                !get("/api/platform/events").await["items"]
                    .as_array()
                    .unwrap()
                    .iter()
                    .any(|event| event["type"] == "session.end")
            );

            session.close().await.unwrap();
            loop {
                if let HostEvent::SessionEnded {
                    session_id, reason, ..
                } = host.next_event().await.unwrap()
                {
                    assert_eq!(session_id, id);
                    assert_eq!(reason, "Closed(Normal)");
                    break;
                }
            }
            let ended = loop {
                let sessions = get("/api/platform/sessions?active=false").await;
                if !sessions["items"].as_array().unwrap().is_empty() {
                    break sessions;
                }
                tokio::time::sleep(Duration::from_millis(10)).await;
            };
            assert_eq!(ended["items"][0]["id"], id);
            assert!(!ended["items"][0]["ended_at"].is_null());
            assert!(host_node.hosted_session_ids.lock().unwrap().is_empty());
            assert_eq!(
                get("/api/platform/sessions?active=true").await["items"],
                serde_json::json!([])
            );
            let events = get("/api/platform/events").await;
            let ends: Vec<_> = events["items"]
                .as_array()
                .unwrap()
                .iter()
                .filter(|event| event["type"] == "session.end")
                .collect();
            assert_eq!(ends.len(), 1);
            assert_eq!(ends[0]["session_id"], id);
            assert_eq!(ends[0]["terminated_by"], "peer");

            host.stop().await.unwrap();
            server.shutdown().await.unwrap();
        }),
    )
    .await
    .unwrap();
}

#[tokio::test]
async fn publishing_a_claim_code_reuses_the_registered_control_connection() {
    use kd_rendezvous::ControlStatus;
    use kd_testkit::proxy::{Protocol, TestProxy};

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
    let proxy = TestProxy::start(Protocol::Http, server.http_addr, false).await;
    let address = format!("http://{}", server.http_addr);
    let mut config = node_config(directory.path().join("host"), Some(&address));
    config.server_key = Some(server.public_key().to_bytes());
    config.proxy = Some(proxy.url(None).parse().unwrap());
    let node = Node::new(config).unwrap();
    let id = node.initialize().await.unwrap().device_id;
    let mut status = node.server_control().await.unwrap().status();
    assert!(matches!(
        *status.borrow_and_update(),
        ControlStatus::Connected(TransportKind::WebSocket)
    ));
    let requests = proxy.requests();
    assert!(requests.iter().any(|line| line.starts_with("GET /kd/ws ")));

    let code = node.publish_device_claim_code(&id).await.unwrap();
    assert_eq!(code.len(), 43);
    assert_eq!(proxy.requests(), requests);
    assert!(
        !status.has_changed().unwrap(),
        "the host control link changed"
    );
    server.shutdown().await.unwrap();
}

#[tokio::test]
async fn embedded_pin_is_saved_after_connection_and_survives_channel_change() {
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
    let expected = server.public_key().to_bytes();
    let build = local_build(&address, server.public_key());
    let next_build = embedded(DEFAULT_SERVER, EMBEDDED_KEY);

    for (name, stored) in [
        ("missing", None),
        ("conflicting", Some(key(2).to_bytes())),
        ("matching", Some(expected)),
    ] {
        let data_dir = directory.path().join(name);
        let mut config = node_config(data_dir.clone(), Some(&address));
        config.on_server_trust = Some(Arc::new(|_| panic!("manual pin must not prompt for trust")));
        let device = Node::new(config).unwrap();
        if let Some(stored) = stored {
            let mut state = device.state.lock().unwrap();
            state.settings.server_pins.insert(address.clone(), stored);
            state.save().unwrap();
        }
        device.server_control_with_config(&build).await.unwrap();
        assert_eq!(device.server_public_key().unwrap(), Some(expected));
        let registration = device.initialize().await.unwrap();
        assert!(!registration.server_first_use);
        assert_eq!(
            registration.server_fingerprint,
            Some(server.public_key().fingerprint())
        );
        drop(device);

        let restored = Node::new(node_config(data_dir, None)).unwrap();
        assert_eq!(restored.server_address(), Some(address.as_str()));
        assert_eq!(restored.server_public_key().unwrap(), Some(expected));
        assert!(matches!(
            restored.server_pin(&next_build).unwrap(),
            ServerPin::Tofu(Some(actual)) if actual.to_bytes() == expected
        ));
        restored
            .server_control_with_config(&next_build)
            .await
            .unwrap();
    }

    let mut config = node_config(directory.path().join("explicit"), Some(&address));
    config.server_key = Some(expected);
    let device = Node::new(config).unwrap();
    device
        .server_control_with_config(&local_build(&address, key(2)))
        .await
        .unwrap();
    assert!(device.state.lock().unwrap().settings.server_pins.is_empty());
    drop(device);

    let notices = Arc::new(Mutex::new(Vec::new()));
    let observed = notices.clone();
    let mut config = node_config(directory.path().join("first-use"), Some(&address));
    config.on_server_trust = Some(Arc::new(move |notice| {
        observed.lock().unwrap().push(notice);
    }));
    let device = Node::new(config).unwrap();
    assert!(device.server_public_key().unwrap().is_none());
    device
        .server_control_with_config(&next_build)
        .await
        .unwrap();
    assert_eq!(device.server_public_key().unwrap(), Some(expected));
    device
        .server_control_with_config(&next_build)
        .await
        .unwrap();
    {
        let notices = notices.lock().unwrap();
        assert_eq!(notices.len(), 1);
        assert_eq!(notices[0].address, address);
        assert_eq!(notices[0].fingerprint, server.public_key().fingerprint());
        assert!(!notices[0].self_signed_tls);
    }
    drop(device);
    server.shutdown().await.unwrap();
}

#[tokio::test]
async fn failed_discovery_or_control_does_not_replace_a_stored_pin() {
    let directory = tempfile::tempdir().unwrap();
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let http_addr = listener.local_addr().unwrap();
    let address = format!("http://{http_addr}");
    let document = serde_json::json!({
        "version": 1,
        "server_key": BASE64_STANDARD.encode(key(1).as_bytes()),
        "quic": "127.0.0.1:1",
        "ws": format!("ws://{http_addr}/unavailable"),
        "api": format!("http://{http_addr}/api"),
        "relay": { "quic": "127.0.0.1:1", "ws": format!("ws://{http_addr}/unavailable") }
    });
    let router = axum::Router::new().route(
        "/.well-known/kubedesk",
        axum::routing::get(move || {
            let document = document.clone();
            async move { axum::Json(document) }
        }),
    );
    let task = tokio::spawn(async move { axum::serve(listener, router).await.unwrap() });

    for (name, expected) in [("control", key(1)), ("discovery", key(3))] {
        let data_dir = directory.path().join(name);
        let mut config = node_config(data_dir.clone(), Some(&address));
        config.server_transport = ServerTransport::WebSocket;
        let device = Node::new(config).unwrap();
        {
            let mut state = device.state.lock().unwrap();
            state
                .settings
                .server_pins
                .insert(address.clone(), key(2).to_bytes());
            state.save().unwrap();
        }
        let error = device
            .server_control_with_config(&local_build(&address, expected))
            .await
            .err()
            .expect("connection must fail");
        assert_eq!(
            matches!(
                error,
                Error::Rendezvous(kd_rendezvous::Error::ServerKeyMismatch)
            ),
            name == "discovery"
        );
        assert_eq!(device.server_public_key().unwrap(), Some(key(2).to_bytes()));
        drop(device);
        let restored = Node::new(node_config(data_dir, Some(&address))).unwrap();
        assert_eq!(
            restored.server_public_key().unwrap(),
            Some(key(2).to_bytes())
        );
    }

    let data_dir = directory.path().join("first-use");
    let mut config = node_config(data_dir.clone(), Some(&address));
    config.server_transport = ServerTransport::WebSocket;
    let notified = Arc::new(AtomicBool::new(false));
    let observed = notified.clone();
    config.on_server_trust = Some(Arc::new(move |_| observed.store(true, Ordering::Relaxed)));
    let device = Node::new(config).unwrap();
    assert!(device.server_control().await.is_err());
    assert_eq!(
        (
            device.server_public_key().unwrap(),
            notified.load(Ordering::Relaxed)
        ),
        (None, false),
        "a failed connection must leave first-use trust untouched"
    );
    drop(device);
    let restored = Node::new(node_config(data_dir, Some(&address))).unwrap();
    assert_eq!(restored.server_public_key().unwrap(), None);
    task.abort();
    let _ = task.await;
}

// Immediate TCP rebinding relies on SO_REUSEADDR on Unix.
#[cfg(unix)]
#[tokio::test]
async fn stale_discovery_recovers_after_server_replacement() {
    let directory = tempfile::tempdir().unwrap();
    let loopback = "127.0.0.1:0".parse().unwrap();
    let start_server = |name: &str, http_listen, quic_listen| {
        kd_server::start(kd_server::Config {
            data_dir: directory.path().join(name),
            http_listen,
            quic_listen: Some(quic_listen),
            public_url: "http://127.0.0.1:0".into(),
            ..Default::default()
        })
    };
    let server = start_server("first-server", loopback, loopback)
        .await
        .unwrap();
    let http_addr = server.http_addr;
    let address = format!("http://{http_addr}");
    let first_key = server.public_key();
    let first_quic = server.quic_addr;
    let first = Node::new(node_config(
        directory.path().join("first-device"),
        Some(&address),
    ))
    .unwrap();
    first.initialize().await.unwrap();
    // Reserve the second QUIC port while the server still holds the first.
    let reserved_quic = std::net::UdpSocket::bind(loopback).unwrap();
    let second_quic = reserved_quic.local_addr().unwrap();
    first.disconnect_server().await;
    drop(first);
    server.shutdown().await.unwrap();

    drop(reserved_quic);
    let server = start_server("second-server", http_addr, second_quic)
        .await
        .unwrap();
    let second_key = server.public_key();
    assert_ne!(server.quic_addr, first_quic);
    assert_ne!(second_key, first_key);
    let cached = discover_for_control(&address, None).await.unwrap();
    assert_eq!(cached.public_key().unwrap(), first_key);

    let data_dir = directory.path().join("second-device");
    let notices = Arc::new(Mutex::new(Vec::new()));
    let observed = notices.clone();
    let mut config = node_config(data_dir.clone(), Some(&address));
    config.on_server_trust = Some(Arc::new(move |notice| {
        observed.lock().unwrap().push(notice.fingerprint);
    }));
    let second = Node::new(config).unwrap();
    let registered = second
        .initialize()
        .await
        .expect("registration must recover from the old discovery document");
    assert!(registered.server_first_use);
    assert_eq!(
        second.server_public_key().unwrap(),
        Some(second_key.to_bytes())
    );
    assert_eq!(*notices.lock().unwrap(), [second_key.fingerprint()]);
    drop(second);

    let restored = Node::new(node_config(data_dir, None)).unwrap();
    assert_eq!(
        restored.server_public_key().unwrap(),
        Some(second_key.to_bytes())
    );
    server.shutdown().await.unwrap();
}

#[tokio::test]
async fn embedded_pin_is_persisted_when_retrying_after_a_save_error() {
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
    let build = local_build(&address, server.public_key());
    let data_dir = directory.path().join("device");
    let device = Node::new(node_config(data_dir.clone(), Some(&address))).unwrap();
    let temporary = data_dir.join(".settings.tmp");
    std::fs::create_dir(&temporary).unwrap();
    assert!(matches!(
        device.server_control_with_config(&build).await,
        Err(Error::Io(_))
    ));
    assert!(device.control.lock().await.is_none());
    std::fs::remove_dir(temporary).unwrap();
    device.server_control_with_config(&build).await.unwrap();
    drop(device);

    let restored = Node::new(node_config(data_dir, Some(&address))).unwrap();
    assert_eq!(
        restored.server_public_key().unwrap(),
        Some(server.public_key().to_bytes())
    );
    drop(restored);
    server.shutdown().await.unwrap();
}

#[tokio::test]
async fn quic_recovery_clears_preferences_and_keeps_the_active_relay() {
    use kd_proto::v1::PeerRole;

    tokio::time::timeout(Duration::from_secs(10), async {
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
        let node = |name: &str| {
            let mut config = node_config(directory.path().join(name), Some(&address));
            config.server_key = Some(server.public_key().to_bytes());
            Node::new(config).unwrap()
        };
        let host = node("host");
        let viewer = node("viewer");
        let mut info = discover_for_control(&address, None).await.unwrap();
        ServerPin::Manual(server.public_key())
            .verify(&mut info)
            .unwrap();

        // Seed the preference with an endpoint whose driver has stopped.
        let runtime = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap();
        let mut transports = {
            let _entered = runtime.enter();
            let mut transports = Transports::websocket_only();
            transports.quic = Some(
                QuicEndpoint::bind(
                    "[::]:0".parse().unwrap(),
                    *host.identity.to_seed(),
                    kd_transport::quic::QuicOptions::default(),
                )
                .unwrap(),
            );
            transports
        };
        runtime.shutdown_background();
        let fallback =
            ControlConnection::connect(info.clone(), host.identity.clone(), transports.clone())
                .await
                .unwrap();
        assert_eq!(fallback.transport_kind(), Some(TransportKind::WebSocket));
        drop(fallback);

        let host_id = host.initialize().await.unwrap().device_id;
        let host_control = host.server_control().await.unwrap();
        assert_eq!(
            host_control.transport_kind(),
            Some(TransportKind::WebSocket)
        );
        let viewer_control = viewer.server_control().await.unwrap();
        let plan = viewer_control
            .connect_request(&host_id, vec![])
            .await
            .unwrap();
        let (host_link, viewer_link) = tokio::join!(
            host_control.relay_bind(&plan.token, PeerRole::Device),
            viewer_control.relay_bind(&plan.token, PeerRole::Controller),
        );
        let (host_link, viewer_link) = (host_link.unwrap(), viewer_link.unwrap());
        assert_eq!(host_link.metrics().kind, TransportKind::WebSocket);
        let (mut send, mut reply) = host_link.open_stream().await.unwrap();
        send.write_u8(1).await.unwrap();
        let (mut acknowledge, mut recv) = viewer_link.accept_stream().await.unwrap();
        assert_eq!(recv.read_u8().await.unwrap(), 1);

        host.on_quic_recovery().await.unwrap();
        assert!(Arc::ptr_eq(
            &host_control,
            &host.server_control().await.unwrap()
        ));
        assert_eq!(
            host_control.transport_kind(),
            Some(TransportKind::WebSocket)
        );
        assert_eq!(host_control.registration().unwrap().id, host_id);
        send.write_u8(2).await.unwrap();
        assert_eq!(recv.read_u8().await.unwrap(), 2);
        acknowledge.write_u8(3).await.unwrap();
        assert_eq!(reply.read_u8().await.unwrap(), 3);

        // A stale preference would send this new dial to the unavailable route.
        info.ws = format!("ws://{}/missing", server.http_addr);
        transports.quic = host.endpoint.clone();
        let next = ControlConnection::connect(info, host.identity.clone(), transports)
            .await
            .unwrap();
        assert_eq!(next.transport_kind(), Some(TransportKind::Quic));
        server.shutdown().await.unwrap();
    })
    .await
    .unwrap();
}
