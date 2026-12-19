use kd_core::{
    Approval, ApprovalMode, ConnectConfig, HostConfig, HostEvent, HostRejectionReason,
    HostSecurityOverrides, HostSecuritySettings, Node, NodeConfig, Permission,
};
use std::{path::Path, sync::Arc, time::Duration};

fn node(path: &Path, server: &str) -> Arc<Node> {
    Node::new(NodeConfig {
        data_dir: Some(path.into()),
        server: Some(server.into()),
        listen: "127.0.0.1:0".parse().unwrap(),
        ..Default::default()
    })
    .unwrap()
}
fn options() -> HostConfig {
    HostConfig {
        approval: Approval::Auto,
        pattern: true,
        policy: kd_core::HostPolicy {
            permissions: vec![Permission::Chat],
            echo_chat: true,
            ..Default::default()
        },
        ..Default::default()
    }
}
async fn elapse(seconds: u64) {
    for _ in 0..seconds {
        tokio::time::advance(Duration::from_secs(1)).await;
        // Let heartbeat replies cross the loopback in real time. Otherwise the paused clock can
        // outrun them on a busy machine and end the session as a network failure.
        tokio::time::resume();
        tokio::time::sleep(Duration::from_millis(20)).await;
        tokio::time::pause();
    }
}

#[tokio::test]
async fn idle_host_expires_both_sides_but_chat_activity_resets_the_deadline() {
    tokio::task::LocalSet::new()
        .run_until(async {
            let root = tempfile::tempdir().unwrap();
            let host_node = node(&root.path().join("host"), "");
            let viewer = node(&root.path().join("viewer"), "");
            let mut host = host_node.host(options()).await.unwrap();
            host.set_host_security(HostSecuritySettings {
                idle_disconnect_minutes: 1,
                ..Default::default()
            })
            .unwrap();
            let mut events = host.subscribe();
            let mut remote = viewer
                .connect_direct(
                    host_node.local_addr().unwrap(),
                    None,
                    ConnectConfig {
                        permissions: vec![Permission::Chat],
                        ..Default::default()
                    },
                )
                .await
                .unwrap();
            loop {
                if matches!(
                    events.recv().await.unwrap(),
                    HostEvent::SessionStarted { .. }
                ) {
                    break;
                }
            }
            tokio::time::pause();
            elapse(40).await;
            assert_eq!(remote.close_reason(), None);
            tokio::time::resume();
            remote.send_chat("still active").await.unwrap();
            assert_eq!(remote.recv_chat().await.unwrap(), "still active");
            tokio::time::pause();
            elapse(40).await;
            assert_eq!(remote.close_reason(), None);
            elapse(25).await;
            tokio::time::resume();
            let reason = tokio::time::timeout(Duration::from_secs(5), async {
                loop {
                    if let HostEvent::SessionEnded { reason_code, .. } =
                        events.recv().await.unwrap()
                    {
                        break reason_code;
                    }
                }
            })
            .await
            .unwrap();
            assert_eq!(reason, "idle_timeout");
            assert_eq!(remote.close_reason(), Some("idle_timeout"));
            host.stop().await.unwrap();
        })
        .await;
}

#[tokio::test]
async fn allowlist_rejects_before_local_approval_and_persists_preferences() {
    tokio::task::LocalSet::new()
        .run_until(async {
            let root = tempfile::tempdir().unwrap();
            let host_node = node(&root.path().join("host"), "");
            let viewer = node(&root.path().join("viewer"), "");
            let mut host = host_node.host(options()).await.unwrap();
            let settings = HostSecuritySettings {
                ip_allowlist: vec!["192.0.2.0/24".into()],
                allow_remote_virtual_displays: true,
                ..Default::default()
            };
            host.set_host_security(settings.clone()).unwrap();
            let mut events = host.subscribe();
            assert!(
                viewer
                    .connect_direct(
                        host_node.local_addr().unwrap(),
                        None,
                        ConnectConfig {
                            permissions: vec![Permission::Chat],
                            ..Default::default()
                        }
                    )
                    .await
                    .is_err()
            );
            let event = tokio::time::timeout(Duration::from_secs(5), events.recv())
                .await
                .unwrap()
                .unwrap();
            let HostEvent::Rejected(rejection) = event else {
                panic!("unexpected event: {event:?}")
            };
            assert_eq!(rejection.reason, HostRejectionReason::IpNotAllowed);
            assert_eq!(rejection.source, Some("127.0.0.1".parse().unwrap()));
            host.set_host_security(HostSecuritySettings {
                ip_allowlist: vec!["127.0.0.1".into()],
                ..Default::default()
            })
            .unwrap();
            let mut remote = viewer
                .connect_direct(
                    host_node.local_addr().unwrap(),
                    None,
                    ConnectConfig {
                        permissions: vec![Permission::Chat],
                        ..Default::default()
                    },
                )
                .await
                .unwrap();
            remote.close().await.unwrap();
            host.set_host_security(settings.clone()).unwrap();
            host.stop().await.unwrap();
            drop(host);
            let mut host = host_node.host(options()).await.unwrap();
            assert_eq!(host.host_security(), settings);
            host.stop().await.unwrap();
        })
        .await;
}

#[tokio::test]
async fn administrator_overrides_are_read_only_and_do_not_replace_user_preferences() {
    tokio::task::LocalSet::new()
        .run_until(async {
            let root = tempfile::tempdir().unwrap();
            let device = node(root.path(), "");
            device.set_approval_mode(ApprovalMode::PasswordDirect).unwrap();
            let mut host = device
                .host(HostConfig {
                    approval: Approval::Mode(ApprovalMode::AlwaysConfirm),
                    approval_mode_managed: true,
                    security_overrides: HostSecurityOverrides {
                        keep_awake: Some(true),
                        idle_disconnect_minutes: Some(2),
                        ..Default::default()
                    },
                    ..options()
                })
                .await
                .unwrap();
            assert!(host.host_security().managed.contains("keepAwake"));
            assert!(host.host_security().managed.contains("approvalMode"));
            assert!(matches!(
                host.set_approval_mode(ApprovalMode::PasswordDirect),
                Err(kd_core::Error::Settings { code: "managed", message }) if message == "approvalMode"
            ));
            host.set_approval_mode(ApprovalMode::AlwaysConfirm).unwrap();
            assert_eq!(device.approval_mode(ApprovalMode::AlwaysConfirm), ApprovalMode::PasswordDirect);
            assert!(matches!(
                host.set_host_security(HostSecuritySettings::default()),
                Err(kd_core::Error::Settings {
                    code: "managed",
                    ..
                })
            ));
            let mut settings = host.host_security();
            settings.auto_record = true;
            settings.managed.clear();
            host.set_host_security(settings).unwrap();
            assert!(host.host_security().managed.contains("keepAwake"));
            host.set_settings_pin(Some("1234")).unwrap();
            assert!(matches!(
                host.set_host_security(host.host_security()),
                Err(kd_core::Error::Settings {
                    code: "settings_locked",
                    ..
                })
            ));
            assert!(matches!(
                host.set_device_id("example-id").await,
                Err(kd_core::Error::Settings {
                    code: "settings_locked",
                    ..
                })
            ));
            host.unlock_settings("1234").unwrap();
            host.set_settings_pin(None).unwrap();
            host.stop().await.unwrap();
            drop(host);
            let mut host = device.host(options()).await.unwrap();
            assert!(!host.host_security().keep_awake);
            assert_eq!(host.host_security().idle_disconnect_minutes, 0);
            assert!(host.host_security().auto_record);
            host.stop().await.unwrap();
        })
        .await;
}

#[tokio::test]
async fn changing_device_id_is_atomic_on_conflict_and_survives_rehosting() {
    tokio::task::LocalSet::new()
        .run_until(async {
            let root = tempfile::tempdir().unwrap();
            let server = kd_server::start(kd_server::Config {
                data_dir: root.path().join("server"),
                http_listen: "127.0.0.1:0".parse().unwrap(),
                quic_listen: Some("127.0.0.1:0".parse().unwrap()),
                ..Default::default()
            })
            .await
            .unwrap();
            let address = format!("http://{}", server.http_addr);
            let first = node(&root.path().join("first"), &address);
            let second = node(&root.path().join("second"), &address);
            let mut host = first.host(options()).await.unwrap();
            let mut other = second.host(options()).await.unwrap();
            assert_eq!(host.set_device_id("new-host").await.unwrap(), "new-host");
            assert_eq!(first.registered_id().as_deref(), Some("new-host"));
            assert!(matches!(
                other.set_device_id("NEW-HOST").await,
                Err(kd_core::Error::Settings {
                    code: "id_taken",
                    ..
                })
            ));
            assert_ne!(second.registered_id().as_deref(), Some("NEW-HOST"));
            assert!(matches!(
                host.set_device_id("1x").await,
                Err(kd_core::Error::Settings {
                    code: "invalid_argument",
                    ..
                })
            ));
            host.stop().await.unwrap();
            drop(host);
            let mut host = first.host(options()).await.unwrap();
            assert_eq!(host.id(), Some("new-host"));
            host.stop().await.unwrap();
            other.stop().await.unwrap();
            drop(host);
            drop(other);
            drop(first);
            drop(second);
            server.shutdown().await.unwrap();
        })
        .await;
}

#[tokio::test]
async fn relay_allowlist_uses_authenticated_server_observation_and_fails_without_it() {
    tokio::task::LocalSet::new()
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
            for (index, transport) in [
                kd_core::ServerTransport::Auto,
                kd_core::ServerTransport::WebSocket,
            ]
            .into_iter()
            .enumerate()
            {
                let device = Node::new(NodeConfig {
                    data_dir: Some(root.path().join(format!("host-{index}"))),
                    server: Some(address.clone()),
                    server_transport: transport,
                    listen: "127.0.0.1:0".parse().unwrap(),
                    ..Default::default()
                })
                .unwrap();
                let viewer = Node::new(NodeConfig {
                    data_dir: Some(root.path().join(format!("viewer-{index}"))),
                    server: Some(address.clone()),
                    server_transport: transport,
                    listen: "127.0.0.1:0".parse().unwrap(),
                    ..Default::default()
                })
                .unwrap();
                let mut host = device.host(options()).await.unwrap();
                host.set_host_security(HostSecuritySettings {
                    ip_allowlist: vec!["127.0.0.1".into()],
                    ..Default::default()
                })
                .unwrap();
                let connection = viewer
                    .connect(
                        host.id().unwrap(),
                        ConnectConfig {
                            path: kd_core::ConnectionPath::RelayOnly,
                            permissions: vec![Permission::Chat],
                            ..Default::default()
                        },
                    )
                    .await;
                if index == 0 {
                    let mut remote = connection.unwrap();
                    remote.send_chat("allowed").await.unwrap();
                    assert_eq!(remote.recv_chat().await.unwrap(), "allowed");
                    remote.close().await.unwrap();
                } else {
                    assert!(
                        connection.is_err(),
                        "A WebSocket source hidden by the HTTP adapter must fail closed"
                    );
                }
                host.stop().await.unwrap();
            }
            server.shutdown().await.unwrap();
        })
        .await;
}

#[cfg(feature = "assist")]
#[tokio::test]
async fn screen_locks_only_when_the_last_input_session_finishes() {
    use kd_assist::system::{PowerAction, PrivacyGuard, SystemBackend};
    use std::sync::atomic::{AtomicUsize, Ordering};
    struct System(AtomicUsize);
    impl SystemBackend for System {
        fn power(&self, action: PowerAction) -> kd_assist::Result<()> {
            assert_eq!(action, PowerAction::Lock);
            self.0.fetch_add(1, Ordering::SeqCst);
            Ok(())
        }
        fn privacy(&self, _: bool) -> kd_assist::Result<Box<dyn PrivacyGuard>> {
            Err(kd_assist::Error::Unsupported("test privacy"))
        }
    }
    tokio::task::LocalSet::new()
        .run_until(async {
            let root = tempfile::tempdir().unwrap();
            let device = node(&root.path().join("host"), "");
            let controller = node(&root.path().join("controller"), "");
            let system = Arc::new(System(AtomicUsize::new(0)));
            let mut host = device
                .host(HostConfig {
                    assistance: kd_core::AssistanceOptions {
                        system: system.clone(),
                        ..Default::default()
                    },
                    policy: kd_core::HostPolicy {
                        permissions: vec![Permission::Input, Permission::Chat],
                        ..Default::default()
                    },
                    ..options()
                })
                .await
                .unwrap();
            host.set_host_security(HostSecuritySettings {
                lock_on_session_end: true,
                ..Default::default()
            })
            .unwrap();
            let mut events = host.subscribe();
            let mut sessions = Vec::new();
            for permissions in [
                vec![Permission::Input],
                vec![Permission::Input],
                vec![Permission::Chat],
            ] {
                sessions.push(
                    controller
                        .connect_direct(
                            device.local_addr().unwrap(),
                            None,
                            ConnectConfig {
                                permissions,
                                ..Default::default()
                            },
                        )
                        .await
                        .unwrap(),
                );
            }
            for _ in 0..3 {
                loop {
                    if matches!(
                        events.recv().await.unwrap(),
                        HostEvent::SessionStarted { .. }
                    ) {
                        break;
                    }
                }
            }
            for (index, session) in sessions.iter_mut().enumerate() {
                session.close().await.unwrap();
                loop {
                    if matches!(events.recv().await.unwrap(), HostEvent::SessionEnded { .. }) {
                        break;
                    }
                }
                assert_eq!(system.0.load(Ordering::SeqCst), usize::from(index > 0));
            }
            host.stop().await.unwrap();
        })
        .await;
}

#[cfg(feature = "recording")]
#[tokio::test]
async fn automatic_host_recordings_keep_original_packets_and_support_live_toggle() {
    tokio::task::LocalSet::new()
        .run_until(async {
            let root = tempfile::tempdir().unwrap();
            let device = node(&root.path().join("host"), "");
            let controller = node(&root.path().join("controller"), "");
            let mut host = device
                .host(HostConfig {
                    policy: kd_core::HostPolicy {
                        permissions: vec![Permission::View],
                        ..Default::default()
                    },
                    ..options()
                })
                .await
                .unwrap();
            host.set_host_security(HostSecuritySettings {
                auto_record: true,
                ..Default::default()
            })
            .unwrap();
            let mut remote = controller
                .connect_direct(
                    device.local_addr().unwrap(),
                    None,
                    ConnectConfig {
                        permissions: vec![Permission::View],
                        ..Default::default()
                    },
                )
                .await
                .unwrap();
            for _ in 0..5 {
                remote.next_frame().await.unwrap();
            }
            let directory = device.data_dir().join("recordings");
            let video = std::fs::read_dir(&directory)
                .unwrap()
                .map(|entry| entry.unwrap().path())
                .find(|path| {
                    path.extension()
                        .is_some_and(|extension| extension == "webm" || extension == "mp4")
                })
                .unwrap();
            let bytes = std::fs::read(&video).unwrap();
            assert!(bytes.len() > 100);
            assert!(&bytes[..4] == b"\x1a\x45\xdf\xa3" || &bytes[4..8] == b"ftyp");
            host.set_host_security(HostSecuritySettings::default())
                .unwrap();
            for _ in 0..5 {
                remote.next_frame().await.unwrap();
            }
            let stopped_size = std::fs::metadata(&video).unwrap().len();
            for _ in 0..5 {
                remote.next_frame().await.unwrap();
            }
            assert_eq!(std::fs::metadata(&video).unwrap().len(), stopped_size);
            let selected = root.path().join("selected");
            std::fs::create_dir(&selected).unwrap();
            #[cfg(unix)]
            {
                use std::os::unix::fs::PermissionsExt;
                std::fs::set_permissions(&selected, std::fs::Permissions::from_mode(0o755))
                    .unwrap();
            }
            host.set_host_security(HostSecuritySettings {
                auto_record: true,
                recording_directory: selected.to_string_lossy().into_owned(),
                ..Default::default()
            })
            .unwrap();
            for _ in 0..5 {
                remote.next_frame().await.unwrap();
            }
            assert_eq!(
                std::fs::read_dir(root.path().join("selected"))
                    .unwrap()
                    .count(),
                1
            );
            #[cfg(unix)]
            {
                use std::os::unix::fs::PermissionsExt;
                assert_eq!(
                    std::fs::metadata(selected).unwrap().permissions().mode() & 0o777,
                    0o755
                );
            }
            remote.close().await.unwrap();
            host.stop().await.unwrap();
        })
        .await;
}

#[cfg(all(feature = "assist", target_os = "macos"))]
#[tokio::test]
#[ignore = "locks the interactive desktop; run explicitly during local native verification"]
async fn native_macos_incoming_session_inhibits_sleep_and_locks_on_end() {
    fn output(program: &str, args: &[&str]) -> String {
        let result = std::process::Command::new(program)
            .args(args)
            .output()
            .unwrap();
        assert!(result.status.success());
        String::from_utf8(result.stdout).unwrap()
    }
    tokio::task::LocalSet::new()
        .run_until(async {
            let root = tempfile::tempdir().unwrap();
            let device = node(&root.path().join("host"), "");
            let controller = node(&root.path().join("controller"), "");
            let mut host = device
                .host(HostConfig {
                    policy: kd_core::HostPolicy {
                        permissions: vec![Permission::Input],
                        ..Default::default()
                    },
                    ..options()
                })
                .await
                .unwrap();
            host.set_host_security(HostSecuritySettings {
                keep_awake: true,
                lock_on_session_end: true,
                ..Default::default()
            })
            .unwrap();
            let mut events = host.subscribe();
            let mut remote = controller
                .connect_direct(
                    device.local_addr().unwrap(),
                    None,
                    ConnectConfig {
                        permissions: vec![Permission::Input],
                        ..Default::default()
                    },
                )
                .await
                .unwrap();
            loop {
                if matches!(
                    events.recv().await.unwrap(),
                    HostEvent::SessionStarted { .. }
                ) {
                    break;
                }
            }
            tokio::time::sleep(Duration::from_secs(1)).await;
            let assertions = output("/usr/bin/pmset", &["-g", "assertions"]);
            assert!(assertions.contains("caffeinate"));
            assert!(assertions.contains("PreventUserIdleDisplaySleep"));
            assert!(assertions.contains("PreventUserIdleSystemSleep"));
            remote.close().await.unwrap();
            loop {
                if matches!(events.recv().await.unwrap(), HostEvent::SessionEnded { .. }) {
                    break;
                }
            }
            tokio::time::timeout(Duration::from_secs(15), async {
                loop {
                    if output("/usr/sbin/ioreg", &["-n", "Root", "-d", "1", "-l"])
                        .contains("\"IOConsoleLocked\" = Yes")
                    {
                        break;
                    }
                    tokio::time::sleep(Duration::from_millis(250)).await;
                }
            })
            .await
            .expect("the desktop did not report a locked console");
            host.stop().await.unwrap();
        })
        .await;
}
