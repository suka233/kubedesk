use kd_core::{
    Approval, ConnectConfig, HostConfig, HostEvent, HostPolicy, Node, NodeConfig, Permission,
    SessionApproval, SessionPath,
};
use std::{path::Path, sync::Arc, time::Duration};

fn node(directory: &Path) -> Arc<Node> {
    Node::new(NodeConfig {
        data_dir: Some(directory.into()),
        server: Some(String::new()),
        listen: "127.0.0.1:0".parse().unwrap(),
        ..Default::default()
    })
    .unwrap()
}

#[tokio::test]
async fn app_host_chat_metadata_authorization_and_explicit_close_reasons() {
    tokio::task::LocalSet::new()
        .run_until(async {
            for prompt in [false, true] {
                let directory = tempfile::tempdir().unwrap();
                let device = node(&directory.path().join("host"));
                let viewer = node(&directory.path().join("viewer"));
                let mut host = device
                    .host(HostConfig {
                        pattern: true,
                        approval: if prompt {
                            Approval::Prompt
                        } else {
                            Approval::Auto
                        },
                        policy: HostPolicy {
                            permissions: vec![Permission::Chat],
                            echo_chat: false,
                            ..Default::default()
                        },
                        ..Default::default()
                    })
                    .await
                    .unwrap();
                let mut events = host.subscribe();
                let connect = viewer.connect_direct(
                    device.local_addr().unwrap(),
                    None,
                    ConnectConfig {
                        permissions: vec![Permission::Chat],
                        ..Default::default()
                    },
                );
                let approve = async {
                    if prompt {
                        loop {
                            if let HostEvent::ConnectionRequest(request) =
                                host.next_event().await.unwrap()
                            {
                                assert!(host.approve(request.request_id, true));
                                break;
                            }
                        }
                    }
                };
                let (remote, _) = tokio::join!(connect, approve);
                let mut remote = remote.unwrap();
                let id = tokio::time::timeout(Duration::from_secs(3), async {
                    loop {
                        if let HostEvent::SessionStarted {
                            session_id,
                            controller_platform,
                            path,
                            approval,
                            ..
                        } = events.recv().await.unwrap()
                        {
                            assert_ne!(controller_platform, kd_core::Platform::Unspecified);
                            assert_eq!(path, SessionPath::Direct(kd_core::DirectRoute::Lan));
                            assert_eq!(
                                approval,
                                if prompt {
                                    SessionApproval::User
                                } else {
                                    SessionApproval::Automatic
                                }
                            );
                            break session_id;
                        }
                    }
                })
                .await
                .unwrap();
                host.send_chat(&id, "host to controller").await.unwrap();
                assert_eq!(remote.recv_chat().await.unwrap(), "host to controller");
                remote.send_chat("controller to host").await.unwrap();
                tokio::time::timeout(Duration::from_secs(3), async {
                    loop {
                        if let HostEvent::Chat { session_id, text } = events.recv().await.unwrap() {
                            assert_eq!(session_id, id);
                            assert_eq!(text, "controller to host");
                            break;
                        }
                    }
                })
                .await
                .unwrap();
                host.set_session_permissions(&id, vec![]).unwrap();
                tokio::time::timeout(Duration::from_secs(3), async {
                    while !host.session_permissions(&id).unwrap().is_empty() {
                        tokio::task::yield_now().await;
                    }
                })
                .await
                .unwrap();
                assert!(host.send_chat(&id, "revoked").await.is_err());
                if prompt {
                    host.shutdown().await.unwrap();
                    remote.wait_closed().await;
                    assert_eq!(remote.close_reason(), Some("host_shutdown"));
                } else {
                    assert!(host.disconnect_session(&id));
                    remote.wait_closed().await;
                    assert_eq!(remote.close_reason(), Some("disconnected_by_host"));
                    host.shutdown().await.unwrap();
                }
                assert!(host.send_chat(&id, "ended").await.is_err());
            }
        })
        .await;
}

#[tokio::test]
async fn default_name_migrates_and_explicit_names_survive_restarts() {
    let directory = tempfile::tempdir().unwrap();
    let data = directory.path().join("device");
    std::fs::create_dir_all(&data).unwrap();
    std::fs::write(
        data.join("settings.toml"),
        format!("device_name = {:?}\n", kd_core::build_config().product_name),
    )
    .unwrap();
    let device = node(&data);
    assert_eq!(device.name(), kd_core::default_device_name());
    drop(device);
    let explicit = Node::new(NodeConfig {
        data_dir: Some(data.clone()),
        device_name: Some(kd_core::build_config().product_name.into()),
        server: Some(String::new()),
        listen: "127.0.0.1:0".parse().unwrap(),
        ..Default::default()
    })
    .unwrap();
    drop(explicit);
    assert_eq!(node(&data).name(), kd_core::build_config().product_name);
    let automatic = directory.path().join("automatic");
    std::fs::create_dir_all(&automatic).unwrap();
    std::fs::write(
        automatic.join("settings.toml"),
        "device_name = 'Earlier computer name'\ndevice_name_custom = false\n",
    )
    .unwrap();
    assert_eq!(node(&automatic).name(), kd_core::default_device_name());
    let custom = directory.path().join("custom");
    std::fs::create_dir_all(&custom).unwrap();
    std::fs::write(
        custom.join("settings.toml"),
        "device_name = 'My computer'\n",
    )
    .unwrap();
    assert_eq!(node(&custom).name(), "My computer");
}
