use kd_agent::{
    control::{self, Deny, Panel},
    control_client::Client,
    control_protocol::{Command, PanelEvent, Snapshot},
};
use kd_core::{Approval, ApprovalMode, ConnectConfig, HostConfig, Node, NodeConfig, Permission};
use std::{cell::Cell, path::Path, rc::Rc, sync::Arc, time::Duration};
use tokio::sync::watch;

fn node(directory: &Path) -> Arc<Node> {
    Node::new(NodeConfig {
        data_dir: Some(directory.into()),
        server: Some(String::new()),
        listen: "127.0.0.1:0".parse().unwrap(),
        ..Default::default()
    })
    .unwrap()
}
async fn until(
    states: &mut watch::Receiver<Snapshot>,
    predicate: impl Fn(&Snapshot) -> bool,
) -> Snapshot {
    tokio::time::timeout(Duration::from_secs(15), async {
        loop {
            let state = states.borrow_and_update().clone();
            if predicate(&state) {
                return state;
            }
            states.changed().await.unwrap();
        }
    })
    .await
    .unwrap()
}
async fn connect_panel(
    panel: Rc<Panel>,
    valid: Rc<Cell<bool>>,
) -> (Client, watch::Receiver<Snapshot>) {
    let (server, desktop) = tokio::io::duplex(4096);
    tokio::task::spawn_local(panel.serve(server, move || valid.get()));
    Client::from_stream(desktop).await.unwrap()
}

#[tokio::test]
async fn authenticated_panel_accepts_the_reconnect_command() {
    tokio::task::LocalSet::new()
        .run_until(async {
            let root = tempfile::tempdir().unwrap();
            let device = node(root.path());
            let host = Rc::new(
                device
                    .host(HostConfig {
                        pattern: true,
                        ..Default::default()
                    })
                    .await
                    .unwrap(),
            );
            let panel = Panel::start(&device, host.clone(), false, false, Rc::new(Deny)).unwrap();
            let (client, states) = connect_panel(panel, Rc::new(Cell::new(true))).await;
            assert!(states.borrow().reconnect_supported);
            assert!(states.borrow().claim_supported);
            assert_eq!(states.borrow().status, "offline");
            assert!(
                client
                    .call(Command::ReconnectServer)
                    .await
                    .unwrap()
                    .is_null()
            );
            let error = client
                .call(Command::PublishClaimCode {
                    device_id: "example-device".into(),
                })
                .await
                .unwrap_err();
            assert_eq!(error.code, "server_unavailable");
            host.shutdown().await.unwrap();
        })
        .await;
}

#[tokio::test]
async fn viewer_disconnect_cancels_the_native_fallback_prompt() {
    use std::cell::RefCell;

    use kd_agent::control::Fallback;
    use kd_core::ApprovalRequest;
    use tokio::sync::oneshot;

    struct Prompt(RefCell<Option<oneshot::Sender<oneshot::Receiver<()>>>>);

    #[async_trait::async_trait(?Send)]
    impl Fallback for Prompt {
        async fn approve(&self, _: ApprovalRequest) -> bool {
            let (_window, closed) = oneshot::channel();
            self.0.borrow_mut().take().unwrap().send(closed).unwrap();
            std::future::pending().await
        }

        async fn agent(&self, _: u64, _: String, _: serde_json::Value) -> bool {
            false
        }
    }

    tokio::task::LocalSet::new()
        .run_until(async {
            let root = tempfile::tempdir().unwrap();
            let device = node(&root.path().join("host"));
            let host = Rc::new(
                device
                    .host(HostConfig {
                        approval: Approval::Mode(ApprovalMode::AlwaysConfirm),
                        pattern: true,
                        ..Default::default()
                    })
                    .await
                    .unwrap(),
            );
            let (started, shown) = oneshot::channel();
            let _panel = Panel::start(
                &device,
                host.clone(),
                false,
                false,
                Rc::new(Prompt(RefCell::new(Some(started)))),
            )
            .unwrap();
            let viewer = node(&root.path().join("viewer"));
            let address = device.local_addr().unwrap();
            let connecting = tokio::task::spawn_local(async move {
                viewer
                    .connect_direct(
                        address,
                        None,
                        ConnectConfig {
                            permissions: vec![Permission::Chat],
                            ..Default::default()
                        },
                    )
                    .await
            });
            let closed = tokio::time::timeout(Duration::from_secs(5), shown)
                .await
                .unwrap()
                .unwrap();
            connecting.abort();
            assert!(connecting.await.is_err_and(|error| error.is_cancelled()));
            assert!(
                tokio::time::timeout(Duration::from_secs(2), closed)
                    .await
                    .unwrap()
                    .is_err()
            );
            host.shutdown().await.unwrap();
        })
        .await;
}

#[tokio::test]
async fn panel_renames_and_changes_approval_mode_under_the_host_pin() {
    tokio::task::LocalSet::new()
        .run_until(async {
            let root = tempfile::tempdir().unwrap();
            let device = node(root.path());
            let host = Rc::new(
                device
                    .host(HostConfig {
                        pattern: true,
                        approval: Approval::Mode(ApprovalMode::default()),
                        ..Default::default()
                    })
                    .await
                    .unwrap(),
            );
            host.set_settings_pin(Some("1234")).unwrap();
            let panel = Panel::start(&device, host.clone(), false, false, Rc::new(Deny)).unwrap();
            let (client, mut states) = connect_panel(panel, Rc::new(Cell::new(true))).await;
            assert_eq!(
                states.borrow().approval_mode,
                ApprovalMode::FixedPasswordDirect
            );
            for command in [
                Command::DeviceName {
                    name: "  Example host  ".into(),
                },
                Command::ApprovalMode {
                    mode: ApprovalMode::PasswordDirect,
                },
            ] {
                assert_eq!(
                    client.call(command).await.unwrap_err().code,
                    "settings_locked"
                );
            }
            client
                .call(Command::UnlockSettings { pin: "1234".into() })
                .await
                .unwrap();
            for name in ["  ".into(), "名".repeat(43)] {
                assert_eq!(
                    client
                        .call(Command::DeviceName { name })
                        .await
                        .unwrap_err()
                        .code,
                    "invalid_argument"
                );
            }
            assert_eq!(
                client
                    .call(Command::DeviceName {
                        name: "  Example host  ".into()
                    })
                    .await
                    .unwrap(),
                "Example host",
            );
            for mode in [
                ApprovalMode::PasswordDirect,
                ApprovalMode::AlwaysConfirm,
                ApprovalMode::FixedPasswordDirect,
            ] {
                client.call(Command::ApprovalMode { mode }).await.unwrap();
                let snapshot = until(&mut states, |state| state.approval_mode == mode).await;
                assert_eq!(snapshot.device_name, "Example host");
                assert_eq!(device.approval_mode(ApprovalMode::AlwaysConfirm), mode);
            }
            host.shutdown().await.unwrap();
        })
        .await;
}

#[tokio::test]
async fn panel_persists_security_enforces_admin_fields_and_owns_the_pin_gate() {
    tokio::task::LocalSet::new()
        .run_until(async {
            let root = tempfile::tempdir().unwrap();
            let device = node(root.path());
            let host = Rc::new(
                device
                    .host(HostConfig {
                        pattern: true,
                        security_overrides: kd_core::HostSecurityOverrides {
                            keep_awake: Some(true),
                            ..Default::default()
                        },
                        ..Default::default()
                    })
                    .await
                    .unwrap(),
            );
            let panel = Panel::start(&device, host.clone(), false, false, Rc::new(Deny)).unwrap();
            let (client, mut states) = connect_panel(panel.clone(), Rc::new(Cell::new(true))).await;
            let initial = states.borrow().clone();
            assert!(initial.host_security_supported);
            assert!(initial.host_security.keep_awake);
            assert!(initial.host_security.managed.contains("keepAwake"));
            let mut settings = initial.host_security.clone();
            settings.keep_awake = false;
            settings.managed.clear();
            assert_eq!(
                client
                    .call(Command::HostSecurity { settings })
                    .await
                    .unwrap_err()
                    .code,
                "managed"
            );
            let mut settings = initial.host_security;
            settings.idle_disconnect_minutes = 4;
            settings.auto_record = true;
            client
                .call(Command::HostSecurity { settings })
                .await
                .unwrap();
            until(&mut states, |state| {
                state.host_security.idle_disconnect_minutes == 4
            })
            .await;
            client
                .call(Command::SetSettingsPin {
                    pin: Some("1234".into()),
                })
                .await
                .unwrap();
            until(&mut states, |state| {
                state.settings_locked && state.has_settings_pin && state.settings_pin_revision == 1
            })
            .await;
            for command in [
                Command::AgentEnabled { enabled: true },
                Command::SetPassword {
                    password: Some("example-password".into()),
                },
                Command::DeviceId {
                    id: "example-id".into(),
                },
                Command::HostSecurity {
                    settings: host.host_security(),
                },
                Command::SetSettingsPin { pin: None },
            ] {
                assert_eq!(
                    client.call(command).await.unwrap_err().code,
                    "settings_locked"
                );
            }
            let unlocked = client
                .call(Command::UnlockSettings { pin: "1234".into() })
                .await
                .unwrap();
            let deadline = unlocked["settingsUnlockedUntilMs"].as_u64().unwrap();
            let state = until(&mut states, |state| {
                state.settings_unlocked_until_ms.is_some()
            })
            .await;
            assert_eq!(state.settings_unlocked_until_ms, Some(deadline));
            let cleared = client
                .call(Command::SetSettingsPin { pin: None })
                .await
                .unwrap();
            assert_eq!(cleared["settingsPinRevision"], 2);
            assert!(cleared["settingsUnlockedUntilMs"].is_null());
            until(&mut states, |state| {
                !state.has_settings_pin && state.settings_pin_revision == 2
            })
            .await;
            client
                .call(Command::SetSettingsPin {
                    pin: Some("1234".into()),
                })
                .await
                .unwrap();
            for _ in 0..4 {
                assert_eq!(
                    client
                        .call(Command::UnlockSettings { pin: "0000".into() })
                        .await
                        .unwrap_err()
                        .code,
                    "wrong_password"
                );
            }
            assert_eq!(
                client
                    .call(Command::UnlockSettings { pin: "0000".into() })
                    .await
                    .unwrap_err()
                    .code,
                "rate_limited"
            );
            drop(client);
            tokio::time::sleep(Duration::from_millis(150)).await;
            assert!(host.settings_locked());
            drop(panel);
            host.shutdown().await.unwrap();
            drop(host);
            let mut host = device
                .host(HostConfig {
                    pattern: true,
                    ..Default::default()
                })
                .await
                .unwrap();
            assert_eq!(host.host_security().idle_disconnect_minutes, 4);
            assert!(host.host_security().auto_record);
            assert!(!host.host_security().keep_awake);
            assert!(host.has_settings_pin());
            assert!(host.settings_locked());
            host.stop().await.unwrap();
        })
        .await;
}

#[tokio::test]
async fn fraud_warning_preference_written_over_ipc_controls_new_connections() {
    tokio::task::LocalSet::new()
        .run_until(async {
            let directory = tempfile::tempdir().unwrap();
            let service = node(&directory.path().join("service"));
            let host = Rc::new(
                service
                    .host(HostConfig {
                        pattern: true,
                        one_time: true,
                        approval: Approval::Mode(ApprovalMode::FixedPasswordDirect),
                        ..Default::default()
                    })
                    .await
                    .unwrap(),
            );
            let panel = Panel::start(&service, host.clone(), false, false, Rc::new(Deny)).unwrap();
            let (client, mut states) = connect_panel(panel, Rc::new(Cell::new(true))).await;
            assert!(states.borrow().host_security.fraud_warnings);
            let fixed = "example fixed password";
            client
                .call(Command::SetPassword {
                    password: Some(fixed.into()),
                })
                .await
                .unwrap();
            let address = service.local_addr().unwrap();

            for enabled in [false, true] {
                let mut settings = states.borrow().host_security.clone();
                settings.fraud_warnings = enabled;
                let reply = client
                    .call(Command::HostSecurity { settings })
                    .await
                    .unwrap();
                let saved: kd_core::HostSecuritySettings =
                    serde_json::from_value(reply["hostSecurity"].clone()).unwrap();
                assert_eq!(saved.fraud_warnings, enabled);
                until(&mut states, |state| {
                    state.host_security.fraud_warnings == enabled
                })
                .await;
                assert_eq!(service.stored_host_security().fraud_warnings, enabled);

                for (mode, expected_warning) in [
                    (ApprovalMode::FixedPasswordDirect, enabled.then_some(true)),
                    (ApprovalMode::AlwaysConfirm, Some(enabled)),
                ] {
                    client.call(Command::ApprovalMode { mode }).await.unwrap();
                    let viewer = node(&directory.path().join(format!("viewer-{enabled}-{mode:?}")));
                    let connecting = tokio::task::spawn_local(async move {
                        viewer
                            .connect_direct(
                                address,
                                None,
                                ConnectConfig {
                                    password: Some(fixed.into()),
                                    permissions: vec![Permission::View],
                                    ..Default::default()
                                },
                            )
                            .await
                    });
                    if let Some(expected) = expected_warning {
                        let pending = until(&mut states, |state| !state.incoming.is_empty()).await;
                        assert_eq!(pending.incoming.len(), 1);
                        let request = &pending.incoming[0];
                        assert_eq!(request.first_contact, expected);
                        client
                            .call(Command::Approve {
                                id: request.id.clone(),
                                permissions: Some(control::encode(&[Permission::View])),
                            })
                            .await
                            .unwrap();
                    }
                    let mut session = tokio::time::timeout(Duration::from_secs(15), connecting)
                        .await
                        .unwrap()
                        .unwrap()
                        .unwrap();
                    let active = until(&mut states, |state| !state.sessions.is_empty()).await;
                    assert!(active.incoming.is_empty());
                    assert_eq!(
                        active.sessions[0].approval,
                        if expected_warning.is_some() {
                            "user"
                        } else {
                            "automatic"
                        }
                    );
                    session.close().await.unwrap();
                    until(&mut states, |state| state.sessions.is_empty()).await;
                }
            }
            host.shutdown().await.unwrap();
        })
        .await;
}

#[tokio::test]
async fn local_control_keeps_authorization_ceilings_and_reconnects_from_authoritative_state() {
    tokio::task::LocalSet::new()
        .run_until(async {
            let directory = tempfile::tempdir().unwrap();
            let service = node(&directory.path().join("service"));
            let viewer = node(&directory.path().join("viewer"));
            let host = Rc::new(
                service
                    .host(HostConfig {
                        one_time: true,
                        pattern: true,
                        agent_control: true,
                        approval: Approval::Prompt,
                        policy: kd_core::HostPolicy {
                            echo_chat: false,
                            permissions: vec![
                                Permission::View,
                                Permission::Input,
                                Permission::Chat,
                            ],
                            ..Default::default()
                        },
                        ..Default::default()
                    })
                    .await
                    .unwrap(),
            );
            let panel = Panel::start(&service, host.clone(), false, true, Rc::new(Deny)).unwrap();
            let valid = Rc::new(Cell::new(true));
            let (client, mut states) = connect_panel(panel.clone(), valid.clone()).await;
            assert_eq!(states.borrow().fingerprint, service.fingerprint());
            let old = states.borrow().one_time_password.clone();
            let password = client
                .call(Command::RefreshPassword)
                .await
                .unwrap()
                .as_str()
                .unwrap()
                .to_owned();
            assert_ne!(old, password);
            until(&mut states, |state| state.one_time_password == password).await;
            client
                .call(Command::SetPassword {
                    password: Some("example fixed password".into()),
                })
                .await
                .unwrap();
            until(&mut states, |state| state.has_fixed_password).await;
            let settings =
                std::fs::read_to_string(directory.path().join("service/settings.toml")).unwrap();
            assert!(settings.contains("fixed_password"));
            assert!(!settings.contains("example fixed password"));
            client
                .call(Command::SetPassword { password: None })
                .await
                .unwrap();
            until(&mut states, |state| !state.has_fixed_password).await;
            client
                .call(Command::AgentEnabled { enabled: true })
                .await
                .unwrap();
            until(&mut states, |state| state.agent_enabled).await;
            client
                .call(Command::AgentEnabled { enabled: false })
                .await
                .unwrap();

            let address = service.local_addr().unwrap();
            let connecting = tokio::task::spawn_local(async move {
                viewer
                    .connect_direct(
                        address,
                        None,
                        ConnectConfig {
                            password: Some(password),
                            permissions: vec![
                                Permission::View,
                                Permission::Input,
                                Permission::Chat,
                            ],
                            ..Default::default()
                        },
                    )
                    .await
            });
            let pending = until(&mut states, |state| !state.incoming.is_empty()).await;
            let request = pending.incoming[0].id.clone();
            client
                .call(Command::Approve {
                    id: request.clone(),
                    permissions: Some(control::encode(&[Permission::View, Permission::Chat])),
                })
                .await
                .unwrap();
            assert_eq!(
                client
                    .call(Command::Approve {
                        id: request,
                        permissions: Some(vec![])
                    })
                    .await
                    .unwrap_err()
                    .code,
                "timeout"
            );
            let mut remote = connecting.await.unwrap().unwrap();
            let state = until(&mut states, |state| !state.sessions.is_empty()).await;
            let session = state.sessions[0].clone();
            assert_eq!(
                session.max_permissions,
                control::encode(&[Permission::View, Permission::Chat])
            );
            assert!(session.started_at_ms > 0);
            assert!(!session.path.is_empty());
            assert_eq!(session.approval, "user");
            assert!(!session.controller_platform.is_empty());
            let mut live = client.events();
            remote
                .send_chat("controller to service panel")
                .await
                .unwrap();
            tokio::time::timeout(Duration::from_secs(3), async {
                let mut direct = false;
                let mut group = false;
                while !(direct && group) {
                    match live.recv().await.unwrap() {
                        PanelEvent::Chat { session_id, text } => {
                            assert_eq!(session_id, session.id);
                            assert_eq!(text, "controller to service panel");
                            direct = true;
                        }
                        PanelEvent::GroupChat {
                            desktop_id,
                            message,
                        } => {
                            assert_eq!(desktop_id, 0);
                            assert_eq!(message["message"]["text"], "controller to service panel");
                            assert_ne!(message["message"]["sender"]["id"], 0);
                            group = true;
                        }
                        _ => {}
                    }
                }
            })
            .await
            .unwrap();
            client
                .call(Command::Chat {
                    session_id: session.id.clone(),
                    text: "service panel to controller".into(),
                })
                .await
                .unwrap();
            assert_eq!(
                remote.recv_chat().await.unwrap(),
                "service panel to controller"
            );
            let mut chat = remote.group_chat().unwrap().messages();
            client
                .call(Command::GroupChat {
                    text: "local user to group".into(),
                })
                .await
                .unwrap();
            let message = tokio::time::timeout(Duration::from_secs(3), chat.recv())
                .await
                .unwrap()
                .unwrap();
            assert_eq!(message.text, "local user to group");
            assert_eq!(message.sender.as_ref().unwrap().id, 0);
            assert_eq!(
                client
                    .call(Command::Permissions {
                        session_id: session.id.clone(),
                        permissions: control::encode(&[Permission::View, Permission::Input])
                    })
                    .await
                    .unwrap_err()
                    .code,
                "permission_denied"
            );
            client
                .call(Command::Permissions {
                    session_id: session.id.clone(),
                    permissions: control::encode(&[Permission::View]),
                })
                .await
                .unwrap();
            until(&mut states, |state| {
                state.sessions[0].permissions == control::encode(&[Permission::View])
            })
            .await;
            assert_eq!(
                client
                    .call(Command::Chat {
                        session_id: session.id.clone(),
                        text: "revoked".into()
                    })
                    .await
                    .unwrap_err()
                    .code,
                "permission_denied"
            );
            client
                .call(Command::AgentEnabled { enabled: true })
                .await
                .unwrap();
            client
                .call(Command::AgentEnabled { enabled: false })
                .await
                .unwrap();
            assert!(
                tokio::time::timeout(Duration::from_secs(5), remote.next_frame())
                    .await
                    .unwrap()
                    .is_some()
            );
            valid.set(false);
            let hidden_password = host.refresh_one_time_password().unwrap();
            tokio::time::timeout(Duration::from_secs(3), async {
                while states.changed().await.is_ok() {}
            })
            .await
            .unwrap();
            assert_ne!(states.borrow().one_time_password, hidden_password);
            assert_eq!(
                client
                    .call(Command::RefreshPassword)
                    .await
                    .unwrap_err()
                    .code,
                "offline"
            );
            drop(client);
            let (client, mut states) = connect_panel(panel, Rc::new(Cell::new(true))).await;
            assert_eq!(
                states.borrow().sessions[0].max_permissions,
                session.max_permissions
            );
            assert_eq!(
                states.borrow().sessions[0].started_at_ms,
                session.started_at_ms
            );
            client
                .call(Command::Permissions {
                    session_id: session.id.clone(),
                    permissions: session.max_permissions,
                })
                .await
                .unwrap();
            until(&mut states, |state| {
                state.sessions[0].permissions.len() == 2
            })
            .await;
            client
                .call(Command::Disconnect {
                    session_id: session.id.clone(),
                })
                .await
                .unwrap();
            until(&mut states, |state| state.sessions.is_empty()).await;
            tokio::time::timeout(Duration::from_secs(3), remote.wait_closed())
                .await
                .unwrap();
            assert_eq!(remote.close_reason(), Some("disconnected_by_host"));
            assert_eq!(
                client
                    .call(Command::Chat {
                        session_id: session.id.clone(),
                        text: "ended".into()
                    })
                    .await
                    .unwrap_err()
                    .code,
                "closed"
            );
            host.shutdown().await.unwrap();
        })
        .await;
}

#[tokio::test]
async fn clearing_unattended_password_requires_a_new_local_decision() {
    tokio::task::LocalSet::new()
        .run_until(async {
            let directory = tempfile::tempdir().unwrap();
            let service = node(&directory.path().join("service"));
            let viewer = node(&directory.path().join("viewer"));
            let host = Rc::new(
                service
                    .host(HostConfig {
                        pattern: true,
                        one_time: true,
                        password: Some("example unattended password".into()),
                        approval: Approval::Auto,
                        ..Default::default()
                    })
                    .await
                    .unwrap(),
            );
            let panel = Panel::start(&service, host.clone(), false, true, Rc::new(Deny)).unwrap();
            let (client, mut states) = connect_panel(panel, Rc::new(Cell::new(true))).await;
            client
                .call(Command::SetPassword { password: None })
                .await
                .unwrap();
            let password = states.borrow().one_time_password.clone();
            let connecting = tokio::task::spawn_local(async move {
                viewer
                    .connect_direct(
                        service.local_addr().unwrap(),
                        None,
                        ConnectConfig {
                            password: Some(password),
                            permissions: vec![Permission::View],
                            ..Default::default()
                        },
                    )
                    .await
            });
            let state = until(&mut states, |state| !state.incoming.is_empty()).await;
            assert!(state.sessions.is_empty());
            client
                .call(Command::Approve {
                    id: state.incoming[0].id.clone(),
                    permissions: None,
                })
                .await
                .unwrap();
            assert!(connecting.await.unwrap().is_err());
            host.shutdown().await.unwrap();
        })
        .await;
}

#[cfg(unix)]
#[tokio::test]
async fn real_private_socket_rejects_an_unauthorized_peer_and_cleans_up() {
    use std::os::unix::fs::PermissionsExt;
    tokio::task::LocalSet::new()
        .run_until(async {
            let directory = tempfile::tempdir().unwrap();
            let service = node(&directory.path().join("service"));
            let host = Rc::new(
                service
                    .host(HostConfig {
                        pattern: true,
                        one_time: true,
                        ..Default::default()
                    })
                    .await
                    .unwrap(),
            );
            let panel = Panel::start(&service, host.clone(), false, false, Rc::new(Deny)).unwrap();
            let path = directory.path().join("panel.sock");
            let valid = Rc::new(Cell::new(false));
            let auth = valid.clone();
            std::fs::set_permissions(directory.path(), std::fs::Permissions::from_mode(0o700))
                .unwrap();
            let listener = control::listen_unix(&path, panel, move || auth.get()).unwrap();
            assert_eq!(
                std::fs::metadata(&path).unwrap().permissions().mode() & 0o777,
                0o600
            );
            assert!(
                Client::from_stream(tokio::net::UnixStream::connect(&path).await.unwrap())
                    .await
                    .is_err()
            );
            valid.set(true);
            let (client, _) =
                Client::from_stream(tokio::net::UnixStream::connect(&path).await.unwrap())
                    .await
                    .unwrap();
            assert!(client.call(Command::RefreshPassword).await.is_ok());
            drop(listener);
            assert!(!path.exists());
            host.shutdown().await.unwrap();
        })
        .await;
}

#[tokio::test]
async fn dropping_desktop_refuses_its_owned_prompt_and_old_ids_cannot_be_replayed() {
    tokio::task::LocalSet::new()
        .run_until(async {
            let directory = tempfile::tempdir().unwrap();
            let service = node(&directory.path().join("service"));
            let viewer = node(&directory.path().join("viewer"));
            let host = Rc::new(
                service
                    .host(HostConfig {
                        pattern: true,
                        one_time: true,
                        ..Default::default()
                    })
                    .await
                    .unwrap(),
            );
            let panel = Panel::start(&service, host.clone(), false, false, Rc::new(Deny)).unwrap();
            let (client, mut states) = connect_panel(panel.clone(), Rc::new(Cell::new(true))).await;
            let password = states.borrow().one_time_password.clone();
            let connecting = tokio::task::spawn_local(async move {
                viewer
                    .connect_direct(
                        service.local_addr().unwrap(),
                        None,
                        ConnectConfig {
                            password: Some(password),
                            permissions: vec![Permission::View],
                            ..Default::default()
                        },
                    )
                    .await
            });
            let state = until(&mut states, |state| !state.incoming.is_empty()).await;
            let old = state.incoming[0].id.clone();
            drop(client);
            assert!(
                tokio::time::timeout(Duration::from_secs(5), connecting)
                    .await
                    .unwrap()
                    .unwrap()
                    .is_err()
            );
            let (client, state) = connect_panel(panel, Rc::new(Cell::new(true))).await;
            assert!(state.borrow().incoming.is_empty());
            assert_eq!(
                client
                    .call(Command::Approve {
                        id: old,
                        permissions: Some(control::encode(&[Permission::View]))
                    })
                    .await
                    .unwrap_err()
                    .code,
                "timeout"
            );
            host.shutdown().await.unwrap();
        })
        .await;
}

#[tokio::test]
async fn interactive_panel_opens_reverse_viewer_with_the_services_original_key() {
    use kd_core::{HostEvent, SwitchEndpoint, SwitchState};

    tokio::task::LocalSet::new()
        .run_until(tokio::time::timeout(Duration::from_secs(30), async {
            let root = tempfile::tempdir().unwrap();
            let controller = node(&root.path().join("controller"));
            let service = node(&root.path().join("service"));
            let desktop = node(&root.path().join("desktop"));
            let original_host = service
                .host(HostConfig {
                    pattern: true,
                    approval: Approval::Auto,
                    ..Default::default()
                })
                .await
                .unwrap();
            let reverse_host = controller
                .host(HostConfig {
                    pattern: true,
                    approval: Approval::Prompt,
                    ..Default::default()
                })
                .await
                .unwrap();
            let mut original_events = original_host.subscribe();
            let mut reverse_events = reverse_host.subscribe();
            let panel = Panel::start(
                &service,
                Rc::new(original_host),
                false,
                false,
                Rc::new(Deny),
            )
            .unwrap();
            let authorizes = Rc::new(Cell::new(true));
            let (client, mut snapshots) = connect_panel(panel, authorizes.clone()).await;
            let password = snapshots.borrow().one_time_password.clone();
            let original_options = || ConnectConfig {
                password: Some(password.clone()),
                permissions: vec![Permission::View],
                switch_control: true,
                ..Default::default()
            };
            let mut before = controller
                .connect_direct(
                    service.local_addr().unwrap(),
                    Some(service.public_key()),
                    original_options(),
                )
                .await
                .unwrap();
            assert!(before.switch_initiator().is_none());
            before.close().await.unwrap();
            while !matches!(
                original_events.recv().await.unwrap(),
                HostEvent::SessionEnded { .. }
            ) {}
            let mut events = client.events();
            client.call(Command::SwitchReady).await.unwrap();
            let snapshot = until(&mut snapshots, |state| state.one_time_password != password).await;
            let original = controller
                .connect_direct(
                    service.local_addr().unwrap(),
                    Some(service.public_key()),
                    ConnectConfig {
                        password: Some(snapshot.one_time_password),
                        ..original_options()
                    },
                )
                .await
                .unwrap();
            let switch = original.switch_initiator().unwrap();
            let issuer = reverse_host.switch_issuer();
            let (result, viewer) = tokio::join!(switch.request(&issuer, |_| {}), async {
                let mut viewer = None;
                loop {
                    let PanelEvent::ControlSwitch(event) = events.recv().await.unwrap() else {
                        continue;
                    };
                    let session_id = event.session_id;
                    let request_id = event.request_id;
                    match event.state {
                        SwitchState::Incoming { .. } => {
                            client
                                .call(Command::SwitchAnswer {
                                    session_id,
                                    request_id,
                                    allow: true,
                                })
                                .await
                                .unwrap();
                        }
                        SwitchState::Connecting => {
                            let endpoint = SwitchEndpoint::new().unwrap();
                            let address = client
                                .call(Command::SwitchConnect {
                                    session_id: session_id.clone(),
                                    request_id,
                                    desktop: endpoint.address().unwrap(),
                                })
                                .await
                                .unwrap();
                            let next = desktop
                                .adopt_switch(endpoint, serde_json::from_value(address).unwrap())
                                .await
                                .unwrap();
                            client
                                .call(Command::SwitchConnected {
                                    session_id,
                                    request_id,
                                    result: Ok(next.session_id().into()),
                                })
                                .await
                                .unwrap();
                            viewer = Some(next);
                        }
                        SwitchState::Completed { new_session_id } => {
                            let viewer = viewer.unwrap();
                            assert_eq!(viewer.session_id(), new_session_id);
                            break viewer;
                        }
                        other => panic!("unexpected switch status: {other:?}"),
                    }
                }
            },);
            result.unwrap();
            assert_eq!(original.wait_closed().await, "Closed(Normal)");
            loop {
                match reverse_events.recv().await.unwrap() {
                    HostEvent::SessionStarted {
                        peer, session_id, ..
                    } => {
                        assert_eq!(session_id, viewer.session_id());
                        assert_eq!(peer.fingerprint, service.fingerprint());
                        assert_ne!(peer.fingerprint, desktop.fingerprint());
                        break;
                    }
                    HostEvent::ConnectionRequest(_) => panic!("unexpected reverse approval prompt"),
                    _ => {}
                }
            }
            authorizes.set(false);
            viewer.wait_closed().await;
        }))
        .await
        .unwrap();
}
