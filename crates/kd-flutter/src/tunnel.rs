//! A session that only forwards ports: no desktop, no texture and no input.

use super::*;

pub(super) fn register(
    session: kd_sdk::RemoteSession,
    sessions: Sessions,
    features: FeatureRegistry,
    local_root: std::path::PathBuf,
) -> SessionInfo {
    let id = session.session_id().to_owned();
    features.borrow_mut().insert(
        id.clone(),
        crate::features::Features::new(id.clone(), &session, local_root),
    );
    let info = session_info(&session, &id, 0, Vec::new(), None, None);
    let (close, closes) = mpsc::unbounded_channel();
    sessions.borrow_mut().insert(
        id.clone(),
        ViewerActor {
            // Nothing serves these two; requests are answered with an error.
            commands: mpsc::channel(1).0,
            display_commands: mpsc::channel(1).0,
            closes: close,
            switch: None,
            match_gate: Rc::default(),
        },
    );
    tokio::task::spawn_local(run(session, id, closes, sessions, features));
    info
}

async fn run(
    mut session: kd_sdk::RemoteSession,
    id: String,
    mut closes: mpsc::UnboundedReceiver<Reply<()>>,
    sessions: Sessions,
    features: FeatureRegistry,
) {
    let mut tick = tokio::time::interval(Duration::from_millis(500));
    let (reason, close_reply) = loop {
        tokio::select! {
            reply = closes.recv() => break ("local", reply),
            _ = session.wait_closed() => {
                break (session.close_reason().unwrap_or("remote"), None);
            }
            _ = tick.tick() => emit_health(
                &id,
                session.link_status(),
                session.host_input_status(),
                session.macos_screen_locked(),
            ),
        }
    };
    let result = session.close().await.map_err(BridgeError::from);
    sessions.borrow_mut().remove(&id);
    features.borrow_mut().remove(&id);
    emit(NativeEvent {
        kind: "closed".into(),
        session_id: id,
        text: reason.into(),
        ..Default::default()
    });
    closes.close();
    if let Some(reply) = close_reply {
        let _ = reply.send(result.clone());
    }
    while let Some(reply) = closes.recv().await {
        let _ = reply.send(result.clone());
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    async fn event(kind: &str) -> NativeEvent {
        tokio::time::timeout(Duration::from_secs(5), async {
            loop {
                let found = TEST_EVENTS.with(|events| {
                    let mut events = events.borrow_mut();
                    let index = events.iter().position(|event| event.kind == kind)?;
                    Some(events.remove(index))
                });
                if let Some(event) = found {
                    return event;
                }
                tokio::time::sleep(Duration::from_millis(10)).await;
            }
        })
        .await
        .expect("the event arrives")
    }

    #[test]
    fn forwards_without_a_desktop_and_ends_on_request() {
        let host_dir = tempfile::tempdir().unwrap();
        let viewer_dir = tempfile::tempdir().unwrap();
        kd_sdk::run(async {
            let host_node = KubeDesk::builder()
                .data_dir(host_dir.path())
                .server("")
                .listen("127.0.0.1:0".parse().unwrap())
                .build()
                .unwrap();
            let mut host = host_node
                .host(kd_sdk::HostOptions {
                    approval: kd_sdk::Approval::Auto,
                    pattern: true,
                    ..Default::default()
                })
                .await
                .unwrap();
            let viewer = KubeDesk::builder()
                .data_dir(viewer_dir.path())
                .server("")
                .build()
                .unwrap();
            let sessions = Sessions::default();
            let features = FeatureRegistry::default();
            let info = open_session(
                viewer,
                Target::Peer {
                    id: host_node.local_addr().unwrap().to_string(),
                    password: None,
                    remember_password: false,
                },
                kd_sdk::ConnectOptions {
                    permissions: vec![kd_sdk::Permission::Tunnel],
                    ..Default::default()
                },
                sessions.clone(),
                features.clone(),
                viewer_dir.path().into(),
            )
            .await
            .unwrap();
            assert_eq!(info.permissions, ["tunnel"]);
            assert!(info.displays.is_empty());

            let target = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
            let port = target.local_addr().unwrap().port();
            let calls = features.borrow()[&info.session_id].clone();
            let call = async |kind: &str| {
                let request = serde_json::json!({
                    "kind": kind, "host": "127.0.0.1", "remote_port": port, "port": 0,
                });
                let reply = calls.call(&request.to_string()).await.unwrap();
                serde_json::from_str::<serde_json::Value>(&reply).unwrap()
            };
            assert_eq!(call("forward_probe").await, "open");
            let forward = call("forward_open").await;
            let client = tokio::net::TcpStream::connect(forward["address"].as_str().unwrap())
                .await
                .unwrap();
            let connections = async || {
                let event: serde_json::Value =
                    serde_json::from_str(&event("forward").await.text).unwrap();
                assert_eq!(event["handle"], forward["id"]);
                event["connections"].clone()
            };
            assert_eq!(connections().await, 1);
            drop((client, target));
            assert_eq!(connections().await, 0);
            assert_eq!(call("forward_probe").await, "refused");

            let (reply, closed) = oneshot::channel();
            let closes = sessions.borrow()[&info.session_id].closes.clone();
            closes.send(reply).unwrap();
            closed.await.unwrap().unwrap();
            let end = event("closed").await;
            assert_eq!(
                (end.session_id, end.text),
                (info.session_id, "local".into())
            );
            assert!(sessions.borrow().is_empty());
            assert!(features.borrow().is_empty());
            host.stop().await.unwrap();
        })
        .unwrap();
    }
}
