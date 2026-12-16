use super::*;
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};

#[test]
fn registered_control_stays_online_while_the_core_thread_is_blocked() {
    use kd_sdk::unstable_internal::internal::{
        kd_crypto::DeviceIdentity,
        kd_proto::v1::Platform,
        kd_rendezvous::{ControlConnection, Event, ServerPin, Transports, discover_with_pin},
        kd_transport::TransportKind,
    };
    use std::io::{self, Write};

    #[derive(Clone, Default)]
    struct Log(Arc<Mutex<Vec<u8>>>);
    impl Write for Log {
        fn write(&mut self, bytes: &[u8]) -> io::Result<usize> {
            Write::write(&mut *self.0.lock().unwrap(), bytes)
        }
        fn flush(&mut self) -> io::Result<()> {
            Ok(())
        }
    }

    const TOKEN: &str = "test-platform-token";
    let _ = rustls::crypto::ring::default_provider().install_default();
    let log = Log::default();
    let writer = log.clone();
    let _subscriber = tracing::subscriber::set_default(
        tracing_subscriber::fmt()
            .without_time()
            .with_ansi(false)
            .with_writer(move || writer.clone())
            .finish(),
    );
    let directory = tempfile::tempdir().unwrap();
    let token_file = directory.path().join("platform-token");
    std::fs::write(&token_file, TOKEN).unwrap();
    let observer_runtime = tokio::runtime::Builder::new_multi_thread()
        .worker_threads(1)
        .enable_all()
        .build()
        .unwrap();
    let server = observer_runtime
        .block_on(kd_server::start(kd_server::Config {
            data_dir: directory.path().join("server"),
            http_listen: "127.0.0.1:0".parse().unwrap(),
            quic_listen: Some("127.0.0.1:0".parse().unwrap()),
            public_url: "http://127.0.0.1:0".into(),
            platform_token_file: Some(token_file),
            ..Default::default()
        }))
        .unwrap();
    let address = format!("http://{}", server.http_addr);
    let key = server.public_key();
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap();
    let local = LocalSet::new();
    start_runtime_watchdog(&local);
    local.block_on(&runtime, async {
        let (info, _) = discover_with_pin(&address, &mut ServerPin::Manual(key))
            .await
            .unwrap();
        let mut devices = Vec::new();
        for (id, transport) in [
            ("quic-host", TransportKind::Quic),
            ("ws-host", TransportKind::WebSocket),
        ] {
            let identity = Arc::new(DeviceIdentity::generate().unwrap());
            let mut transports = Transports::websocket_only();
            if transport == TransportKind::Quic {
                transports.quic = Some(
                    Transports::bind_recovering_endpoint("127.0.0.1:0".parse().unwrap(), &identity)
                        .unwrap(),
                );
                transports.websocket = false;
            }
            let control = ControlConnection::connect(info.clone(), identity, transports)
                .await
                .unwrap();
            let events = control.events();
            control
                .register(Some(id.into()), id, Platform::Macos, Vec::new())
                .await
                .unwrap();
            assert_eq!(control.transport_kind(), Some(transport));
            devices.push((id, transport, control, events));
        }
        let ids: Vec<_> = devices.iter().map(|(id, ..)| *id).collect();
        let (blocked, waiting) = oneshot::channel();
        let (ready, observing) = oneshot::channel();
        let monitor = observer_runtime.spawn(async move {
            let controller = ControlConnection::connect(
                info,
                Arc::new(DeviceIdentity::generate().unwrap()),
                Transports::websocket_only(),
            )
            .await
            .unwrap();
            let http = reqwest::Client::builder()
                .no_proxy()
                .timeout(Duration::from_secs(2))
                .build()
                .unwrap();
            let sample = async |id| {
                let device: serde_json::Value = http
                    .get(format!("{address}/api/platform/devices/{id}"))
                    .bearer_auth(TOKEN)
                    .send()
                    .await
                    .unwrap()
                    .error_for_status()
                    .unwrap()
                    .json()
                    .await
                    .unwrap();
                assert_eq!(device["online"], true, "{id} went offline");
                device["last_seen_at"].as_str().unwrap().to_owned()
            };
            let mut seen = Vec::new();
            for &id in &ids {
                seen.push(sample(id).await);
            }
            ready.send(()).unwrap();
            let started: Instant = waiting.await.unwrap();
            let mut steps = vec![0; ids.len()];
            let mut invitations = Vec::new();
            for &id in &ids {
                let plan = controller.connect_request(id, Vec::new()).await.unwrap();
                invitations.push(plan.token);
            }
            while started.elapsed() < Duration::from_secs(14) {
                for (index, &id) in ids.iter().enumerate() {
                    let current = sample(id).await;
                    if current != seen[index] {
                        steps[index] += 1;
                        seen[index] = current;
                    }
                }
                tokio::time::sleep(Duration::from_millis(250)).await;
            }
            assert!(
                steps.iter().all(|&count| count >= 2),
                "heartbeat updates during core stall: {steps:?}"
            );
            println!("server heartbeat updates during 15-second core stall: {steps:?}");
            invitations
        });
        observing.await.unwrap();
        in_runtime_operation(RuntimeOperation::LocalState, || {
            blocked.send(Instant::now()).unwrap();
            std::thread::sleep(Duration::from_secs(15));
        });
        let invitations = monitor.await.unwrap();
        for ((id, transport, control, mut events), token) in devices.into_iter().zip(invitations) {
            assert_eq!(control.transport_kind(), Some(transport));
            let mut delivered = false;
            while let Ok(event) = events.try_recv() {
                match event {
                    Event::IncomingConnection(incoming) => delivered |= incoming.token == token,
                    Event::Disconnected | Event::Reconnected => {
                        panic!("{id} lost control during the stall")
                    }
                    _ => {}
                }
            }
            assert!(delivered, "{id} did not receive its queued invitation");
        }
        tokio::time::timeout(Duration::from_secs(3), async {
            loop {
                if String::from_utf8_lossy(&log.0.lock().unwrap())
                    .contains("native runtime heartbeat resumed")
                {
                    break;
                }
                tokio::time::sleep(Duration::from_millis(20)).await;
            }
        })
        .await
        .unwrap();
    });
    observer_runtime.block_on(server.shutdown()).unwrap();
    let logs = log.0.lock().unwrap();
    let logs = String::from_utf8_lossy(&logs);
    let stalls: Vec<_> = logs
        .lines()
        .filter(|line| line.contains("native runtime heartbeat stalled"))
        .collect();
    assert_eq!(stalls.len(), 1, "{logs}");
    assert!(stalls[0].contains("operation=\"local_state\""), "{logs}");
    assert!(!logs.contains("server control disconnected"), "{logs}");
    println!("{}", stalls[0]);
}

async fn start_with_server(
    root: &mut Root,
    directory: &std::path::Path,
    server: String,
    pin: [u8; 32],
) -> ClientInfo {
    let started = Instant::now();
    let info = tokio::time::timeout(
        Duration::from_secs(1),
        root.start(
            directory.to_string_lossy().into_owned(),
            server,
            Some(pin.to_vec()),
            ApprovalMode::AlwaysConfirm,
            6,
            vec!["view".into()],
            false,
            false,
            None,
        ),
    )
    .await
    .expect("startup must return before waiting for the server")
    .unwrap();
    println!("local startup returned in {:?}", started.elapsed());
    assert_eq!(info.status, "connecting");
    assert!(info.start_error.is_none());
    info
}

async fn stop_client(root: &mut Root) {
    let (reply, result) = oneshot::channel();
    tokio::time::timeout(Duration::from_secs(1), root.command(Command::Stop(reply)))
        .await
        .expect("stop must cancel pending startup");
    result.await.unwrap().unwrap();
}

async fn wait_for_server(root: &mut Root, matches: impl FnMut(&HostServerStatus) -> bool) {
    let status = tokio::time::timeout(
        Duration::from_secs(8),
        root.server_status.as_mut().unwrap().wait_for(matches),
    )
    .await
    .expect("server registration status did not change")
    .unwrap()
    .clone();
    root.host_server_status(status).await;
}

#[test]
fn stop_requests_all_viewer_closes_before_waiting_for_replies() {
    kd_sdk::run(async {
        let mut root = Root::default();
        let mut viewers = Vec::new();
        for id in ["viewer-one", "viewer-two"] {
            let (commands, _commands) = mpsc::channel(1);
            let (display_commands, _) = mpsc::channel(1);
            let (closes, requests) = mpsc::unbounded_channel();
            root.sessions.borrow_mut().insert(
                id.into(),
                ViewerActor {
                    commands,
                    display_commands,
                    closes,
                    switch: None,
                    match_gate: Rc::default(),
                },
            );
            viewers.push(requests);
        }
        let receive_closes = async {
            let mut replies = Vec::new();
            for requests in &mut viewers {
                replies.push(requests.recv().await.unwrap());
            }
            for reply in replies {
                reply.send(Ok(())).unwrap();
            }
        };
        tokio::join!(stop_client(&mut root), receive_closes);
    })
    .unwrap();
}

#[test]
fn cold_start_returns_while_discovery_is_unreachable() {
    kd_sdk::run(async {
        let directory = tempfile::tempdir().unwrap();
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let address = format!("http://{}", listener.local_addr().unwrap());
        let pin =
            kd_sdk::unstable_internal::internal::kd_crypto::DeviceIdentity::from_seed([3; 32])
                .public_identity()
                .to_bytes();
        let mut root = Root::default();
        start_with_server(&mut root, directory.path(), address.clone(), pin).await;
        assert!(root.desk.as_ref().unwrap().local_addr().is_ok());
        assert!(root.host.is_none());
        let (stream, _) = tokio::time::timeout(Duration::from_secs(3), listener.accept())
            .await
            .expect("startup should begin discovery")
            .unwrap();
        let mut stream = BufReader::new(stream);
        let mut line = String::new();
        loop {
            line.clear();
            assert!(stream.read_line(&mut line).await.unwrap() > 0);
            if line == "\r\n" {
                break;
            }
        }
        stream
            .write_all(b"HTTP/1.1 503 Service Unavailable\r\nContent-Length: 0\r\n\r\n")
            .await
            .unwrap();
        root.await_startup().await;
        wait_for_server(&mut root, |status| {
            matches!(status, HostServerStatus::Connecting { retry_at: Some(_) })
        })
        .await;
        let info = root.info.as_ref().unwrap();
        assert_eq!(info.status, "connecting");
        assert!(info.start_error.is_none());
        assert!(info.retry_at_ms.is_some());
        assert!(info.retry_reason.is_none());
        assert!(
            root.host.is_some(),
            "direct hosting should still be available"
        );
        stop_client(&mut root).await;

        start_with_server(&mut root, directory.path(), address, pin).await;
        let (_stalled, _) = tokio::time::timeout(Duration::from_secs(3), listener.accept())
            .await
            .expect("failed discovery should be retried on the next start")
            .unwrap();
        stop_client(&mut root).await;
        assert!(root.startup.is_empty());
        assert!(root.desk.is_none());
    })
    .unwrap();
}

#[test]
fn registration_refusals_reach_client_info_until_registration_succeeds() {
    kd_sdk::run(async {
        const TOKEN: &str = "test-platform-token";
        let directory = tempfile::tempdir().unwrap();
        let token_file = directory.path().join("platform-token");
        std::fs::write(&token_file, TOKEN).unwrap();
        let config = kd_server::Config {
            data_dir: directory.path().join("server"),
            http_listen: "127.0.0.1:0".parse().unwrap(),
            quic_listen: Some("127.0.0.1:0".parse().unwrap()),
            public_url: "http://127.0.0.1:0".into(),
            platform_token_file: Some(token_file),
            ..Default::default()
        };
        let pin = kd_server::load_identity(&config.data_dir).unwrap().0.public_identity().to_bytes();
        let server = kd_server::start(config).await.unwrap();
        let address = format!("http://{}", server.http_addr);
        let http = reqwest::Client::builder().no_proxy().build().unwrap();
        let ban = async |kind: &str, value: &str| {
            let ban: serde_json::Value = http.post(format!("{address}/api/platform/bans"))
                .bearer_auth(TOKEN)
                .json(&serde_json::json!({"actor":"operator","reason":"example reason","kind":kind,"value":value}))
                .send().await.unwrap().error_for_status().unwrap().json().await.unwrap();
            ban["id"].as_str().unwrap().to_owned()
        };
        let revoke = async |id: &str| {
            http.post(format!("{address}/api/platform/bans/{id}/revoke"))
                .bearer_auth(TOKEN)
                .json(&serde_json::json!({"actor":"operator","reason":"example reason"}))
                .send().await.unwrap().error_for_status().unwrap();
        };
        let limits = |registrations| {
            http.put(format!("{address}/api/platform/limits"))
                .bearer_auth(TOKEN)
                .json(&serde_json::json!({
                    "actor": "operator",
                    "connects_per_minute_per_controller": 0,
                    "connects_per_minute_per_ip": 0,
                    "distinct_targets_per_day_per_controller": 0,
                    "registrations_per_hour_per_ip": registrations,
                    "relay_bytes_per_second_per_session": 0,
                }))
                .send()
        };
        limits(1).await.unwrap().error_for_status().unwrap();
        let mut first = Root::default();
        start_with_server(&mut first, &directory.path().join("first"), address.clone(), pin).await;
        first.await_startup().await;
        wait_for_server(&mut first, |status| matches!(status, HostServerStatus::Online)).await;
        stop_client(&mut first).await;

        let mut root = Root::default();
        start_with_server(&mut root, &directory.path().join("second"), address.clone(), pin).await;
        root.await_startup().await;
        let desk = root.desk.as_ref().unwrap().clone();
        wait_for_server(&mut root, |status| {
            status.retry_at_ms().is_some() && desk.core_node().registration_retry_reason() == Some("rate_limited")
        })
        .await;
        let info = root.info.as_ref().unwrap();
        assert_eq!(info.status, "connecting");
        assert_eq!(info.retry_reason.as_deref(), Some("rate_limited"));
        assert!(info.start_error.is_none());

        let ban_id = ban("ip", "127.0.0.1").await;
        desk.core_node().reconnect_server();
        wait_for_server(&mut root, |status| {
            status.retry_at_ms().is_some() && desk.core_node().registration_retry_reason() == Some("blocked")
        })
        .await;
        let info = root.info.as_ref().unwrap();
        assert_eq!(info.status, "connecting");
        assert_eq!(info.retry_reason.as_deref(), Some("blocked"));
        assert!(info.start_error.is_none());

        revoke(&ban_id).await;
        limits(0).await.unwrap().error_for_status().unwrap();
        desk.core_node().reconnect_server();
        wait_for_server(&mut root, |status| matches!(status, HostServerStatus::Online)).await;
        let info = root.info.as_ref().unwrap();
        assert_eq!(info.status, "online");
        assert!(info.retry_reason.is_none());
        assert!(info.retry_at_ms.is_none());

        let device_id = info.device_id.clone().unwrap();
        let ban_id = ban("device", &device_id).await;
        wait_for_server(&mut root, |status| {
            status.retry_at_ms().is_some() && desk.core_node().registration_retry_reason() == Some("blocked")
        })
        .await;
        let info = root.info.as_ref().unwrap();
        assert_eq!(info.status, "connecting");
        assert_eq!(info.retry_reason.as_deref(), Some("blocked"));
        assert!(info.start_error.is_none());

        revoke(&ban_id).await;
        desk.core_node().reconnect_server();
        wait_for_server(&mut root, |status| matches!(status, HostServerStatus::Online)).await;
        let info = root.info.as_ref().unwrap();
        assert_eq!(info.status, "online");
        assert_eq!(info.device_id.as_deref(), Some(device_id.as_str()));
        assert!(info.retry_reason.is_none());
        assert!(info.retry_at_ms.is_none());
        stop_client(&mut root).await;
        server.shutdown().await.unwrap();
    })
    .unwrap();
}

#[test]
fn startup_recovers_registration_without_restarting_direct_hosting() {
    kd_sdk::run(async {
        let directory = tempfile::tempdir().unwrap();
        let reserved = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let http_listen = reserved.local_addr().unwrap();
        drop(reserved);
        let config = kd_server::Config {
            data_dir: directory.path().join("server"),
            http_listen,
            quic_listen: Some("127.0.0.1:0".parse().unwrap()),
            public_url: "http://127.0.0.1:0".into(),
            ..Default::default()
        };
        let pin = kd_server::load_identity(&config.data_dir)
            .unwrap()
            .0
            .public_identity()
            .to_bytes();
        let mut root = Root::default();
        start_with_server(
            &mut root,
            &directory.path().join("host"),
            format!("http://{http_listen}"),
            pin,
        )
        .await;
        root.await_startup().await;
        wait_for_server(&mut root, |status| {
            matches!(status, HostServerStatus::Connecting { retry_at: Some(_) })
        })
        .await;
        let password = root.info.as_ref().unwrap().one_time_password.clone();
        let desk = root.desk.as_ref().unwrap();
        let mut direct_addr = desk.local_addr().unwrap();
        direct_addr.set_ip(IpAddr::V4(std::net::Ipv4Addr::LOCALHOST));
        let viewer = KubeDesk::builder()
            .data_dir(directory.path().join("viewer"))
            .server("")
            .build()
            .unwrap();
        let connect = viewer.connect_direct(
            direct_addr,
            Some(desk.public_key()),
            kd_sdk::ConnectOptions {
                permissions: vec![kd_sdk::Permission::Chat],
                ..Default::default()
            },
        );
        let host = root.host.as_mut().unwrap();
        let decision = async {
            loop {
                if let HostEvent::ConnectionRequest(request) = host.next_event().await.unwrap() {
                    assert!(host.approve(request.request_id, true));
                    break request;
                }
            }
        };
        let (session, request) = tokio::time::timeout(Duration::from_secs(10), async {
            tokio::join!(connect, decision)
        })
        .await
        .unwrap();
        root.host_event(Ok(HostEvent::ConnectionRequest(request)));
        TEST_EVENTS.with(|events| {
            let events = events.borrow();
            let incoming = events.last().unwrap().incoming.as_ref().unwrap();
            assert!(incoming.first_contact);
        });
        let mut session = session.unwrap();
        let server = kd_server::start(config).await.unwrap();
        wait_for_server(&mut root, |status| {
            matches!(status, HostServerStatus::Online)
        })
        .await;
        let info = root.info.as_ref().unwrap();
        assert!(info.device_id.is_some());
        assert!(info.retry_at_ms.is_none());
        assert_eq!(info.one_time_password, password);
        assert_eq!(root.host.as_ref().unwrap().id(), info.device_id.as_deref());
        session
            .send_chat("direct session survived registration")
            .await
            .unwrap();
        tokio::time::timeout(Duration::from_secs(5), async {
            loop {
                match root.host.as_mut().unwrap().next_event().await.unwrap() {
                    HostEvent::Chat { text, .. } => {
                        assert_eq!(text, "direct session survived registration");
                        break;
                    }
                    HostEvent::SessionEnded { reason, .. } => {
                        panic!("direct session ended: {reason}")
                    }
                    _ => {}
                }
            }
        })
        .await
        .unwrap();
        session.close().await.unwrap();
        stop_client(&mut root).await;
        server.shutdown().await.unwrap();
    })
    .unwrap();
}

#[test]
fn permanent_startup_failure_waits_for_a_manual_retry() {
    kd_sdk::run(async {
        let directory = tempfile::tempdir().unwrap();
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let http_listen = listener.local_addr().unwrap();
        let address = format!("http://{http_listen}");
        let config = kd_server::Config {
            data_dir: directory.path().join("server"),
            http_listen: "127.0.0.1:0".parse().unwrap(),
            quic_listen: Some("127.0.0.1:0".parse().unwrap()),
            public_url: "http://127.0.0.1:0".into(),
            ..Default::default()
        };
        let server = kd_server::start(config).await.unwrap();
        let pin = server.public_key().to_bytes();
        let mut document = server.discovery_document();
        let correct_document = document.to_string();
        use kd_sdk::unstable_internal::internal::kd_crypto::DeviceIdentity;
        let wrong_key = DeviceIdentity::from_seed([42; 32]).public_identity().to_bytes();
        use base64::Engine;
        document["server_key"] = base64::prelude::BASE64_STANDARD.encode(wrong_key).into();
        let (discovery_document, advertised_document) = watch::channel(document.to_string());
        let discovery = tokio::spawn(async move {
            loop {
                let (stream, _) = listener.accept().await.unwrap();
                let mut stream = BufReader::new(stream);
                let mut line = String::new();
                loop {
                    line.clear();
                    if stream.read_line(&mut line).await.unwrap() == 0 || line == "\r\n" {
                        break;
                    }
                }
                let body = advertised_document.borrow().clone();
                stream.write_all(format!("HTTP/1.1 200 OK\r\nConnection: close\r\nContent-Length: {}\r\n\r\n{body}", body.len()).as_bytes()).await.unwrap();
            }
        });
        let mut root = Root::default();
        start_with_server(&mut root, &directory.path().join("host"), address, pin).await;
        root.await_startup().await;
        wait_for_server(&mut root, |status| matches!(status, HostServerStatus::Error { .. })).await;
        let info = root.info.as_ref().unwrap();
        assert_eq!(info.status, "error");
        assert_eq!(info.start_error.as_ref().unwrap().code, "server_key_mismatch");
        assert!(info.retry_at_ms.is_none());

        discovery_document.send_replace(correct_document);
        root.desk.as_ref().unwrap().core_node().network_changed();
        assert!(tokio::time::timeout(Duration::from_millis(1300), root.server_status.as_mut().unwrap().changed()).await.is_err());
        let (reply, received) = oneshot::channel();
        root.command(Command::ReconnectServer(reply)).await;
        received.await.unwrap().unwrap();
        wait_for_server(&mut root, |status| matches!(status, HostServerStatus::Online)).await;
        stop_client(&mut root).await;
        discovery.abort();
        server.shutdown().await.unwrap();
    }).unwrap();
}

#[test]
fn network_changes_compare_address_sets() {
    let mut previous = None;
    let interface = |name: &str, address: &str| kd_overlay::InterfaceAddress {
        name: name.into(),
        address: address.parse().unwrap(),
        prefix_len: 24,
    };
    let first = interface("eth0", "192.0.2.1");
    let second = interface("eth1", "192.0.2.2");
    assert!(!addresses_changed(
        &mut previous,
        vec![first.clone(), second.clone()]
    ));
    assert!(!addresses_changed(
        &mut previous,
        vec![second.clone(), first.clone(), second.clone()]
    ));
    assert!(addresses_changed(&mut previous, vec![second.clone()]));
    assert!(!addresses_changed(
        &mut previous,
        vec![interface("eth2", "192.0.2.2")]
    ));
}

#[test]
fn slow_interface_enumeration_does_not_block_manual_reconnect() {
    use std::sync::mpsc as thread_channel;

    let (commands, receiver) = mpsc::channel(1);
    let (reply, handled) = oneshot::channel();
    let (finished, result) = thread_channel::channel();
    let (started, enumerating) = thread_channel::channel();
    let (release, wait) = thread_channel::channel();
    let wait = Arc::new(Mutex::new(Some(wait)));
    let runtime = std::thread::spawn(move || {
        kd_sdk::run(async move {
            let directory = tempfile::tempdir().unwrap();
            let desk = KubeDesk::builder()
                .data_dir(directory.path().to_owned())
                .server("http://127.0.0.1:1")
                .build()
                .unwrap();
            let root = Root {
                desk: Some(desk),
                ..Default::default()
            };
            let read_interfaces = move || {
                let pending = wait.lock().unwrap().take();
                if let Some(wait) = pending {
                    started.send(()).unwrap();
                    let _ = wait.recv();
                }
                Ok(Vec::new())
            };
            tokio::task::spawn_local(async move {
                let _ = finished.send(handled.await);
            });
            root.run(receiver, read_interfaces).await;
        })
        .unwrap();
    });

    enumerating.recv_timeout(Duration::from_secs(5)).unwrap();
    assert!(commands.try_send(Command::ReconnectServer(reply)).is_ok());
    let response = result.recv_timeout(Duration::from_secs(1));
    let _ = release.send(());
    drop(commands);
    runtime.join().unwrap();
    response
        .expect("manual reconnect stalled behind interface enumeration")
        .unwrap()
        .unwrap();
}

#[test]
fn control_disconnection_and_peer_offline_have_distinct_bridge_codes() {
    use kd_sdk::unstable_internal::internal::{kd_proto::v1::ConnectErrorCode, kd_rendezvous};

    for (error, code) in [
        (kd_rendezvous::Error::Disconnected, "server_unavailable"),
        (
            kd_rendezvous::Error::ConnectRejected(ConnectErrorCode::Offline),
            "offline",
        ),
    ] {
        let error = kd_sdk::Error::from(kd_core::Error::Rendezvous(error));
        assert_eq!(BridgeError::from(error).code, code);
    }
}

#[test]
fn cold_start_publishes_registration_and_reuses_the_local_id() {
    let subscriber = tracing_subscriber::fmt()
        .with_ansi(false)
        .with_test_writer()
        .finish();
    let _guard = tracing::subscriber::set_default(subscriber);
    kd_sdk::run(async {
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
        let pin = server.public_key().to_bytes();
        let mut root = Root::default();
        let data = directory.path().join("app");
        let info = start_with_server(&mut root, &data, address.clone(), pin).await;
        assert!(info.device_id.is_none());
        root.await_startup().await;
        let info = root.info.clone().unwrap();
        assert_eq!(info.status, "online");
        if !cfg!(any(target_os = "android", target_os = "ios")) {
            assert_eq!(info.one_time_password.len(), 6);
        }
        let id = info.device_id.expect("server assigned an ID");
        TEST_EVENTS.with(|events| {
            assert!(events.borrow().iter().any(|event| {
                event.kind == "client"
                    && event.client.as_ref().is_some_and(|info| {
                        info.status == "online" && info.device_id.as_deref() == Some(&id)
                    })
            }));
        });
        stop_client(&mut root).await;
        let info = start_with_server(&mut root, &data, address, pin).await;
        assert_eq!(info.device_id.as_deref(), Some(id.as_str()));
        stop_client(&mut root).await;
        server.shutdown().await.unwrap();
    })
    .unwrap();
}

#[test]
fn discovery_verifies_certificates_without_platform_polling() {
    assert!(initialize());
    struct Shutdown;
    impl Drop for Shutdown {
        fn drop(&mut self) {
            shutdown();
        }
    }
    let _shutdown = Shutdown;
    for use_proxy in [false, true] {
        assert_discovery_uses_worker(use_proxy);
    }
}

fn assert_discovery_uses_worker(use_proxy: bool) {
    let identity = rcgen::generate_simple_self_signed(vec!["127.0.0.1".into()]).unwrap();
    let tls = rustls::ServerConfig::builder_with_provider(Arc::new(
        rustls::crypto::ring::default_provider(),
    ))
    .with_safe_default_protocol_versions()
    .unwrap()
    .with_no_client_auth()
    .with_single_cert(
        vec![identity.cert.der().clone()],
        rustls::pki_types::PrivatePkcs8KeyDer::from(identity.signing_key.serialize_der()).into(),
    )
    .unwrap();
    let (accepted, connection) = std::sync::mpsc::channel();
    let (verified, verification) = std::sync::mpsc::channel();
    let (release, released) = oneshot::channel();
    let request = EXECUTOR.with(|owner| {
        let owner = owner.borrow();
        let executor = owner.as_ref().unwrap();
        let listener = executor
            .runtime
            .block_on(tokio::net::TcpListener::bind("127.0.0.1:0"))
            .unwrap();
        let address = listener.local_addr().unwrap();
        executor.runtime.spawn(async move {
            let (stream, _) = listener.accept().await.unwrap();
            accepted.send(()).unwrap();
            released.await.unwrap();
            let mut stream = BufReader::new(stream);
            if use_proxy {
                let mut line = String::new();
                stream.read_line(&mut line).await.unwrap();
                assert_eq!(line, "CONNECT example.com:443 HTTP/1.1\r\n");
                loop {
                    line.clear();
                    assert!(stream.read_line(&mut line).await.unwrap() > 0);
                    if line == "\r\n" {
                        break;
                    }
                }
                stream
                    .write_all(b"HTTP/1.1 200 Connection Established\r\n\r\n")
                    .await
                    .unwrap();
            }
            let result = tokio_rustls::TlsAcceptor::from(Arc::new(tls))
                .accept(stream)
                .await;
            // An alert proves the client processed and rejected the certificate.
            let error = result.unwrap_err();
            let rejected = matches!(
                error
                    .get_ref()
                    .and_then(|source| source.downcast_ref::<rustls::Error>()),
                Some(rustls::Error::AlertReceived(_))
            );
            let _ = verified.send((rejected, error.to_string()));
        });
        executor.local.spawn_local(async move {
            use kd_sdk::unstable_internal::internal::kd_rendezvous::discover_with_proxy;

            if use_proxy {
                let proxy = format!("http://{address}").parse().unwrap();
                discover_with_proxy("https://example.com", Some(&proxy)).await
            } else {
                discover_with_proxy(&format!("https://{address}"), None).await
            }
        })
    });
    let deadline = Instant::now() + Duration::from_secs(10);
    loop {
        poll();
        if connection.try_recv().is_ok() {
            break;
        }
        assert!(Instant::now() < deadline, "discovery did not connect");
        std::thread::sleep(Duration::from_millis(1));
    }
    // Complete the proxy negotiation and send the certificate without platform polling.
    release.send(()).unwrap();
    let (rejected, alert) = verification
        .recv_timeout(Duration::from_secs(10))
        .expect("certificate verification required platform polling");
    assert!(rejected, "unexpected TLS error: {alert}");
    while !request.is_finished() {
        poll();
        assert!(Instant::now() < deadline, "discovery did not finish");
        std::thread::sleep(Duration::from_millis(1));
    }
    EXECUTOR.with(|owner| {
        assert!(
            owner
                .borrow()
                .as_ref()
                .unwrap()
                .runtime
                .block_on(request)
                .unwrap()
                .is_err()
        );
    });
}
