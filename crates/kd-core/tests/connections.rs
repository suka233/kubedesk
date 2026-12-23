use std::{
    fmt::Debug,
    rc::Rc,
    sync::{Arc, Mutex},
    time::Duration,
};

use futures::{SinkExt, StreamExt};
use kd_core::{
    Approval, ApprovalMode, ConnectConfig, ConnectionPath, HostConfig, HostEvent, HostServerStatus,
    LinkHealth, Node, NodeConfig, Permission, ServerTransport, SessionPath,
};
use kd_crypto::DeviceIdentity;
use kd_proto::v1::{
    PasswordKind, PeerRole, RegisterStatus, RendezvousMessage, rendezvous_message::Payload,
};
use kd_rendezvous::{ControlConnection, ServerPin, Transports, discover_with_pin};
use kd_server::{Config, RunningServer};
use kd_transport::quic::{QuicEndpoint, QuicOptions};
use kd_transport::{Link, TransportKind};
use tokio::{
    io::{AsyncReadExt, AsyncWriteExt},
    task::LocalSet,
};
use tracing::{
    Event, Level, Metadata, Subscriber,
    field::Field,
    span::{Attributes, Id, Record},
};

async fn server(directory: &tempfile::TempDir) -> RunningServer {
    kd_server::start(Config {
        data_dir: directory.path().join("server"),
        http_listen: "127.0.0.1:0".parse().unwrap(),
        quic_listen: Some("127.0.0.1:0".parse().unwrap()),
        public_url: "http://127.0.0.1:0".into(),
        ..Default::default()
    })
    .await
    .unwrap()
}

#[tokio::test]
async fn direct_sessions_survive_server_restart() {
    tokio::time::timeout(
        Duration::from_secs(70),
        LocalSet::new().run_until(async {
            let directory = tempfile::tempdir().unwrap();
            let mut config = Config {
                data_dir: directory.path().join("server"),
                http_listen: "127.0.0.1:0".parse().unwrap(),
                quic_listen: Some("127.0.0.1:0".parse().unwrap()),
                public_url: "http://127.0.0.1:0".into(),
                ..Default::default()
            };
            let server = kd_server::start(config.clone()).await.unwrap();
            config.http_listen = server.http_addr;
            let address = format!("http://{}", server.http_addr);
            let device = node(&directory, "host", Some(&address));
            let viewer = node(&directory, "viewer", Some(&address));
            let mut host = device
                .host(HostConfig {
                    id: Some("device-restart".into()),
                    approval: Approval::Prompt,
                    pattern: true,
                    ..Default::default()
                })
                .await
                .unwrap();
            let connect = || {
                // Keep the connection state off the test thread's stack.
                Box::pin(viewer.connect(
                    "device-restart",
                    ConnectConfig {
                        path: ConnectionPath::DirectOnly,
                        permissions: vec![Permission::Chat],
                        ..Default::default()
                    },
                ))
            };
            let mut established = {
                let mut connect = connect();
                let request = tokio::select! {
                    request = next_approval(&mut host) => request,
                    result = &mut connect => panic!("unexpected connection result: {}", result.is_ok()),
                };
                assert!(host.approve(request.request_id, true));
                connect.await.unwrap()
            };
            echo(&mut established, "before restart").await;

            let mut opening = {
                let mut connect = connect();
                let request = tokio::select! {
                    request = next_approval(&mut host) => request,
                    result = &mut connect => panic!("unexpected connection result: {}", result.is_ok()),
                };
                server.shutdown().await.unwrap();
                while !matches!(host.next_event().await.unwrap(), HostEvent::Offline) {}
                echo(&mut established, "while the server is down").await;

                // Complete authentication after the control link has been lost.
                assert!(host.approve(request.request_id, true));
                let mut session = connect.await.unwrap();
                echo(&mut session, "authorized during the outage").await;
                session
            };
            let server = kd_server::start(config).await.unwrap();
            loop {
                match host.next_event().await.unwrap() {
                    HostEvent::Online => break,
                    HostEvent::Error(error) => panic!("host reported an error: {error}"),
                    HostEvent::SessionEnded { reason, .. } => panic!("direct session ended: {reason}"),
                    _ => {}
                }
            }
            for _ in 0..4 {
                tokio::time::sleep(Duration::from_secs(5)).await;
                echo(&mut established, "original direct session").await;
                echo(&mut opening, "direct session authorized during restart").await;
            }
            established.close().await.unwrap();
            opening.close().await.unwrap();
            let mut ended = 0;
            while ended < 2 {
                match host.next_event().await.unwrap() {
                    HostEvent::Error(error) => panic!("host reported an error: {error}"),
                    HostEvent::SessionEnded { reason, .. } => {
                        assert_eq!(reason, "Closed(Normal)");
                        ended += 1;
                    }
                    _ => {}
                }
            }
            host.stop().await.unwrap();
            server.shutdown().await.unwrap();
        }),
    )
    .await
    .unwrap();
}

#[test]
fn websocket_session_recovers_without_stalling_runtime() {
    use std::sync::mpsc::{self, RecvTimeoutError};

    let (pulse, heartbeat) = mpsc::channel();
    let runtime = std::thread::spawn(move || {
        let runtime = tokio::runtime::Builder::new_multi_thread()
            .worker_threads(2)
            .enable_all()
            .build()
            .unwrap();
        LocalSet::new().block_on(&runtime, async {
            let beat = async {
                let mut tick = tokio::time::interval(Duration::from_millis(100));
                tick.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
                loop {
                    tick.tick().await;
                    pulse.send(()).unwrap();
                }
            };
            tokio::select! {
                _ = beat => unreachable!(),
                result = tokio::time::timeout(Duration::from_secs(45), recover_websocket_session()) => {
                    result.expect("session recovery test exceeded its deadline");
                }
            }
        });
    });
    // Check progress from outside Tokio so a synchronous deadlock can fail the test.
    loop {
        match heartbeat.recv_timeout(Duration::from_secs(2)) {
            Ok(()) => {}
            Err(RecvTimeoutError::Disconnected) => break,
            Err(RecvTimeoutError::Timeout) => panic!("runtime heartbeat stopped for two seconds"),
        }
    }
    runtime.join().unwrap();
}

async fn recover_websocket_session() {
    let directory = tempfile::tempdir().unwrap();
    let blackhole = tokio::net::UdpSocket::bind("127.0.0.1:0").await.unwrap();
    let mut config = Config {
        data_dir: directory.path().join("server"),
        http_listen: "127.0.0.1:0".parse().unwrap(),
        quic_listen: Some("127.0.0.1:0".parse().unwrap()),
        public_url: "http://127.0.0.1:0".into(),
        public_quic_address: Some(blackhole.local_addr().unwrap().to_string()),
        ..Default::default()
    };
    let server = kd_server::start(config.clone()).await.unwrap();
    config.http_listen = server.http_addr;
    let make = |name: &str| {
        Node::new(NodeConfig {
            data_dir: Some(directory.path().join(name)),
            server: Some(format!("http://{}", server.http_addr)),
            server_key: Some(server.public_key().to_bytes()),
            ..Default::default()
        })
        .unwrap()
    };
    let device = make("host");
    let viewer = make("viewer");
    let mut host = device
        .host(HostConfig {
            id: Some("device-recover".into()),
            approval: Approval::Auto,
            pattern: true,
            ..Default::default()
        })
        .await
        .unwrap();
    let mut control_status = host.server_status();
    let mut session = viewer
        .connect(
            "device-recover",
            ConnectConfig {
                path: ConnectionPath::RelayOnly,
                ..Default::default()
            },
        )
        .await
        .unwrap();
    assert_eq!(session.path(), &SessionPath::RelayWs);
    assert!(session.next_frame().await.is_some());
    let logical_id = session.session_id().to_owned();
    let old_relay_id = session.server_session_id().unwrap();
    let outage = tokio::time::Instant::now();

    server.shutdown().await.unwrap();
    control_status
        .wait_for(|status| matches!(status, HostServerStatus::Connecting { retry_at: Some(_) }))
        .await
        .unwrap();
    tokio::select! {
        _ = async {
            while session.link_status().health != LinkHealth::Reconnecting {
                tokio::time::sleep(Duration::from_millis(20)).await;
            }
        } => {}
        reason = session.wait_closed() => panic!("session closed during the outage: {reason}"),
    }

    let server = kd_server::start(config).await.unwrap();
    viewer.reconnect_server();
    device.network_changed();
    control_status
        .wait_for(|status| matches!(status, HostServerStatus::Online))
        .await
        .unwrap();
    tokio::select! {
        _ = async {
            while session.server_session_id().is_none_or(|id| id == old_relay_id) {
                tokio::time::sleep(Duration::from_millis(20)).await;
            }
        } => {}
        reason = session.wait_closed() => panic!("session closed before the relay recovered: {reason}"),
    }
    assert_eq!(session.session_id(), logical_id);
    assert_eq!(session.path(), &SessionPath::RelayWs);
    session.send_chat("after relay recovery").await.unwrap();
    assert_eq!(session.recv_chat().await.unwrap(), "after relay recovery");
    frames(&mut session).await;

    tokio::time::sleep_until(outage + Duration::from_secs(10)).await;
    session.close().await.unwrap();
    host.stop().await.unwrap();
    server.shutdown().await.unwrap();
}

async fn next_approval(host: &mut kd_core::HostHandle) -> kd_core::ApprovalRequest {
    loop {
        match host.next_event().await.unwrap() {
            HostEvent::ConnectionRequest(request) => return request,
            HostEvent::Error(error) => panic!("host reported an error: {error}"),
            _ => {}
        }
    }
}

async fn echo(session: &mut kd_core::RemoteSession, text: &str) {
    assert!(session.path().direct_route().is_some());
    session
        .send_chat(text)
        .await
        .unwrap_or_else(|error| panic!("{text}: {error}"));
    assert_eq!(
        tokio::time::timeout(Duration::from_secs(5), session.recv_chat())
            .await
            .expect("direct traffic stalled")
            .unwrap(),
        text
    );
}

#[tokio::test]
async fn direct_session_reports_the_sum_of_both_traffic_directions() {
    tokio::time::timeout(
        Duration::from_secs(12),
        LocalSet::new().run_until(async {
            let directory = tempfile::tempdir().unwrap();
            let config = Config {
                data_dir: directory.path().join("server"),
                http_listen: "127.0.0.1:0".parse().unwrap(),
                quic_listen: Some("127.0.0.1:0".parse().unwrap()),
                public_url: "http://127.0.0.1:0".into(),
                ..Default::default()
            };
            kd_server::create_admin(&config, "example-admin".into(), "example-password".into())
                .await
                .unwrap();
            let server = kd_server::start(config).await.unwrap();
            let address = format!("http://{}", server.http_addr);
            let device = node(&directory, "host", Some(&address));
            let viewer = node(&directory, "viewer", Some(&address));
            let mut host = device
                .host(HostConfig {
                    id: Some("device-traffic".into()),
                    approval: Approval::Auto,
                    pattern: true,
                    ..Default::default()
                })
                .await
                .unwrap();
            let mut session = viewer
                .connect(
                    "device-traffic",
                    ConnectConfig {
                        path: ConnectionPath::DirectOnly,
                        permissions: vec![Permission::Chat],
                        ..Default::default()
                    },
                )
                .await
                .unwrap();
            let id = session.session_id().to_owned();
            let chat = "x".repeat(32 * 1024);
            session.send_chat(chat.clone()).await.unwrap();
            assert_eq!(session.recv_chat().await.unwrap(), chat);
            let (sent, received) = loop {
                if let HostEvent::SessionTraffic {
                    session_id,
                    path,
                    bytes_sent,
                    bytes_received,
                } = host.next_event().await.unwrap()
                {
                    assert_eq!(session_id, id);
                    assert_eq!(path.direct_route(), Some(kd_core::DirectRoute::Lan));
                    if bytes_sent >= chat.len() as u64 && bytes_received >= chat.len() as u64 {
                        break (bytes_sent, bytes_received);
                    }
                }
            };
            session.close().await.unwrap();

            let _ = rustls::crypto::ring::default_provider().install_default();
            let http = reqwest::Client::builder().no_proxy().build().unwrap();
            let login: serde_json::Value = http
                .post(format!("{address}/api/v1/auth/login"))
                .json(
                    &serde_json::json!({"username":"example-admin", "password":"example-password"}),
                )
                .send()
                .await
                .unwrap()
                .error_for_status()
                .unwrap()
                .json()
                .await
                .unwrap();
            loop {
                let sessions: serde_json::Value = http
                    .get(format!("{address}/api/v1/sessions"))
                    .bearer_auth(login["access_token"].as_str().unwrap())
                    .send()
                    .await
                    .unwrap()
                    .error_for_status()
                    .unwrap()
                    .json()
                    .await
                    .unwrap();
                let session = sessions["items"]
                    .as_array()
                    .unwrap()
                    .iter()
                    .find(|item| item["id"] == id)
                    .unwrap();
                if !session["ended_at"].is_null() {
                    assert_eq!(session["path"], "direct");
                    let reported_bytes = session["bytes"].as_u64().unwrap();
                    // The final sample can include keepalives and the encrypted Close exchange.
                    assert!((sent + received..sent + received + 1024).contains(&reported_bytes));
                    break;
                }
                tokio::time::sleep(Duration::from_millis(20)).await;
            }
            host.stop().await.unwrap();
            server.shutdown().await.unwrap();
        }),
    )
    .await
    .unwrap();
}

#[tokio::test]
async fn control_races_websocket_against_a_udp_blackhole_and_remembers_it() {
    let directory = tempfile::tempdir().unwrap();
    let server = server(&directory).await;
    let address = format!("http://{}", server.http_addr);
    let (mut info, _) = discover_with_pin(&address, &mut ServerPin::Manual(server.public_key()))
        .await
        .unwrap();
    // Keep the port open and consume packets without sending a reply.
    let blackhole = tokio::net::UdpSocket::bind("127.0.0.1:0").await.unwrap();
    info.quic = blackhole.local_addr().unwrap().to_string();
    let first = Arc::new(DeviceIdentity::from_seed([31; 32]));
    let first_transport = Transports::new(&first).unwrap();
    let first_port = first_transport
        .quic
        .as_ref()
        .unwrap()
        .local_addr()
        .unwrap()
        .port();
    let started = tokio::time::Instant::now();
    let control = tokio::time::timeout(
        Duration::from_secs(1),
        ControlConnection::connect(info.clone(), first, first_transport),
    )
    .await
    .expect("WebSocket should connect within one second")
    .unwrap();
    println!("first control connection: {:?}", started.elapsed());
    assert_eq!(control.transport_kind(), Some(TransportKind::WebSocket));
    let mut packet = [0; 2048];
    let (_, source) =
        tokio::time::timeout(Duration::from_secs(1), blackhole.recv_from(&mut packet))
            .await
            .expect("QUIC should try the blackhole before WebSocket")
            .unwrap();
    assert_eq!(source.port(), first_port);

    let second = Arc::new(DeviceIdentity::from_seed([32; 32]));
    let second_transport = Transports::new(&second).unwrap();
    let second_port = second_transport
        .quic
        .as_ref()
        .unwrap()
        .local_addr()
        .unwrap()
        .port();
    let started = tokio::time::Instant::now();
    let second = tokio::time::timeout(
        Duration::from_secs(1),
        ControlConnection::connect(info, second, second_transport),
    )
    .await
    .expect("cached WebSocket route should connect within one second")
    .unwrap();
    println!("second control connection: {:?}", started.elapsed());
    assert_eq!(second.transport_kind(), Some(TransportKind::WebSocket));
    let second_udp = async {
        loop {
            let (_, source) = blackhole.recv_from(&mut packet).await.unwrap();
            if source.port() == second_port {
                break;
            }
        }
    };
    assert!(
        tokio::time::timeout(Duration::from_millis(100), second_udp)
            .await
            .is_err(),
        "a second identity should reuse the WebSocket preference without sending QUIC"
    );
    drop((control, second));
    server.shutdown().await.unwrap();
}

#[tokio::test]
async fn simultaneous_nodes_share_discovery_and_verify_their_own_pins() {
    use std::sync::atomic::{AtomicUsize, Ordering};

    let directory = tempfile::tempdir().unwrap();
    let server = server(&directory).await;
    let server_address = format!("http://{}", server.http_addr);
    let info = kd_rendezvous::discover(&server_address).await.unwrap();
    let requests = Arc::new(AtomicUsize::new(0));
    let hits = requests.clone();
    let router = axum::Router::new().route(
        "/.well-known/kubedesk",
        axum::routing::get(move || {
            hits.fetch_add(1, Ordering::Relaxed);
            let info = info.clone();
            async move { axum::Json(info) }
        }),
    );
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let address = format!("http://{}", listener.local_addr().unwrap());
    let discovery = tokio::spawn(async move { axum::serve(listener, router).await.unwrap() });
    let node = |name, pin| {
        Node::new(NodeConfig {
            data_dir: Some(directory.path().join(name)),
            server: Some(address.clone()),
            server_key: Some(pin),
            ..Default::default()
        })
        .unwrap()
    };
    let pin = server.public_key().to_bytes();
    let host = node("host", pin);
    let controller = node("controller", pin);
    controller.set_controller_only(true).await.unwrap();
    let (host_registration, controller_registration) =
        tokio::join!(host.initialize(), controller.initialize());
    assert_ne!(
        host_registration.unwrap().device_id,
        controller_registration.unwrap().device_id
    );
    assert_eq!(requests.load(Ordering::Relaxed), 1);
    let wrong_pin = DeviceIdentity::from_seed([33; 32])
        .public_identity()
        .to_bytes();
    assert!(matches!(
        node("wrong-pin", wrong_pin).initialize().await,
        Err(kd_core::Error::Rendezvous(
            kd_rendezvous::Error::ServerKeyMismatch
        ))
    ));
    assert_eq!(requests.load(Ordering::Relaxed), 2);
    discovery.abort();
    drop((host, controller));
    server.shutdown().await.unwrap();
}

fn node(directory: &tempfile::TempDir, name: &str, address: Option<&str>) -> Arc<Node> {
    Node::new(NodeConfig {
        data_dir: Some(directory.path().join(name)),
        server: address.map(str::to_owned),
        listen: "127.0.0.1:0".parse().unwrap(),
        ..Default::default()
    })
    .unwrap()
}

struct HostLog {
    level: Level,
    message: String,
    session_id: String,
    reason: String,
    error: String,
}

struct HostLogs(Arc<Mutex<Vec<HostLog>>>);

impl Subscriber for HostLogs {
    fn enabled(&self, metadata: &Metadata<'_>) -> bool {
        *metadata.level() <= Level::INFO && metadata.target() == "kd_core::host"
    }

    fn event(&self, event: &Event<'_>) {
        let mut log = HostLog {
            level: *event.metadata().level(),
            message: String::new(),
            session_id: String::new(),
            reason: String::new(),
            error: String::new(),
        };
        event.record(&mut |field: &Field, value: &dyn Debug| match field.name() {
            "message" => log.message = format!("{value:?}"),
            "session_id" => log.session_id = format!("{value:?}"),
            "reason" => log.reason = format!("{value:?}"),
            "error" => log.error = format!("{value:?}"),
            _ => {}
        });
        self.0.lock().unwrap().push(log);
    }

    fn new_span(&self, _: &Attributes<'_>) -> Id {
        Id::from_u64(1)
    }
    fn record(&self, _: &Id, _: &Record<'_>) {}
    fn record_follows_from(&self, _: &Id, _: &Id) {}
    fn enter(&self, _: &Id) {}
    fn exit(&self, _: &Id) {}
}

async fn assert_host_startup_warning(
    resources: kd_core::ResourceFactory,
    expected_error: &str,
    expect_approval: bool,
) {
    let logs = Arc::new(Mutex::new(Vec::new()));
    let _subscriber = tracing::subscriber::set_default(HostLogs(logs.clone()));
    tokio::time::timeout(
        Duration::from_secs(10),
        LocalSet::new().run_until(async {
            let directory = tempfile::tempdir().unwrap();
            let device = node(&directory, "host", Some(""));
            let viewer = node(&directory, "viewer", Some(""));
            let mut host = device
                .host(HostConfig {
                    approval: Approval::Prompt,
                    resources: Some(resources),
                    ..Default::default()
                })
                .await
                .unwrap();
            let address = device.local_addr().unwrap();
            let key = device.public_key();
            let connecting = tokio::task::spawn_local(async move {
                viewer
                    .connect_direct(
                        address,
                        Some(key),
                        ConnectConfig {
                            permissions: vec![Permission::Chat],
                            ..Default::default()
                        },
                    )
                    .await
            });
            let mut approved = false;
            let error = loop {
                match host.next_event().await.unwrap() {
                    HostEvent::ConnectionRequest(request) => {
                        approved = host.approve(request.request_id, true);
                        assert!(approved);
                    }
                    HostEvent::Error(error) => break error,
                    HostEvent::SessionStarted { .. } => panic!("the session started"),
                    _ => {}
                }
            };
            assert_eq!(approved, expect_approval);
            assert_eq!(error, expected_error);
            connecting.abort();
            host.stop().await.unwrap();
        }),
    )
    .await
    .unwrap();
    let logs = logs.lock().unwrap();
    let matches: Vec<_> = logs
        .iter()
        .filter(|log| log.level == Level::WARN && log.error == expected_error)
        .collect();
    let [warning] = matches.as_slice() else {
        panic!(
            "expected one warning for {expected_error}, found {}",
            matches.len()
        );
    };
    assert!(warning.session_id.starts_with("local-"));
    assert_eq!(
        logs.iter()
            .filter(|log| log.level == Level::INFO
                && log.session_id == warning.session_id
                && log.message == "host session ended")
            .count(),
        1
    );
}

#[tokio::test]
async fn host_logs_a_resource_factory_failure() {
    let fail = || kd_core::Error::Connection("test resource factory failed".into());
    assert_host_startup_warning(Rc::new(move || Err(fail())), &fail().to_string(), false).await;
}

#[tokio::test]
async fn host_logs_a_display_failure_after_approval() {
    struct UnreadableDisplay;

    impl kd_capture::Capturer for UnreadableDisplay {
        fn displays(&self) -> kd_capture::Result<Vec<kd_capture::DisplayInfo>> {
            Err(kd_capture::CaptureError::Platform(
                "test display mode unavailable".into(),
            ))
        }

        fn start(
            &mut self,
            _: &str,
            _: kd_capture::CaptureOptions,
        ) -> kd_capture::Result<kd_capture::FrameReceiver> {
            panic!("capture started without display metadata");
        }

        fn stop(&mut self) -> kd_capture::Result<()> {
            Ok(())
        }
    }

    assert_host_startup_warning(
        Rc::new(|| {
            let mut resources = kd_core::pattern_resources()?;
            resources.capturer = Box::new(UnreadableDisplay);
            Ok(resources)
        }),
        "capture platform error: test display mode unavailable",
        true,
    )
    .await;
}

#[cfg(feature = "input")]
#[tokio::test]
async fn host_logs_each_session_end_once_with_its_reason() {
    let logs = Arc::new(Mutex::new(Vec::new()));
    let _subscriber = tracing::subscriber::set_default(HostLogs(logs.clone()));
    let sessions = tokio::time::timeout(
        Duration::from_secs(55),
        LocalSet::new().run_until(async {
            let directory = tempfile::tempdir().unwrap();
            let device = node(&directory, "host", None);
            let viewer = node(&directory, "viewer", None);
            let mut host = device
                .host(HostConfig {
                    password: Some("example-password".into()),
                    approval: Approval::Auto,
                    pattern: true,
                    ..Default::default()
                })
                .await
                .unwrap();
            let mut sessions = Vec::new();
            for expected in ["normal", "protocol_error", "network"] {
                let mut session = viewer
                    .connect_direct(
                        device.local_addr().unwrap(),
                        Some(device.public_key()),
                        ConnectConfig {
                            password: Some("example-password".into()),
                            permissions: vec![Permission::Input],
                            ..Default::default()
                        },
                    )
                    .await
                    .unwrap();
                let id = loop {
                    if let HostEvent::SessionStarted { session_id, .. } =
                        host.next_event().await.unwrap()
                    {
                        break session_id;
                    }
                };
                assert_eq!(id, session.session_id());
                match expected {
                    "normal" => session.close().await.unwrap(),
                    "network" => drop(session),
                    "protocol_error" => {
                        session
                            .send_input(kd_core::InputEvent::MouseButton {
                                button: kd_proto::v1::MouseButtonKind::Unspecified,
                                down: true,
                            })
                            .await
                            .unwrap();
                    }
                    _ => unreachable!(),
                }
                let reason = tokio::time::timeout(Duration::from_secs(40), async {
                    loop {
                        if let HostEvent::SessionEnded {
                            session_id,
                            reason_code,
                            ..
                        } = host.next_event().await.unwrap()
                        {
                            assert_eq!(session_id, id);
                            break reason_code;
                        }
                    }
                })
                .await
                .unwrap_or_else(|_| panic!("no host event for {expected} on {id}"));
                if expected == "protocol_error" {
                    // The input error can outlive the Close exchange and surface as a disconnect.
                    assert!(matches!(reason, "protocol_error" | "network"));
                    let error = tokio::time::timeout(Duration::from_secs(5), async {
                        loop {
                            if let HostEvent::Error(error) = host.next_event().await.unwrap() {
                                break error;
                            }
                        }
                    })
                    .await
                    .unwrap();
                    assert!(error.contains("invalid pointer button"), "{error}");
                } else {
                    assert_eq!(reason, expected);
                }
                sessions.push((id, reason));
            }
            host.stop().await.unwrap();
            sessions
        }),
    )
    .await
    .unwrap();

    let logs = logs.lock().unwrap();
    for (id, expected) in sessions {
        let reasons: Vec<_> = logs
            .iter()
            .filter(|log| {
                log.level == Level::INFO
                    && log.session_id == id
                    && log.message == "host session ended"
            })
            .map(|log| log.reason.as_str())
            .collect();
        assert_eq!(reasons, [expected], "{id}");
    }
}

async fn frames(session: &mut kd_core::RemoteSession) {
    let mut last = None;
    for _ in 0..30 {
        let frame = tokio::time::timeout(Duration::from_secs(10), session.next_frame())
            .await
            .unwrap()
            .unwrap();
        assert_eq!((frame.pixels.width, frame.pixels.height), (320, 180));
        if let Some(previous) = last {
            assert!(frame.pixels.pts > previous);
        }
        last = Some(frame.pixels.pts);
    }
}

#[tokio::test]
async fn app_approval_modes_distinguish_fixed_one_time_and_passwordless_requests() {
    LocalSet::new()
        .run_until(async {
            let directory = tempfile::tempdir().unwrap();
            let fixed = "example fixed password";
            let modes = [
                ApprovalMode::FixedPasswordDirect,
                ApprovalMode::PasswordDirect,
                ApprovalMode::AlwaysConfirm,
            ];
            for (kind, approvals) in [
                (
                    Some(PasswordKind::Fixed),
                    [[Some(true), None], [Some(true), None], [Some(true), Some(false)]],
                ),
                (
                    Some(PasswordKind::OneTime),
                    [[Some(true), Some(false)], [None, None], [Some(true), Some(false)]],
                ),
                (None, [[Some(true), Some(false)]; 3]),
            ] {
                let device = node(&directory, &format!("host-{kind:?}"), Some(""));
                let one_time = kind == Some(PasswordKind::OneTime);
                let mut host = device
                    .host(HostConfig {
                        approval: Approval::Mode(ApprovalMode::default()),
                        one_time,
                        password: (!one_time).then(|| fixed.into()),
                        pattern: true,
                        ..Default::default()
                    })
                    .await
                    .unwrap();
                for (mode, expected) in modes.into_iter().zip(approvals) {
                    host.set_approval_mode(mode).unwrap();
                    let viewer = node(&directory, &format!("{mode:?}-{kind:?}"), Some(""));
                    for expected_first_contact in expected {
                        let password = match kind {
                            Some(PasswordKind::Fixed) => Some(fixed.to_owned()),
                            Some(PasswordKind::OneTime) => Some(host.refresh_one_time_password().unwrap()),
                            _ => None,
                        };
                        let connect = viewer.connect_direct(
                            device.local_addr().unwrap(),
                            None,
                            ConnectConfig {
                                password,
                                permissions: vec![Permission::Chat],
                                ..Default::default()
                            },
                        );
                        tokio::pin!(connect);
                        let mut first_contact = None;
                        let mut session = tokio::time::timeout(Duration::from_secs(15), async {
                            loop {
                                tokio::select! {
                                    session = &mut connect => break session.unwrap(),
                                    request = next_approval(&mut host) => {
                                        assert!(first_contact.replace(request.first_contact).is_none());
                                        assert!(host.approve(request.request_id, true));
                                    }
                                }
                            }
                        })
                        .await
                        .unwrap();
                        assert_eq!(first_contact, expected_first_contact, "{mode:?}, {kind:?}");
                        session.close().await.unwrap();
                    }
                }
                host.stop().await.unwrap();
            }
        })
        .await;
}

#[cfg(all(feature = "screen", feature = "input"))]
#[tokio::test]
async fn only_a_fixed_password_lets_a_controller_disconnect_another() {
    LocalSet::new()
        .run_until(async {
            let directory = tempfile::tempdir().unwrap();
            let fixed = "example fixed password";
            let device = node(&directory, "host", Some(""));
            let mut host = device
                .host(HostConfig {
                    approval: Approval::Mode(ApprovalMode::PasswordDirect),
                    one_time: true,
                    password: Some(fixed.into()),
                    pattern: true,
                    ..Default::default()
                })
                .await
                .unwrap();
            let mut events = host.subscribe();
            let mut sessions = Vec::new();
            let control = [Permission::View, Permission::Input];
            for (name, password, permissions, trusted) in [
                ("Workstation", Some(fixed), &control[..], true),
                ("Guest", None, &control, false),
                ("Tablet", Some(fixed), &control[..1], false),
                ("Phone", Some(fixed), &control, true),
            ] {
                let viewer = node(&directory, name, Some(""));
                let connect = viewer.connect_direct(
                    device.local_addr().unwrap(),
                    None,
                    ConnectConfig {
                        password: Some(match password {
                            Some(fixed) => fixed.to_owned(),
                            None => host.refresh_one_time_password().unwrap(),
                        }),
                        account_display_name: Some(name.into()),
                        permissions: permissions.to_vec(),
                        ..Default::default()
                    },
                );
                tokio::pin!(connect);
                let session = loop {
                    tokio::select! {
                        session = &mut connect => break session.unwrap(),
                        // The one-time password is tried as the fixed one first, which fails.
                        event = host.next_event() => {
                            if let HostEvent::ConnectionRequest(request) = event.unwrap() {
                                assert!(host.approve(request.request_id, true));
                            }
                        }
                    }
                };
                let presence = session.collaboration().unwrap();
                let mut changes = presence.changes();
                let mut state = changes.latest();
                while state.self_id.is_none() {
                    state = changes.changed().await.unwrap();
                }
                assert_eq!(state.can_disconnect, Some(trusted), "{name}");
                sessions.push((session, presence, state.self_id.unwrap()));
            }
            let [(workstation, holder, target), guest, tablet, phone] =
                <[_; 4]>::try_from(sessions).ok().unwrap();
            holder.request_control().await.unwrap();
            holder.set_locked(true).await.unwrap();
            for (_, presence, _) in [&guest, &tablet] {
                assert!(matches!(
                    presence.disconnect(target).await,
                    Err(kd_session::Error::PermissionDenied)
                ));
            }
            assert_eq!(workstation.close_reason(), None);

            phone.1.disconnect(target).await.unwrap();
            tokio::time::timeout(Duration::from_secs(5), workstation.wait_closed())
                .await
                .unwrap();
            assert_eq!(
                workstation.close_reason(),
                Some("disconnected_by_participant")
            );
            assert_eq!(workstation.disconnected_by().as_deref(), Some("Phone"));
            let ended = tokio::time::timeout(Duration::from_secs(5), async {
                loop {
                    if let HostEvent::SessionEnded {
                        session_id,
                        reason_code,
                        disconnected_by,
                        ..
                    } = events.recv().await.unwrap()
                    {
                        break (session_id, reason_code, disconnected_by);
                    }
                }
            })
            .await
            .unwrap();
            assert_eq!(
                ended,
                (
                    workstation.session_id().to_owned(),
                    "disconnected_by_participant",
                    Some("Phone".into())
                )
            );
            for (session, ..) in [&guest, &tablet, &phone] {
                assert_eq!(session.close_reason(), None);
            }
            host.stop().await.unwrap();
        })
        .await;
}

#[tokio::test]
async fn auto_selects_direct_and_relay_only_delivers_thirty_frames() {
    LocalSet::new()
        .run_until(async {
            let directory = tempfile::tempdir().unwrap();
            let server = server(&directory).await;
            let address = format!("http://{}", server.http_addr);
            let host_node = node(&directory, "host", Some(&address));
            let mut host = host_node
                .host(HostConfig {
                    id: Some("device-one".into()),
                    approval: Approval::Auto,
                    pattern: true,
                    ..Default::default()
                })
                .await
                .unwrap();
            let viewer = node(&directory, "viewer", Some(&address));
            for path in [
                ConnectionPath::Auto,
                ConnectionPath::RelayOnly,
                ConnectionPath::DirectOnly,
            ] {
                let mut session = tokio::time::timeout(
                    Duration::from_secs(20),
                    viewer.connect(
                        "device-one",
                        ConnectConfig {
                            path,
                            ..Default::default()
                        },
                    ),
                )
                .await
                .unwrap()
                .unwrap();
                let expected = if path == ConnectionPath::RelayOnly {
                    SessionPath::RelayQuic
                } else {
                    SessionPath::Direct(kd_core::DirectRoute::Lan)
                };
                assert_eq!(session.path(), &expected);
                frames(&mut session).await;
                session
                    .send_chat("known encrypted chat marker")
                    .await
                    .unwrap();
                assert_eq!(
                    session.recv_chat().await.unwrap(),
                    "known encrypted chat marker"
                );
                println!(
                    "{path:?}: path={} frames>=30 SAS={}",
                    session.path().as_str(),
                    session.peer().sas
                );
                session.close().await.unwrap();
                let reason = tokio::time::timeout(Duration::from_secs(5), async {
                    loop {
                        if let HostEvent::SessionEnded { reason, .. } =
                            host.next_event().await.unwrap()
                        {
                            break reason;
                        }
                    }
                })
                .await
                .unwrap();
                assert!(
                    reason.starts_with("Closed("),
                    "host did not authenticate Close: {reason}"
                );
            }
            host.stop().await.unwrap();
            drop(host);
            drop(viewer);
            drop(host_node);
            server.shutdown().await.unwrap();
        })
        .await;
}

async fn relay_only_for_ten_seconds(transport: ServerTransport) {
    LocalSet::new()
        .run_until(async {
            let directory = tempfile::tempdir().unwrap();
            let server = server(&directory).await;
            let address = format!("http://{}", server.http_addr);
            let make = |name: &str| {
                Node::new(NodeConfig {
                    data_dir: Some(directory.path().join(name)),
                    server: Some(address.clone()),
                    server_transport: transport,
                    // Exercise the default dual-stack socket against an IPv4 server.
                    ..Default::default()
                })
                .unwrap()
            };
            let host_node = make("host");
            let mut host = host_node
                .host(HostConfig {
                    id: Some("device-continuous".into()),
                    approval: Approval::Auto,
                    pattern: true,
                    ..Default::default()
                })
                .await
                .unwrap();
            let viewer = make("viewer");
            let mut session = tokio::time::timeout(
                Duration::from_secs(20),
                viewer.connect(
                    "device-continuous",
                    ConnectConfig {
                        path: ConnectionPath::RelayOnly,
                        ..Default::default()
                    },
                ),
            )
            .await
            .unwrap()
            .unwrap();
            assert_eq!(
                session.path(),
                &if matches!(transport, ServerTransport::WebSocket) {
                    SessionPath::RelayWs
                } else {
                    SessionPath::RelayQuic
                }
            );
            let started = tokio::time::Instant::now();
            let mut count = 0;
            let mut last = None;
            tokio::time::timeout(Duration::from_secs(30), async {
                while count < 30 || started.elapsed() < Duration::from_secs(10) {
                    let frame = tokio::time::timeout(Duration::from_secs(5), session.next_frame())
                        .await
                        .expect("relay stopped delivering frames")
                        .expect("relay video stream closed");
                    assert_eq!((frame.pixels.width, frame.pixels.height), (320, 180));
                    assert!(last.is_none_or(|pts| frame.pixels.pts > pts));
                    last = Some(frame.pixels.pts);
                    count += 1;
                }
            })
            .await
            .unwrap_or_else(|_| panic!("relay video deadline expired after {count} frames"));
            println!(
                "relay-only {:?}: {count} frames over {:.3}s",
                session.path(),
                started.elapsed().as_secs_f64()
            );
            session.close().await.unwrap();
            let reason = tokio::time::timeout(Duration::from_secs(5), async {
                loop {
                    if let HostEvent::SessionEnded { reason, .. } = host.next_event().await.unwrap()
                    {
                        break reason;
                    }
                }
            })
            .await
            .unwrap();
            assert!(reason.starts_with("Closed("), "{reason}");
            host.stop().await.unwrap();
            drop(host);
            drop(viewer);
            drop(host_node);
            server.shutdown().await.unwrap();
        })
        .await;
}

#[tokio::test]
async fn relay_only_quic_sustains_frames_for_ten_seconds() {
    relay_only_for_ten_seconds(ServerTransport::Auto).await;
}

#[tokio::test]
async fn relay_only_websocket_sustains_frames_for_ten_seconds() {
    relay_only_for_ten_seconds(ServerTransport::WebSocket).await;
}

#[tokio::test]
async fn wrong_password_and_prompt_rejection_fail_without_starting_a_session() {
    LocalSet::new().run_until(async {
        let directory = tempfile::tempdir().unwrap();
        let server = server(&directory).await;
        let address = format!("http://{}", server.http_addr);
        let host_node = node(&directory, "host", Some(&address));
        let mut host = host_node.host(HostConfig { id: Some("device-auth".into()), password: Some("correct horse".into()), approval: Approval::Prompt, pattern: true, ..Default::default() }).await.unwrap();
        let viewer = node(&directory, "viewer", Some(&address));
        let wrong = viewer.connect("device-auth", ConnectConfig { password: Some("incorrect".into()), ..Default::default() }).await;
        assert!(wrong.is_err());
        println!("wrong password: {}", wrong.err().unwrap());
        let connect = viewer.connect("device-auth", ConnectConfig { password: Some("correct horse".into()), ..Default::default() });
        tokio::pin!(connect);
        let error = loop {
            tokio::select! {
                result = &mut connect => break result.err().expect("prompt must reject"),
                event = host.next_event() => match event.unwrap() {
                    HostEvent::ConnectionRequest(request) => { assert_eq!(request.peer.sas.len(), 6); assert!(host.approve(request.request_id, false)); }
                    HostEvent::SessionStarted { .. } => panic!("unauthorized session started"),
                    _ => {},
                }
            }
        };
        println!("prompt refused: {error}");
        host.stop().await.unwrap();
        server.shutdown().await.unwrap();
    }).await;
}

#[tokio::test]
async fn direct_without_discovery_pins_identity_and_refreshes_one_time_password() {
    LocalSet::new()
        .run_until(async {
            let directory = tempfile::tempdir().unwrap();
            let host_node = node(&directory, "host", None);
            let mut host = host_node
                .host(HostConfig {
                    one_time: true,
                    approval: Approval::Auto,
                    pattern: true,
                    ..Default::default()
                })
                .await
                .unwrap();
            let password = match host.next_event().await.unwrap() {
                HostEvent::OneTimePassword(password) => password,
                event => panic!("{event:?}"),
            };
            let viewer = node(&directory, "viewer", None);
            let mut session = viewer
                .connect_direct(
                    host_node.local_addr().unwrap(),
                    None,
                    ConnectConfig {
                        password: Some(password.clone()),
                        ..Default::default()
                    },
                )
                .await
                .unwrap();
            frames(&mut session).await;
            session.close().await.unwrap();
            let renewed = loop {
                if let HostEvent::OneTimePassword(password) = host.next_event().await.unwrap() {
                    break password;
                }
            };
            assert_ne!(renewed, password);
            assert!(
                viewer
                    .connect_direct(
                        host_node.local_addr().unwrap(),
                        Some(host_node.public_key()),
                        ConnectConfig {
                            password: Some(password),
                            ..Default::default()
                        }
                    )
                    .await
                    .is_err()
            );
            let mut session = viewer
                .connect_direct(
                    host_node.local_addr().unwrap(),
                    Some(host_node.public_key()),
                    ConnectConfig {
                        password: Some(renewed),
                        permissions: vec![Permission::Chat],
                        ..Default::default()
                    },
                )
                .await
                .unwrap();
            session.send_chat("fresh password").await.unwrap();
            assert_eq!(session.recv_chat().await.unwrap(), "fresh password");
            session.close().await.unwrap();
            host.stop().await.unwrap();
        })
        .await;
}

#[tokio::test]
async fn websocket_relay_proxy_observes_no_known_plaintext() {
    LocalSet::new().run_until(async {
        let directory = tempfile::tempdir().unwrap();
        let server = server(&directory).await;
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let proxy_addr = listener.local_addr().unwrap();
        let observed = Arc::new(Mutex::new(Vec::new()));
        let recorded = observed.clone();
        let upstream = server.http_addr;
        let mut document = server.discovery_document();
        document["ws"] = format!("ws://{proxy_addr}/kd/ws").into();
        document["relay"]["ws"] = format!("ws://{proxy_addr}/kd/ws").into();
        let router = axum::Router::new().route("/.well-known/kubedesk", axum::routing::get(move || { let document = document.clone(); async move { axum::Json(document) } }));
        let discovery_listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let address = format!("http://{}", discovery_listener.local_addr().unwrap());
        let discovery = tokio::spawn(async move { axum::serve(discovery_listener, router).await.unwrap(); });
        let proxy = tokio::spawn(async move {
            loop {
                let (stream, _) = listener.accept().await.unwrap();
                let recorded = recorded.clone();
                tokio::spawn(async move {
                    let mut client = tokio_tungstenite::accept_async(stream).await.unwrap();
                    let (mut server, _) = tokio_tungstenite::connect_async(format!("ws://{upstream}/kd/ws")).await.unwrap();
                    loop {
                        tokio::select! {
                            message = client.next() => match message {
                                Some(Ok(message)) => { if let tokio_tungstenite::tungstenite::Message::Binary(bytes) = &message { recorded.lock().unwrap().extend_from_slice(bytes); }
                                    if server.send(message).await.is_err() { break; } }
                                _ => break,
                            },
                            message = server.next() => match message {
                                Some(Ok(message)) => { if let tokio_tungstenite::tungstenite::Message::Binary(bytes) = &message { recorded.lock().unwrap().extend_from_slice(bytes); }
                                    if client.send(message).await.is_err() { break; } }
                                _ => break,
                            },
                        }
                    }
                });
            }
        });
        let make = |name: &str| Node::new(NodeConfig { data_dir: Some(directory.path().join(name)), server: Some(address.clone()), listen: "127.0.0.1:0".parse().unwrap(), server_transport: kd_core::ServerTransport::WebSocket, ..Default::default() }).unwrap();
        let host_node = make("host");
        let mut host = host_node.host(HostConfig { id: Some("device-relay".into()), approval: Approval::Auto, pattern: true, ..Default::default() }).await.unwrap();
        let viewer = make("viewer");
        let mut session = viewer.connect("device-relay", ConnectConfig { path: ConnectionPath::Auto, ..Default::default() }).await.unwrap();
        assert_eq!(session.path(), &SessionPath::RelayWs);
        frames(&mut session).await;
        let plaintext = "confidential relay marker with Unicode 测试 123456789";
        session.send_chat(plaintext).await.unwrap();
        assert_eq!(session.recv_chat().await.unwrap(), plaintext);
        session.close().await.unwrap();
        let bytes = observed.lock().unwrap().clone();
        assert!(bytes.len() > 4096);
        assert!(!bytes.windows(plaintext.len()).any(|window| window == plaintext.as_bytes()));
        println!("relay-ws: frames>=30 observed={} bytes, known plaintext absent", bytes.len());
        drop(bytes);
        host.stop().await.unwrap(); drop(host); drop(viewer); drop(host_node);
        proxy.abort(); discovery.abort();
        server.shutdown().await.unwrap();
    }).await;
}

#[tokio::test]
async fn changed_direct_key_requires_explicit_acceptance_at_the_same_address() {
    LocalSet::new()
        .run_until(async {
            let directory = tempfile::tempdir().unwrap();
            let original = node(&directory, "original", None);
            let address = original.local_addr().unwrap();
            let viewer = node(&directory, "viewer", None);
            let mut host = original
                .host(HostConfig {
                    approval: Approval::Auto,
                    pattern: true,
                    ..Default::default()
                })
                .await
                .unwrap();
            let mut session = viewer
                .connect_direct(address, None, ConnectConfig::default())
                .await
                .unwrap();
            assert!(session.peer().first_use);
            session.close().await.unwrap();
            drop(session);
            host.stop().await.unwrap();
            drop(host);
            drop(original);
            // QUIC draining can span several PTOs, especially under concurrent test load.
            let replacement = tokio::time::timeout(Duration::from_secs(10), async {
                loop {
                    match Node::new(NodeConfig {
                        data_dir: Some(directory.path().join("replacement")),
                        listen: address,
                        ..Default::default()
                    }) {
                        Ok(node) => break node,
                        Err(kd_core::Error::Transport(kd_transport::Error::Io(error)))
                            if error.kind() == std::io::ErrorKind::AddrInUse =>
                        {
                            tokio::time::sleep(Duration::from_millis(20)).await
                        }
                        Err(error) => panic!("{error}"),
                    }
                }
            })
            .await
            .unwrap();
            let mut host = replacement
                .host(HostConfig {
                    approval: Approval::Auto,
                    pattern: true,
                    ..Default::default()
                })
                .await
                .unwrap();
            let refused = viewer
                .connect_direct(address, None, ConnectConfig::default())
                .await;
            assert!(matches!(
                refused,
                Err(kd_core::Error::PeerKeyChanged { .. })
            ));
            let mut session = viewer
                .connect_direct(
                    address,
                    None,
                    ConnectConfig {
                        accept_new_key: true,
                        ..Default::default()
                    },
                )
                .await
                .unwrap();
            assert!(!session.peer().first_use);
            session.close().await.unwrap();
            drop(session);
            let mut session = viewer
                .connect_direct(address, None, ConnectConfig::default())
                .await
                .unwrap();
            session.close().await.unwrap();
            println!("TOFU: key rotation rejected, explicitly accepted, then matched persistently");
            host.stop().await.unwrap();
        })
        .await;
}

// A small authenticated false-plan server exercises the key delivered by control
// independently of the actual host's Noise identity.
#[tokio::test]
async fn false_server_plan_key_is_rejected_by_noise() {
    LocalSet::new().run_until(async {
        let directory = tempfile::tempdir().unwrap();
        let identity = Arc::new(DeviceIdentity::generate().unwrap());
        let endpoint = QuicEndpoint::bind("127.0.0.1:0".parse().unwrap(), *identity.to_seed(), QuicOptions::default()).unwrap();
        let host_key = Arc::new(DeviceIdentity::generate().unwrap());
        let false_key = DeviceIdentity::generate().unwrap().public_identity();
        let http = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let http_addr = http.local_addr().unwrap();
        let document = serde_json::json!({"version":1,"server_key":base64::Engine::encode(&base64::prelude::BASE64_STANDARD, identity.public_identity().as_bytes()), "quic":endpoint.local_addr().unwrap().to_string(), "ws":format!("ws://{http_addr}/kd/ws"),"api":format!("http://{http_addr}/api"), "relay":{"quic":endpoint.local_addr().unwrap().to_string(),"ws":format!("ws://{http_addr}/kd/ws")}});
        // Relay is intentionally paired to a device holding another key.
        let router = axum::Router::new().route("/.well-known/kubedesk", axum::routing::get(move || { let doc = document.clone(); async move { axum::Json(doc) } }));
        let http_task = tokio::spawn(async move { axum::serve(http, router).await.unwrap(); });
        let server_task = tokio::spawn(async move {
            let link = endpoint.accept().await.unwrap();
            let (send, recv) = link.accept_stream().await.unwrap();
            let mut control = FalseControl::accept(send, recv, &identity).await;
            assert!(matches!(control.recv().await.payload,
                Some(Payload::RegistrationSessions(list)) if list.active_session_ids.is_empty()));
            assert!(matches!(control.recv().await.payload, Some(Payload::Register(_))));
            control.send(Payload::RegisterResult(kd_proto::v1::RegisterResult { status: RegisterStatus::Success as i32, observed_candidate: None, id: "viewer-key".into() })).await;
            assert!(matches!(control.recv().await.payload, Some(Payload::ConnectRequest(_))));
            control.send(Payload::ConnectPlan(kd_proto::v1::ConnectPlan { token: vec![7;16], device_public_key: false_key.to_bytes().to_vec(), device_candidates: vec![], relay_endpoints: vec![], ..Default::default() })).await;
            let relay = endpoint.accept().await.unwrap();
            let (send, recv) = relay.accept_stream().await.unwrap();
            let mut bootstrap = FalseControl::accept(send, recv, &identity).await;
            assert!(matches!(bootstrap.recv().await.payload, Some(Payload::RelayBind(bind)) if bind.role == PeerRole::Controller as i32));
            bootstrap.send(Payload::RelayBound(kd_proto::v1::RelayBound {})).await;
            bootstrap.send.shutdown().await.unwrap();
            let mut byte = [0]; assert_eq!(bootstrap.recv.read(&mut byte).await.unwrap(), 0);
            drop(bootstrap);
            let mut peers = kd_crypto::MemoryKnownPeers::new();
            let _ = kd_session::SecureSession::establish(Box::new(relay), kd_session::Role::Device,
                kd_session::runtime::SessionIdentity { key: &host_key, id: "device-false", name: "Example host" },
                kd_session::runtime::ExpectedPeer { id: "viewer-key", public_key: None }, &mut peers).await;
        });
        let viewer = node(&directory, "viewer", Some(&format!("http://{http_addr}")));
        let result = viewer.connect("device-false", ConnectConfig { path: ConnectionPath::RelayOnly, ..Default::default() }).await;
        assert!(matches!(result, Err(kd_core::Error::PeerKeyChanged { .. })), "{:?}", result.err());
        println!("false device key: PeerKeyChanged; authentication not started");
        server_task.await.unwrap(); http_task.abort();
    }).await;
}

struct FalseControl {
    send: kd_transport::BoxSendStream,
    recv: kd_transport::BoxRecvStream,
    crypto: kd_crypto::ServerConnection,
}
impl FalseControl {
    async fn accept(
        mut send: kd_transport::BoxSendStream,
        mut recv: kd_transport::BoxRecvStream,
        identity: &DeviceIdentity,
    ) -> Self {
        let mut handshake = kd_crypto::ServerHandshake::responder(identity).unwrap();
        let length = recv.read_u32().await.unwrap() as usize;
        let mut bytes = vec![0; length];
        recv.read_exact(&mut bytes).await.unwrap();
        handshake.read_message(&bytes).unwrap();
        let message = handshake.write_message(&[]).unwrap();
        send.write_u32(message.len() as u32).await.unwrap();
        send.write_all(&message).await.unwrap();
        send.flush().await.unwrap();
        Self {
            send,
            recv,
            crypto: handshake.finish().unwrap(),
        }
    }
    async fn send(&mut self, payload: Payload) {
        use prost::Message;
        let bytes = self
            .crypto
            .write_message(
                &RendezvousMessage {
                    payload: Some(payload),
                }
                .encode_to_vec(),
            )
            .unwrap();
        self.send.write_u32(bytes.len() as u32).await.unwrap();
        self.send.write_all(&bytes).await.unwrap();
        self.send.flush().await.unwrap();
    }
    async fn recv(&mut self) -> RendezvousMessage {
        use prost::Message;
        let length = self.recv.read_u32().await.unwrap() as usize;
        let mut bytes = vec![0; length];
        self.recv.read_exact(&mut bytes).await.unwrap();
        RendezvousMessage::decode(self.crypto.read_message(&bytes).unwrap().as_slice()).unwrap()
    }
}

#[tokio::test]
async fn host_controls_are_authoritative_and_disconnect_only_the_selected_session() {
    LocalSet::new()
        .run_until(async {
            let directory = tempfile::tempdir().unwrap();
            let host_node = node(&directory, "host-controls", None);
            let mut host = host_node
                .host(HostConfig {
                    approval: Approval::Prompt,
                    pattern: true,
                    ..Default::default()
                })
                .await
                .unwrap();
            assert!(!host.has_fixed_password());
            host.set_password(Some("fixed-test-password".into()))
                .unwrap();
            assert!(host.has_fixed_password());
            host.set_password(None).unwrap();
            assert!(!host.has_fixed_password());
            let first = host.set_one_time_password_length(6).unwrap();
            assert_eq!(first.len(), 6);
            let second = host.refresh_one_time_password().unwrap();
            assert_eq!(second.len(), 6);
            assert_ne!(first, second);
            assert!(host.set_one_time_password_length(5).is_err());
            host.stop_if_idle().await.unwrap();
            drop(host);
            let mut host = host_node
                .host(HostConfig {
                    approval: Approval::Prompt,
                    pattern: true,
                    ..Default::default()
                })
                .await
                .unwrap();

            let viewer = node(&directory, "viewer-controls", None);
            let connect = viewer.connect_direct(
                host_node.local_addr().unwrap(),
                None,
                ConnectConfig {
                    permissions: vec![Permission::View, Permission::Input, Permission::Chat],
                    ..Default::default()
                },
            );
            let decision = async {
                loop {
                    if let HostEvent::ConnectionRequest(request) = host.next_event().await.unwrap()
                    {
                        assert!(request.requested_permissions.contains(&Permission::Input));
                        assert!(request.expires_at > std::time::SystemTime::now());
                        assert!(host.approve_permissions(
                            request.request_id,
                            Some(vec![
                                Permission::View,
                                Permission::Chat,
                                Permission::Terminal
                            ])
                        ));
                        break;
                    }
                }
            };
            let (session, ()) = tokio::join!(connect, decision);
            let mut session = session.unwrap();
            assert!(session.permissions().contains(&Permission::View));
            assert!(!session.permissions().contains(&Permission::Input));
            assert!(!session.permissions().contains(&Permission::Terminal));
            assert!(host.stop_if_idle().await.is_err());
            let id = session.session_id().to_owned();
            loop {
                if let HostEvent::SessionStarted {
                    session_id,
                    permissions,
                    ..
                } = host.next_event().await.unwrap()
                {
                    assert_eq!(session_id, id);
                    assert_eq!(permissions, session.permissions());
                    break;
                }
            }
            let other_viewer = node(&directory, "other-viewer-controls", None);
            let connect = other_viewer.connect_direct(
                host_node.local_addr().unwrap(),
                None,
                ConnectConfig {
                    permissions: vec![Permission::Chat],
                    ..Default::default()
                },
            );
            let decision = async {
                loop {
                    if let HostEvent::ConnectionRequest(request) = host.next_event().await.unwrap()
                    {
                        host.approve(request.request_id, true);
                        break;
                    }
                }
            };
            let (other, ()) = tokio::join!(connect, decision);
            let mut other = other.unwrap();
            assert_ne!(id, other.session_id());
            assert_eq!(host.set_one_time_password_length(8).unwrap().len(), 8);
            assert!(
                tokio::time::timeout(Duration::from_millis(50), session.wait_closed())
                    .await
                    .is_err()
            );
            assert!(host.disconnect_session(&id));
            tokio::time::timeout(Duration::from_secs(5), session.wait_closed())
                .await
                .unwrap();
            assert!(
                tokio::time::timeout(Duration::from_millis(50), other.wait_closed())
                    .await
                    .is_err()
            );
            let _ = session.close().await;
            other.close().await.unwrap();
            host.stop().await.unwrap();
        })
        .await;
}
