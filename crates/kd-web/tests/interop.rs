#![cfg(not(target_arch = "wasm32"))]

use futures::{SinkExt, StreamExt};
use kd_core::{Approval, HostConfig, HostEvent, Node, NodeConfig};
use kd_server::{Config, RunningServer};
use kd_web::Engine;
use std::{collections::HashSet, sync::Arc, time::Duration};
use tokio::{net::TcpStream, task::LocalSet};
use tokio_tungstenite::{MaybeTlsStream, WebSocketStream, tungstenite::Message};

type Socket = WebSocketStream<MaybeTlsStream<TcpStream>>;

async fn browser(server: &RunningServer, password: &str, expect_success: bool) {
    let mut engine = Engine::new(&[17; 32], &server.public_key().to_bytes()).unwrap();
    let url = format!("ws://{}/kd/ws", server.http_addr);
    let (socket, _) = tokio_tungstenite::connect_async(&url).await.unwrap();
    let mut sockets: [Option<Socket>; 2] = [Some(socket), None];
    engine.socket_open(0).unwrap();
    let start = std::time::Instant::now();
    let mut tick = tokio::time::interval(Duration::from_millis(20));
    let mut frames = HashSet::new();
    let mut saw_ready = false;
    let mut closing = false;
    let mut sent_input = false;
    let mut failed = false;
    tokio::time::timeout(Duration::from_secs(40), async {
        loop {
            engine.tick(start.elapsed().as_micros() as u64).unwrap();
            for (id, socket) in sockets.iter_mut().enumerate() {
                while let Some(bytes) = engine.take_output(id as u8) {
                    socket.as_mut().unwrap().send(Message::Binary(bytes.into())).await.unwrap();
                }
            }
            while let Some(event) = engine.next_event() {
                let meta: serde_json::Value = serde_json::from_str(&event.metadata()).unwrap();
                if !matches!(meta["type"].as_str(), Some("rtt" | "video")) { eprintln!("browser event={} elapsed={:?}", meta["type"], start.elapsed()); }
                match meta["type"].as_str().unwrap() {
                    "registered" => engine.connect("device-web", Some(password.as_bytes().to_vec()), &[2, 3], 0).unwrap(),
                    "relay" => {
                        let (socket, _) = tokio_tungstenite::connect_async(meta["url"].as_str().unwrap()).await.unwrap();
                        sockets[1] = Some(socket);
                        engine.socket_open(1).unwrap();
                    }
                    "peer" => { assert_eq!(meta["sas"].as_str().unwrap().len(), 6); engine.approve_peer(true).unwrap(); }
                    "ready" => { saw_ready = true; assert_eq!(meta["codec"], 2); }
                    "displays" => {
                        let id = meta["displays"][0]["id"].as_str().unwrap();
                        engine.command(&serde_json::json!({"type":"quality","preset":2,"fps":30,"bitrate":1_000_000,"automatic":true}).to_string()).unwrap();
                        engine.input(&serde_json::json!({"type":"move","displayId":id,"x":12,"y":15}).to_string()).unwrap();
                        for action in [
                            serde_json::json!({"type":"key","code":"ControlLeft","down":true,"modifiers":1}),
                            serde_json::json!({"type":"key","code":"KeyA","down":true,"modifiers":1}),
                            serde_json::json!({"type":"key","code":"KeyA","down":false,"modifiers":1}),
                            serde_json::json!({"type":"key","code":"ControlLeft","down":false,"modifiers":0}),
                            serde_json::json!({"type":"text","text":"Hello 世界"}),
                        ] { engine.input(&action.to_string()).unwrap(); }
                        sent_input = true;
                    }
                    "video" => {
                        assert_eq!((meta["width"].as_u64(), meta["height"].as_u64()), (Some(320), Some(180)));
                        assert!(!event.data().is_empty());
                        frames.insert(meta["ptsUs"].as_u64().unwrap());
                        if frames.len() >= 31 && !closing { engine.close().unwrap(); closing = true; }
                    }
                    "closed" => { assert!(meta["authenticated"].as_bool().unwrap()); return; }
                    _ => {},
                }
            }
            // Event handlers may have queued protocol writes needed before waiting.
            for (id, socket) in sockets.iter_mut().enumerate() {
                while let Some(bytes) = engine.take_output(id as u8) {
                    socket.as_mut().unwrap().send(Message::Binary(bytes.into())).await.unwrap();
                }
            }
            let (control, relay) = sockets.split_at_mut(1);
            let (id, message) = tokio::select! {
                message = control[0].as_mut().unwrap().next() => (0, message),
                message = async { match &mut relay[0] { Some(socket) => socket.next().await, None => std::future::pending().await } } => (1, message),
                _ = tick.tick() => continue,
            };
            match message.unwrap().unwrap() {
                Message::Binary(bytes) => {
                    if let Err(error) = engine.feed(id, &bytes) {
                        if expect_success { panic!("browser failed: {error}"); }
                        assert!(error.to_string().contains("auth") || error.to_string().contains("confirm"), "unexpected password error: {error}");
                        failed = true;
                        return;
                    }
                }
                Message::Ping(_) | Message::Pong(_) => {},
                other => panic!("unexpected socket {id} message: {other:?}; ready={saw_ready} frames={} elapsed={:?}", frames.len(), start.elapsed()),
            }
        }
    }).await.unwrap();
    if expect_success {
        assert!(saw_ready && sent_input && frames.len() > 30);
    } else {
        assert!(failed && !saw_ready && frames.is_empty());
    }
    for socket in sockets.iter_mut().flatten() {
        let _ = socket.close(None).await;
    }
}

#[tokio::test]
async fn native_host_interoperates_with_browser_bytes_and_rejects_wrong_password() {
    let _ = tracing_subscriber::fmt()
        .with_env_filter(tracing_subscriber::EnvFilter::from_default_env())
        .try_init();
    LocalSet::new()
        .run_until(async {
            let directory = tempfile::tempdir().unwrap();
            let server = kd_server::start(Config {
                data_dir: directory.path().join("server"),
                http_listen: "127.0.0.1:0".parse().unwrap(),
                quic_listen: Some("127.0.0.1:0".parse().unwrap()),
                public_url: "http://127.0.0.1:0".into(),
                ..Default::default()
            })
            .await
            .unwrap();
            let node = Node::new(NodeConfig {
                data_dir: Some(directory.path().join("host")),
                server: Some(format!("http://{}", server.http_addr)),
                listen: "127.0.0.1:0".parse().unwrap(),
                ..Default::default()
            })
            .unwrap();
            let mut host = Arc::clone(&node)
                .host(HostConfig {
                    id: Some("device-web".into()),
                    password: Some("browser test password".into()),
                    approval: Approval::Auto,
                    pattern: true,
                    one_time: true,
                    ..Default::default()
                })
                .await
                .unwrap();
            browser(&server, "browser test password", true).await;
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
            assert!(reason.starts_with("Closed("), "host close: {reason}");
            browser(&server, "incorrect password", false).await;
            host.stop().await.unwrap();
            drop(host);
            drop(node);
            server.shutdown().await.unwrap();
        })
        .await;
}

#[test]
fn malformed_transport_poisoning_and_unauthenticated_input_are_rejected() {
    let key = kd_crypto::DeviceIdentity::from_seed([33; 32])
        .public_identity()
        .to_bytes();
    let mut engine = Engine::new(&[12; 32], &key).unwrap();
    assert!(
        engine
            .input(r#"{"type":"text","text":"no access"}"#)
            .is_err()
    );
    engine.socket_open(0).unwrap();
    assert!(engine.feed(0, &[255, 0, 0, 0, 0, 0, 0, 0, 0]).is_err());
    assert!(
        engine
            .feed(0, &[7, 0, 0, 0, 0, 0, 0, 0, 8, 0, 0, 0, 0, 0, 0, 0, 0])
            .is_err()
    );
}
