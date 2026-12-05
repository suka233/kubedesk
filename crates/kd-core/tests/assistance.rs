#![cfg(all(feature = "assist", feature = "input"))]

use kd_core::{
    Approval, ConnectConfig, HostConfig, HostEvent, HostPolicy, InputEvent, Node, NodeConfig,
    Permission as P, PowerAction, PrivacyGuard, SystemBackend,
};
use std::{
    sync::{
        Arc, Mutex,
        atomic::{AtomicUsize, Ordering},
    },
    time::Duration,
};
use tokio::task::LocalSet;

#[derive(Default)]
struct System {
    calls: Mutex<Vec<PowerAction>>,
    privacy: Arc<AtomicUsize>,
}
struct Guard(Arc<AtomicUsize>);
impl PrivacyGuard for Guard {}
impl Drop for Guard {
    fn drop(&mut self) {
        self.0.fetch_sub(1, Ordering::SeqCst);
    }
}
impl SystemBackend for System {
    fn power(&self, action: PowerAction) -> kd_assist::Result<()> {
        self.calls.lock().unwrap().push(action);
        Ok(())
    }
    fn privacy(&self, _: bool) -> kd_assist::Result<Box<dyn PrivacyGuard>> {
        self.privacy.fetch_add(1, Ordering::SeqCst);
        Ok(Box::new(Guard(self.privacy.clone())))
    }
    fn macs(&self) -> kd_assist::Result<Vec<[u8; 6]>> {
        Ok(vec![[2, 0, 94, 16, 0, 1]])
    }
}
fn node(root: &std::path::Path, name: &str) -> Arc<Node> {
    Node::new(NodeConfig {
        data_dir: Some(root.join(name)),
        listen: "127.0.0.1:0".parse().unwrap(),
        ..Default::default()
    })
    .unwrap()
}

#[cfg(feature = "agent")]
#[tokio::test]
async fn desktop_permission_updates_cannot_add_unverified_agent_access() {
    LocalSet::new()
        .run_until(async {
            let root = tempfile::tempdir().unwrap();
            let host_node = node(root.path(), "host");
            let viewer = node(root.path(), "viewer");
            let grants = vec![P::Input, P::Chat, P::Agent];
            let mut host = host_node
                .host(HostConfig {
                    pattern: true,
                    approval: Approval::Auto,
                    agent: kd_core::AgentPolicy {
                        enabled: true,
                        ..Default::default()
                    },
                    policy: HostPolicy {
                        permissions: grants.clone(),
                        ..Default::default()
                    },
                    ..Default::default()
                })
                .await
                .unwrap();
            let rejected = viewer
                .connect_direct(
                    host_node.local_addr().unwrap(),
                    None,
                    ConnectConfig {
                        permissions: grants.clone(),
                        ..Default::default()
                    },
                )
                .await;
            assert!(matches!(
                rejected,
                Err(kd_core::Error::Session(kd_session::Error::PermissionDenied))
            ));
            let mut session = viewer
                .connect_direct(
                    host_node.local_addr().unwrap(),
                    None,
                    ConnectConfig {
                        permissions: vec![P::Input, P::Chat],
                        ..Default::default()
                    },
                )
                .await
                .unwrap();
            assert!(!session.permissions().contains(&P::Agent));
            let session_id = loop {
                if let HostEvent::SessionStarted { session_id, .. } =
                    host.next_event().await.unwrap()
                    && session_id == session.session_id()
                {
                    break session_id;
                }
            };
            host.set_session_permissions(&session_id, vec![P::Chat])
                .unwrap();
            tokio::time::timeout(Duration::from_secs(3), async {
                while session.permissions() != [P::Chat] {
                    tokio::task::yield_now().await;
                }
            })
            .await
            .unwrap();
            assert!(matches!(
                host.set_session_permissions(&session_id, grants),
                Err(kd_core::Error::Session(kd_session::Error::PermissionDenied))
            ));
            host.set_session_permissions(&session_id, vec![P::Input, P::Chat])
                .unwrap();
            tokio::time::timeout(Duration::from_secs(3), async {
                while !session.permissions().contains(&P::Input) {
                    tokio::task::yield_now().await;
                }
            })
            .await
            .unwrap();
            assert!(!session.permissions().contains(&P::Agent));
            session.close().await.unwrap();
            host.stop().await.unwrap();
        })
        .await;
}

#[tokio::test]
async fn host_api_regrants_permissions_view_only_blocks_input_and_wake_uses_reported_mac() {
    LocalSet::new()
        .run_until(async {
            let root = tempfile::tempdir().unwrap();
            let host_node = node(root.path(), "host");
            let viewer = node(root.path(), "viewer");
            let system = Arc::new(System::default());
            let grants = vec![P::Input, P::Chat, P::Privacy, P::Restart];
            let mut host = host_node
                .host(HostConfig {
                    pattern: true,
                    approval: Approval::Auto,
                    policy: HostPolicy {
                        permissions: grants.clone(),
                        ..Default::default()
                    },
                    assistance: kd_session::runtime::FeatureOptions {
                        system: system.clone(),
                        ..Default::default()
                    },
                    ..Default::default()
                })
                .await
                .unwrap();
            let mut session = viewer
                .connect_direct(
                    host_node.local_addr().unwrap(),
                    None,
                    ConnectConfig {
                        permissions: grants.clone(),
                        ..Default::default()
                    },
                )
                .await
                .unwrap();
            let session_id = loop {
                if let HostEvent::SessionStarted { session_id, .. } =
                    host.next_event().await.unwrap()
                {
                    break session_id;
                }
            };
            session
                .send_input(InputEvent::Key {
                    code: "ShiftLeft".into(),
                    down: true,
                })
                .await
                .unwrap();
            session.set_view_only(true).await.unwrap();
            assert!(
                session
                    .send_input(InputEvent::Text("denied".into()))
                    .await
                    .is_err()
            );
            session.set_view_only(false).await.unwrap();
            session
                .send_input(InputEvent::Text("allowed".into()))
                .await
                .unwrap();
            session.features().set_privacy(true, false).await.unwrap();
            host.set_session_permissions(&session_id, vec![P::Chat])
                .unwrap();
            tokio::time::timeout(Duration::from_secs(3), async {
                while session.permissions() != [P::Chat]
                    || system.privacy.load(Ordering::SeqCst) != 0
                {
                    tokio::task::yield_now().await;
                }
            })
            .await
            .unwrap();
            assert!(session.features().power(PowerAction::Lock).await.is_err());
            host.set_session_permissions(&session_id, grants).unwrap();
            tokio::time::timeout(Duration::from_secs(3), async {
                while !session.permissions().contains(&P::Restart) {
                    tokio::task::yield_now().await;
                }
            })
            .await
            .unwrap();
            session.features().power(PowerAction::Lock).await.unwrap();
            assert_eq!(*system.calls.lock().unwrap(), [PowerAction::Lock]);
            let listener = tokio::net::UdpSocket::bind("127.0.0.1:0").await.unwrap();
            viewer
                .wake(&session.peer().id, listener.local_addr().unwrap())
                .await
                .unwrap();
            let mut bytes = [0; 102];
            listener.recv_from(&mut bytes).await.unwrap();
            assert_eq!(&bytes[6..12], &[2, 0, 94, 16, 0, 1]);
            session.close().await.unwrap();
            host.stop().await.unwrap();
        })
        .await;
}

#[cfg(feature = "recording")]
#[tokio::test]
async fn recording_survives_password_fallback_for_direct_and_registered_connections() {
    LocalSet::new()
        .run_until(async {
            let root = tempfile::tempdir().unwrap();
            let server = kd_server::start(kd_server::Config {
                data_dir: root.path().join("server"),
                http_listen: "127.0.0.1:0".parse().unwrap(),
                quic_listen: Some("127.0.0.1:0".parse().unwrap()),
                public_url: "http://127.0.0.1:0".into(),
                ..Default::default()
            })
            .await
            .unwrap();
            let address = format!("http://{}", server.http_addr);
            for direct in [true, false] {
                let config = |name: &str| NodeConfig {
                    data_dir: Some(root.path().join(format!("{name}-{direct}"))),
                    server: Some(address.clone()),
                    listen: "127.0.0.1:0".parse().unwrap(),
                    ..Default::default()
                };
                let host_node = Node::new(config("host")).unwrap();
                let viewer = Node::new(config("viewer")).unwrap();
                let mut host = host_node
                    .host(HostConfig {
                        id: Some(format!("record-device-{direct}")),
                        password: Some("fixed example password".into()),
                        one_time: true,
                        approval: Approval::Auto,
                        pattern: true,
                        policy: HostPolicy {
                            permissions: vec![P::Chat],
                            ..Default::default()
                        },
                        ..Default::default()
                    })
                    .await
                    .unwrap();
                let password = loop {
                    if let HostEvent::OneTimePassword(password) = host.next_event().await.unwrap() {
                        break password;
                    }
                };
                let path = root.path().join(format!("fallback-{direct}.webm"));
                let options = ConnectConfig {
                    password: Some(password),
                    permissions: vec![P::Chat],
                    recording: Some(path.clone()),
                    ..Default::default()
                };
                let mut session = tokio::time::timeout(Duration::from_secs(60), async {
                    if direct {
                        viewer
                            .connect_direct(
                                host_node.local_addr().unwrap(),
                                Some(host_node.public_key()),
                                options,
                            )
                            .await
                    } else {
                        viewer.connect(host.id().unwrap(), options).await
                    }
                })
                .await
                .unwrap_or_else(|_| panic!("connection timed out (direct={direct})"))
                .unwrap();
                assert!(session.is_recording());
                session
                    .send_chat("recording after password fallback")
                    .await
                    .unwrap();
                assert_eq!(
                    session.recv_chat().await.unwrap(),
                    "recording after password fallback"
                );
                session.close().await.unwrap();
                assert!(session.recorded_paths().is_empty());
                assert!(!path.exists());
                host.stop().await.unwrap();
            }
            server.shutdown().await.unwrap();
        })
        .await;
}
