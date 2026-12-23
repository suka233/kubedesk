use std::{sync::Arc, time::Duration};

use futures::{SinkExt, StreamExt};
use kd_core::{
    Approval, ConnectConfig, ConnectionPath, HostConfig, HostEvent, Node, NodeConfig,
    ServerTransport, SessionPath,
};
use tokio::{
    sync::watch,
    task::{JoinSet, LocalSet},
};

#[tokio::test]
async fn websocket_outage_gets_a_fresh_relay_token_and_resumes_the_original_session() {
    exercise_recovery(false).await;
}

#[tokio::test]
async fn administrator_can_terminate_the_replacement_relay_record() {
    exercise_recovery(true).await;
}

#[tokio::test]
async fn restarted_device_ends_a_session_that_needs_approval() {
    exercise_device_restart(ConnectionPath::RelayOnly).await;
}

#[tokio::test]
async fn restarted_device_can_reopen_a_pinned_direct_session() {
    exercise_device_restart(ConnectionPath::DirectOnly).await;
}

async fn exercise_device_restart(path: ConnectionPath) {
    LocalSet::new()
        .run_until(async {
            let directory = tempfile::tempdir().unwrap();
            let server = kd_server::start(kd_server::Config {
                data_dir: directory.path().join("server"),
                http_listen: "127.0.0.1:0".parse().unwrap(),
                public_url: "http://127.0.0.1:0".into(),
                ..Default::default()
            })
            .await
            .unwrap();
            let loopback = "127.0.0.1:0".parse().unwrap();
            let node = |name: &str, listen| {
                Node::new(NodeConfig {
                    data_dir: Some(directory.path().join(name)),
                    server: Some(format!("http://{}", server.http_addr)),
                    server_transport: ServerTransport::WebSocket,
                    listen,
                    ..Default::default()
                })
                .unwrap()
            };
            let host_config = |approval| HostConfig {
                id: Some("device-recovery".into()),
                approval,
                pattern: true,
                ..Default::default()
            };
            let device = node("device", loopback);
            let address = device.local_addr().unwrap();
            let identity = device.public_key();
            let host = device.host(host_config(Approval::Auto)).await.unwrap();
            let controller = node("controller", loopback);
            let target = if path == ConnectionPath::DirectOnly {
                address.to_string()
            } else {
                "device-recovery".to_owned()
            };
            let config = ConnectConfig { path, ..Default::default() };
            let mut session = if path == ConnectionPath::DirectOnly {
                controller.connect_direct(address, None, config.clone()).await.unwrap()
            } else {
                Box::pin(controller.connect(&target, config.clone())).await.unwrap()
            };
            session.next_frame().await.unwrap();

            // Losing the process does not deliver the graceful host-shutdown message.
            drop(host);
            device.disconnect_server().await;
            let retired = Arc::downgrade(&device);
            drop(device);
            tokio::time::timeout(Duration::from_secs(6), async {
                while retired.strong_count() != 0
                    || (path == ConnectionPath::DirectOnly
                        && std::net::UdpSocket::bind(address).is_err())
                {
                    tokio::time::sleep(Duration::from_millis(10)).await;
                }
            })
            .await
            .expect("old device node did not shut down");
            let listen = if path == ConnectionPath::DirectOnly { address } else { loopback };
            let replacement = node("device", listen);
            assert_eq!(replacement.public_key(), identity);
            let approval = if path == ConnectionPath::DirectOnly {
                Approval::Auto
            } else {
                Approval::Prompt
            };
            let mut host = replacement
                .host(host_config(approval))
                .await
                .unwrap();
            assert_eq!(host.id(), Some("device-recovery"));

            tokio::time::timeout(Duration::from_secs(12), session.wait_closed())
                .await
                .expect("session kept trying to resume after the device restarted");
            assert_eq!(session.close_reason(), Some("peer_session_lost"));
            let reopened = tokio::time::timeout(Duration::from_secs(8), async {
                tokio::select! {
                    result = Box::pin(controller.connect_unattended(&target, &session, config)) => result,
                    () = async {
                        while !matches!(host.next_event().await.unwrap(), HostEvent::ConnectionRequest(_)) {}
                    } => panic!("unattended reconnection opened an approval prompt"),
                }
            })
            .await
            .unwrap();
            if matches!(approval, Approval::Prompt) {
                assert!(matches!(reopened, Err(kd_core::Error::Session(kd_session::Error::SessionNotResumable(end))) if end.reason() == kd_proto::v1::CloseReason::HostShutdown));
            } else {
                let mut next = reopened.unwrap();
                assert_eq!(next.peer().public_key, identity);
                assert_ne!(next.session_id(), session.session_id());
                assert_eq!(next.next_frame().await.unwrap().path_generation, 0);
                next.close().await.unwrap();
            }
            host.stop().await.unwrap();
            server.shutdown().await.unwrap();
        })
        .await;
}

async fn exercise_recovery(administrative_close: bool) {
    tokio::time::timeout(Duration::from_secs(45), LocalSet::new().run_until(async {
        let directory = tempfile::tempdir().unwrap();
        let config = kd_server::Config {
            data_dir: directory.path().join("server"), http_listen: "127.0.0.1:0".parse().unwrap(), quic_listen: Some("127.0.0.1:0".parse().unwrap()), public_url: "http://127.0.0.1:0".into(), ..Default::default()
        };
        if administrative_close { kd_server::create_admin(&config, "admin".into(), "admin-test-password".into()).await.unwrap(); }
        let server = kd_server::start(config).await.unwrap();
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let proxy_address = listener.local_addr().unwrap(); let upstream = server.http_addr;
        let (fault, fault_rx) = watch::channel(0u64);
        let proxy = tokio::spawn(async move {
            let mut connections = JoinSet::new();
            loop {
                tokio::select! {
                    accepted = listener.accept() => {
                        let (socket, _) = accepted.unwrap(); let mut fault = fault_rx.clone(); fault.borrow_and_update();
                        connections.spawn(async move {
                            let mut client = tokio_tungstenite::accept_async(socket).await.unwrap();
                            let (mut server, _) = tokio_tungstenite::connect_async(format!("ws://{upstream}/kd/ws")).await.unwrap();
                            loop {
                                tokio::select! {
                                    message = client.next() => match message { Some(Ok(message)) => if server.send(message).await.is_err() { return; }, _ => return },
                                    message = server.next() => match message { Some(Ok(message)) => if client.send(message).await.is_err() { return; }, _ => return },
                                    _ = fault.changed() => return,
                                }
                            }
                        });
                    }
                    _ = connections.join_next(), if !connections.is_empty() => {},
                }
            }
        });
        let mut document = server.discovery_document();
        document["ws"] = format!("ws://{proxy_address}/kd/ws").into();
        document["relay"]["ws"] = format!("ws://{proxy_address}/kd/ws").into();
        let discovery_listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let address = format!("http://{}", discovery_listener.local_addr().unwrap());
        let router = axum::Router::new().route("/.well-known/kubedesk", axum::routing::get(move || { let document = document.clone(); async { axum::Json(document) } }));
        let discovery = tokio::spawn(async move { axum::serve(discovery_listener, router).await.unwrap(); });
        let node = |name: &str| Node::new(NodeConfig {
            data_dir: Some(directory.path().join(name)), server: Some(address.clone()), listen: "127.0.0.1:0".parse().unwrap(), server_transport: ServerTransport::WebSocket, ..Default::default()
        }).unwrap();
        let host_node = node("host"); let viewer = node("viewer");
        let mut host = Arc::clone(&host_node).host(HostConfig { id: Some("device-recovery".into()), approval: Approval::Auto, pattern: true, ..Default::default() }).await.unwrap();
        let mut session = viewer.connect("device-recovery", ConnectConfig { path: ConnectionPath::RelayOnly, ..Default::default() }).await.unwrap();
        let first = session.next_frame().await.unwrap(); assert_eq!(first.path_generation, 0);
        let original_id = session.session_id().to_owned(); let original_sas = session.peer().sas.clone();
        session.send_chat("before outage").await.unwrap(); assert_eq!(session.recv_chat().await.unwrap(), "before outage");
        tokio::time::timeout(Duration::from_secs(3), async { loop { if matches!(host.next_event().await.unwrap(), HostEvent::SessionStarted { .. }) { break; } } }).await.unwrap();
        fault.send_replace(1);
        session.send_chat("queued during outage").await.unwrap();
        let started = std::time::Instant::now();
        tokio::time::timeout(Duration::from_secs(10), async {
            loop { let frame = session.next_frame().await.expect("original session ended"); if frame.path_generation > 0 { break; } }
            assert_eq!(session.recv_chat().await.unwrap(), "queued during outage");
            while session.server_session_id().as_deref() == Some(original_id.as_str()) { tokio::time::sleep(Duration::from_millis(1)).await; }
        }).await.unwrap();
        let recovered_in = started.elapsed();
        assert_eq!(session.session_id(), original_id); assert_eq!(session.peer().sas, original_sas);
        assert_ne!(session.server_session_id().as_deref(), Some(original_id.as_str()));
        assert_eq!(session.path(), &SessionPath::RelayWs);
        session.send_chat("after recovery").await.unwrap(); assert_eq!(session.recv_chat().await.unwrap(), "after recovery");
        tokio::time::sleep(Duration::from_millis(700)).await;
        session.send_chat("recovered relay remains live").await.unwrap(); assert_eq!(session.recv_chat().await.unwrap(), "recovered relay remains live");
        if administrative_close {
            let router = server.router();
            let (status, login) = post(&router, "/auth/login", "", Some(serde_json::json!({"username":"admin", "password":"admin-test-password"}))).await;
            assert_eq!(status, 200);
            let id = session.server_session_id().unwrap();
            let (status, _) = post(&router, &format!("/sessions/{id}/terminate"), login["access_token"].as_str().unwrap(), None).await;
            assert_eq!(status, 204);
            let end = tokio::time::timeout(Duration::from_secs(3), session.wait_closed()).await.unwrap();
            assert!(end.starts_with("Closed(") || end.starts_with("Disconnected("), "{end}");
            assert_eq!(session.close_reason(), Some("ended_by_policy"));
            assert_eq!(session.close().await.is_ok(), end.starts_with("Closed("));
        } else { session.close().await.unwrap(); }
        tokio::time::timeout(Duration::from_secs(5), async {
            loop { match host.next_event().await.unwrap() {
                HostEvent::SessionStarted { .. } => panic!("recovery repeated application authentication"),
                HostEvent::Error(error) => panic!("host recovery failed: {error}"),
                HostEvent::SessionEnded { reason, .. } => { assert!(reason.starts_with("Closed(") || (administrative_close && reason.starts_with("Disconnected(")), "{reason}"); break; },
                _ => {},
            } }
        }).await.unwrap();
        eprintln!("WebSocket recovery: fresh relay token, stable session ID/SAS, queued chat restored in {:?}", recovered_in);
        if administrative_close { eprintln!("administrative termination: replacement rendezvous ID cancelled the original session"); }
        host.stop().await.unwrap(); drop(host); drop(session); drop(viewer); drop(host_node);
        proxy.abort(); discovery.abort(); server.shutdown().await.unwrap();
    })).await.unwrap();
}

/// A suspended application finds its connections dead, but nothing has told it yet.
#[tokio::test]
async fn returning_to_the_foreground_replaces_silent_links_within_seconds() {
    LocalSet::new()
        .run_until(async {
            let directory = tempfile::tempdir().unwrap();
            let server = kd_server::start(kd_server::Config {
                data_dir: directory.path().join("server"),
                http_listen: "127.0.0.1:0".parse().unwrap(),
                public_url: "http://127.0.0.1:0".into(),
                ..Default::default()
            })
            .await
            .unwrap();
            let upstream = server.http_addr;
            let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
            let proxy_address = listener.local_addr().unwrap();
            // Connections go silent on a fault, but stay open. New ones work, and so does the
            // first one, over which the device hears from the server.
            let (fault, silent) = watch::channel(());
            let proxy = tokio::spawn(async move {
                let mut connections = JoinSet::new();
                loop {
                    let (mut client, _) = listener.accept().await.unwrap();
                    let mut silent = silent.clone();
                    silent.borrow_and_update();
                    let first = connections.is_empty();
                    connections.spawn(async move {
                        let mut server = tokio::net::TcpStream::connect(upstream).await.unwrap();
                        tokio::select! {
                            _ = tokio::io::copy_bidirectional(&mut client, &mut server) => {}
                            _ = silent.changed(), if !first => std::future::pending().await,
                        }
                    });
                }
            });
            let mut document = server.discovery_document();
            document["ws"] = format!("ws://{proxy_address}/kd/ws").into();
            document["relay"]["ws"] = format!("ws://{proxy_address}/kd/ws").into();
            let discovery = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
            let address = format!("http://{}", discovery.local_addr().unwrap());
            let router = axum::Router::new().route(
                "/.well-known/kubedesk",
                axum::routing::get(move || async { axum::Json(document) }),
            );
            let discovery = tokio::spawn(async move {
                axum::serve(discovery, router).await.unwrap();
            });
            let node = |name: &str| {
                Node::new(NodeConfig {
                    data_dir: Some(directory.path().join(name)),
                    server: Some(address.clone()),
                    listen: "127.0.0.1:0".parse().unwrap(),
                    server_transport: ServerTransport::WebSocket,
                    ..Default::default()
                })
                .unwrap()
            };
            let device = node("device");
            let mut host = device
                .host(HostConfig {
                    id: Some("device-recovery".into()),
                    approval: Approval::Auto,
                    pattern: true,
                    ..Default::default()
                })
                .await
                .unwrap();
            let viewer = node("viewer");
            let config = ConnectConfig {
                path: ConnectionPath::RelayOnly,
                ..Default::default()
            };
            let mut session = Box::pin(viewer.connect("device-recovery", config))
                .await
                .unwrap();
            session.next_frame().await.unwrap();
            let relay_id = session.server_session_id();

            fault.send_replace(());
            let returned = std::time::Instant::now();
            viewer.reconnect_server();
            // Unnoticed, the silence would last until the heartbeats time out after 15 seconds.
            tokio::time::timeout(Duration::from_secs(10), async {
                while session.server_session_id() == relay_id {
                    tokio::time::sleep(Duration::from_millis(10)).await;
                }
                session.send_chat("after the return").await.unwrap();
                assert_eq!(session.recv_chat().await.unwrap(), "after the return");
            })
            .await
            .expect("the session kept waiting on dead links");
            eprintln!("back after {:?}", returned.elapsed());

            session.close().await.unwrap();
            host.stop().await.unwrap();
            proxy.abort();
            discovery.abort();
            server.shutdown().await.unwrap();
        })
        .await;
}

async fn post(
    router: &axum::Router,
    path: &str,
    token: &str,
    body: Option<serde_json::Value>,
) -> (u16, serde_json::Value) {
    use tower::ServiceExt;
    let mut request = axum::http::Request::builder()
        .method("POST")
        .uri(format!("/api/v1{path}"))
        .header("Content-Type", "application/json");
    if !token.is_empty() {
        request = request.header("Authorization", format!("Bearer {token}"));
    }
    let mut request = request
        .body(body.map_or_else(axum::body::Body::empty, |body| {
            axum::body::Body::from(body.to_string())
        }))
        .unwrap();
    request.extensions_mut().insert(axum::extract::ConnectInfo(
        "127.0.0.1:12345".parse::<std::net::SocketAddr>().unwrap(),
    ));
    let response = router.clone().oneshot(request).await.unwrap();
    let status = response.status().as_u16();
    let bytes = axum::body::to_bytes(response.into_body(), 2 * 1024 * 1024)
        .await
        .unwrap();
    (
        status,
        if bytes.is_empty() {
            serde_json::Value::Null
        } else {
            serde_json::from_slice(&bytes).unwrap()
        },
    )
}
