use super::*;
use kd_agent::{
    control_client::Client,
    control_protocol::{Confirmation, Incoming, Session, Snapshot},
};
use serde_json::{Value, json};
use tokio::io::{AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt};

use crate::service_host::ServiceHost;

async fn read(stream: &mut (impl AsyncRead + Unpin)) -> Value {
    let length = stream.read_u32().await.unwrap();
    let mut bytes = vec![0; length as usize];
    stream.read_exact(&mut bytes).await.unwrap();
    serde_json::from_slice(&bytes).unwrap()
}
async fn write(stream: &mut (impl AsyncWrite + Unpin), value: Value) {
    let bytes = serde_json::to_vec(&value).unwrap();
    stream.write_u32(bytes.len() as u32).await.unwrap();
    stream.write_all(&bytes).await.unwrap();
}
async fn fake_service(
    snapshot: Snapshot,
) -> (
    Client,
    tokio::sync::watch::Receiver<Snapshot>,
    mpsc::UnboundedReceiver<Value>,
    tokio::sync::watch::Sender<Snapshot>,
    AbortHandle,
) {
    let (mut server, app) = tokio::io::duplex(4096);
    let (calls, recorded) = mpsc::unbounded_channel();
    let (states, mut changes) = tokio::sync::watch::channel(snapshot.clone());
    let task = tokio::task::spawn_local(async move {
        assert_eq!(
            read(&mut server).await,
            json!({"Hello": {
                "version": 1,
                "events": true,
                "host_rejections": true,
                "group_chat": true,
                "fraud_warnings_supported": true,
            }})
        );
        write(&mut server, json!({"State":snapshot})).await;
        let (mut reader, mut writer) = tokio::io::split(server);
        let (requests, mut incoming) = mpsc::channel(32);
        let reader = tokio::task::spawn_local(async move {
            loop {
                if requests.send(read(&mut reader).await).await.is_err() {
                    break;
                }
            }
        });
        struct Reader(AbortHandle);
        impl Drop for Reader {
            fn drop(&mut self) {
                self.0.abort();
            }
        }
        let _reader = Reader(reader.abort_handle());
        loop {
            tokio::select! {
                request = incoming.recv() => {
                    let Some(request) = request else { break; };
                    let call = &request["Call"];
                    calls.send(call["command"].clone()).unwrap();
                    let result = match call["command"]["kind"].as_str() {
                        Some("RefreshPassword") => json!({"Ok":"service-next"}),
                        Some("NearBrowse") => json!({"Ok":[{
                            "device": {
                                "id": "example-screen",
                                "name": "Example screen",
                                "fingerprint": "example-fingerprint",
                                "addresses": ["192.0.2.4:5000"]
                            },
                            "platform": "windows",
                            "accepts_casts": true
                        }]}),
                        _ => json!({"Ok":null}),
                    };
                    write(&mut writer, json!({"Reply":{"id":call["id"],"result":result}})).await;
                }
                changed = changes.changed() => {
                    if changed.is_err() { break; }
                    let snapshot = changes.borrow_and_update().clone();
                    write(&mut writer, json!({"State":snapshot})).await;
                }
            }
        }
        reader.abort();
    });
    let (client, events) = Client::from_stream(app).await.unwrap();
    (client, events, recorded, states, task.abort_handle())
}
fn state() -> Snapshot {
    Snapshot {
        server: "https://example.com".into(),
        device_id: Some("service-device".into()),
        fingerprint: "service-fingerprint".into(),
        status: "online".into(),
        one_time_password: "service-once".into(),
        has_fixed_password: true,
        sessions: vec![Session {
            id: "host-session".into(),
            controller_id: "controller-one".into(),
            controller_name: "Example controller".into(),
            controller_platform: "windows".into(),
            approval: "automatic".into(),
            started_at_ms: 123456,
            path: "relay_ws".into(),
            direct_route: None,
            bytes_sent: 0,
            bytes_received: 0,
            permissions: vec![kd_sdk::Permission::View as i32],
            max_permissions: vec![
                kd_sdk::Permission::View as i32,
                kd_sdk::Permission::Input as i32,
            ],
            workspace_adjustment: None,
            virtual_display: None,
            matched_display: None,
            app_view: None,
            annotation: None,
            voice: None,
            camera: None,
        }],
        incoming: vec![Incoming {
            id: "approval-one".into(),
            controller_id: "controller-two".into(),
            controller_name: "New controller".into(),
            fingerprint: "controller-fingerprint".into(),
            sas: "123456".into(),
            first_contact: true,
            permissions: vec![kd_sdk::Permission::View as i32],
            expires_at_ms: 9999999999999,
            online_participants: Vec::new(),
        }],
        confirmations: vec![Confirmation {
            id: "agent-one".into(),
            session_id: "host-session".into(),
            method: "exec".into(),
            params: json!({"argv":["example"]}),
            requested_at_ms: 123456,
            expires_at_ms: 9999999999999,
        }],
        agent_enabled: true,
        ..Default::default()
    }
}

#[test]
fn service_kvm_forwards_operations_and_snapshots_and_resets_on_disconnect() {
    kd_sdk::run(async {
        let data = tempfile::tempdir().unwrap();
        let desk = KubeDesk::builder()
            .data_dir(data.path())
            .server("")
            .listen("127.0.0.1:0".parse().unwrap())
            .build()
            .unwrap();
        desk.core_node().mark_near_service_managed();
        let mut root = Root { current_console: Some(true), ..Default::default() };
        root.set_desk(Some(desk));
        assert!(root.kvm.is_none());

        let initial = r#"{ "role": "idle", "enabled": false }"#;
        let changed = r#"{ "role": "idle", "enabled": true }"#;
        let (client, mut states, mut calls, updates, task) = fake_service(Snapshot {
            near_kvm: Some(initial.into()),
            ..state()
        }).await;
        let snapshot = states.borrow_and_update().clone();
        let mut service = ServiceHost::new(client, states);
        TEST_EVENTS.with(|events| events.borrow_mut().clear());
        service.apply(snapshot).unwrap();
        root.service = Some(service);

        let (reply, response) = tokio::sync::oneshot::channel();
        let operation = r#"{ "kind": "setEnabled", "on": true }"#;
        root.client_assistance(assistance::AssistanceRequest {
            kind: "kvm".into(),
            text: operation.into(),
            ..Default::default()
        }, reply).await;
        assert_eq!(response.await.unwrap().unwrap(), "null");
        assert_eq!(calls.recv().await.unwrap(), json!({ "kind": "NearKvm", "operation": operation }));

        updates.send_modify(|snapshot| snapshot.near_kvm = Some(changed.into()));
        let service = root.service.as_mut().unwrap();
        let Some(crate::service_host::Update::State(snapshot)) = service.next().await else {
            panic!("missing keyboard and mouse sharing snapshot");
        };
        service.apply(*snapshot).unwrap();
        task.abort();
        assert!(service.next().await.is_none());
        assert!(matches!(root.kvm_backend().unwrap().call(operation).await, Err(error) if error.code == "kvmUnsupported"));
        root.service.take();
        TEST_EVENTS.with(|events| {
            let events = events.borrow();
            let kvm: Vec<_> = events.iter().filter(|event| event.kind.starts_with("kvm")).map(|event| (event.kind.as_str(), event.text.as_str())).collect();
            assert_eq!(kvm, [("kvm", initial), ("kvm", changed), ("kvm_reset", "")]);
        });

        let portable = KubeDesk::builder()
            .data_dir(data.path().join("portable"))
            .server("")
            .listen("127.0.0.1:0".parse().unwrap())
            .build().unwrap();
        root.set_desk(Some(portable));
        assert!(root.kvm.is_none());
        assert!(matches!(root.kvm_backend(), Err(error) if error.code == "kvmUnsupported"));
    }).unwrap();
}

#[test]
fn service_kvm_does_not_send_unknown_commands_to_older_services() {
    kd_sdk::run(async {
        let (client, _states, mut calls, _updates, task) = fake_service(state()).await;
        let result = crate::kvm::Backend::Service(client.clone())
            .call(r#"{"kind":"leaveGroup"}"#)
            .await;
        assert!(matches!(result, Err(error) if error.code == "kvmUnsupported"));
        assert!(calls.try_recv().is_err());
        client
            .call(kd_agent::control_protocol::Command::RefreshPassword)
            .await
            .unwrap();
        assert_eq!(calls.recv().await.unwrap()["kind"], "RefreshPassword");
        task.abort();
    })
    .unwrap();
}

#[test]
fn service_console_browses_through_the_service_only_when_asked() {
    kd_sdk::run(async {
        let data = tempfile::tempdir().unwrap();
        let mut root = Root {
            service_directory: data.path().to_owned(),
            ..Root::default()
        };
        let desk = KubeDesk::builder()
            .data_dir(data.path().join("controller"))
            .server("")
            .listen("127.0.0.1:0".parse().unwrap())
            .build()
            .unwrap();
        root.set_desk(Some(desk.clone()));
        let (client, states, mut calls, _updates, task) = fake_service(Snapshot {
            near_identity: Some(desk.core_node().near_service_identity()),
            near_browse_supported: true,
            ..state()
        })
        .await;
        root.attach_service(client, states).await.unwrap();
        assert_eq!(calls.try_recv().unwrap()["kind"], "NearReady");
        assert_eq!(
            calls.try_recv().unwrap(),
            json!({"kind": "NearDiscovery", "cast": false, "kvm": false}),
        );
        assert!(calls.try_recv().is_err());

        let (reply, response) = tokio::sync::oneshot::channel();
        root.cast_call(cast::Request::Targets, reply).await;
        let targets: Value = serde_json::from_str(&response.await.unwrap().unwrap()).unwrap();
        assert_eq!(targets[0]["id"], "example-screen");
        assert_eq!(targets[0]["accepts_casts"], true);
        assert_eq!(
            calls.try_recv().unwrap(),
            json!({"kind": "NearBrowse", "millis": 2000}),
        );
        task.abort();
    })
    .unwrap();
}

#[test]
fn service_snapshot_preserves_second_screen_end_reasons() {
    use kd_core::second_screen::{Phase, Role, Summary};

    kd_sdk::run(async {
        for reason in ["local", "remote", "network"] {
            let screen = Summary {
                id: "screen".into(),
                peer_id: "display".into(),
                peer_name: "Example display".into(),
                role: Role::Host,
                side: "right".into(),
                pixel_width: 800,
                pixel_height: 600,
                refresh_hz: 60,
                scale: 1.0,
                phase: Phase::Live,
                end_reason: None,
                physical_display: None,
            };
            let initial = Snapshot {
                second_screens: vec![screen.clone()],
                ..state()
            };
            let (client, states, _calls, updates, task) = fake_service(initial.clone()).await;
            let mut service = ServiceHost::new(client, states);
            service.apply(initial).unwrap();
            assert!(service.has_second_screen(&screen.id));
            TEST_EVENTS.with(|events| events.borrow_mut().clear());

            updates.send_replace(Snapshot {
                ended_second_screens: vec![Summary {
                    phase: Phase::Ended,
                    end_reason: Some(reason.into()),
                    ..screen.clone()
                }],
                ..state()
            });
            let Some(crate::service_host::Update::State(snapshot)) =
                tokio::time::timeout(Duration::from_secs(3), service.next())
                    .await
                    .unwrap()
            else {
                panic!("service did not send the terminal snapshot");
            };
            service.apply(*snapshot).unwrap();
            assert!(!service.has_second_screen(&screen.id));
            TEST_EVENTS.with(|events| {
                let events = events.borrow();
                let ended = events
                    .iter()
                    .find(|event| event.kind == "second_screen_session")
                    .unwrap();
                let summary: Summary = serde_json::from_str(&ended.text).unwrap();
                assert_eq!(summary.phase, Phase::Ended);
                assert_eq!(summary.end_reason.as_deref(), Some(reason));
            });
            task.abort();
        }
    })
    .unwrap();
}

#[test]
fn service_retry_fields_and_command_are_supported_without_sending_it_to_older_services() {
    kd_sdk::run(async {
        for reconnect_supported in [false, true] {
            let snapshot = Snapshot {
                status: "connecting".into(),
                retry_at_ms: reconnect_supported.then_some(5_000),
                retry_reason: reconnect_supported.then(|| "rate_limited".into()),
                reconnect_supported,
                ..Default::default()
            };
            let (client, states, mut calls, updates, task) = fake_service(snapshot).await;
            let data = tempfile::tempdir().unwrap();
            let desk = KubeDesk::builder()
                .data_dir(data.path())
                .server("")
                .listen("127.0.0.1:0".parse().unwrap())
                .build()
                .unwrap();
            let mut root = Root {
                desk: Some(desk),
                service_directory: data.path().into(),
                ..Default::default()
            };
            root.attach_service(client, states).await.unwrap();
            // Windows opens another node for the application when it attaches to the service.
            let own_links = root.desk.as_ref().unwrap().core_node().connection_checks();
            let info = root.info.as_ref().unwrap();
            assert_eq!(info.retry_at_ms, reconnect_supported.then_some(5_000));
            assert_eq!(
                info.retry_reason.as_deref(),
                reconnect_supported.then_some("rate_limited")
            );
            let (reply, result) = oneshot::channel();
            root.command(Command::ReconnectServer(reply)).await;
            result.await.unwrap().unwrap();
            // The sessions this application controls do not run in the service.
            assert!(own_links.has_changed().unwrap());
            if reconnect_supported {
                assert_eq!(
                    calls.recv().await.unwrap(),
                    json!({"kind":"ReconnectServer"})
                );
                updates.send_replace(Snapshot {
                    status: "error".into(),
                    error_code: Some("server_key_mismatch".into()),
                    error_message: Some("changed key".into()),
                    reconnect_supported,
                    ..Default::default()
                });
                let service = root.service.as_mut().unwrap();
                let Some(crate::service_host::Update::State(snapshot)) = service.next().await
                else {
                    panic!("service did not publish the permanent error");
                };
                let info = service.apply(*snapshot).unwrap();
                assert!(info.retry_at_ms.is_none());
                assert!(info.retry_reason.is_none());
                let error = info.start_error.unwrap();
                assert_eq!(error.code, "server_key_mismatch");
                assert_eq!(error.message, "changed key");
            } else {
                assert!(calls.try_recv().is_err());
            }
            let service = root.service.as_ref().unwrap();
            service
                .call(kd_agent::control_protocol::Command::RefreshPassword)
                .await
                .unwrap();
            assert_eq!(
                calls.recv().await.unwrap(),
                json!({"kind":"RefreshPassword"})
            );
            task.abort();
        }
    })
    .unwrap();
}

#[test]
fn installed_host_reports_the_retry_reason_after_an_online_ban() {
    async fn wait_for_info(
        service: &mut ServiceHost,
        matches: impl Fn(&ClientInfo) -> bool,
    ) -> ClientInfo {
        tokio::time::timeout(Duration::from_secs(10), async {
            loop {
                if let crate::service_host::Update::State(snapshot) = service.next().await.unwrap()
                {
                    let info = service.apply(*snapshot).unwrap();
                    if matches(&info) {
                        return info;
                    }
                }
            }
        })
        .await
        .expect("service registration status did not change")
    }

    kd_sdk::run(async {
        const TOKEN: &str = "test-platform-token";
        let directory = tempfile::tempdir().unwrap();
        let token_file = directory.path().join("platform-token");
        std::fs::write(&token_file, TOKEN).unwrap();
        let server = kd_server::start(kd_server::Config {
            data_dir: directory.path().join("server"),
            http_listen: "127.0.0.1:0".parse().unwrap(),
            quic_listen: Some("127.0.0.1:0".parse().unwrap()),
            public_url: "http://127.0.0.1:0".into(),
            platform_token_file: Some(token_file),
            ..Default::default()
        })
        .await
        .unwrap();
        let address = format!("http://{}", server.http_addr);
        let node = kd_core::Node::new(kd_core::NodeConfig {
            data_dir: Some(directory.path().join("service")),
            server: Some(address.clone()),
            server_key: Some(server.public_key().to_bytes()),
            ..Default::default()
        })
        .unwrap();
        let host = Rc::new(node.host(kd_core::HostConfig {
            id: Some("example-host".into()),
            pattern: true,
            ..Default::default()
        }).await.unwrap());
        let panel = kd_agent::control::Panel::start(
            &node, host.clone(), false, false, Rc::new(kd_agent::control::Deny),
        ).unwrap();
        let (server_stream, app_stream) = tokio::io::duplex(4096);
        let panel_task = tokio::task::spawn_local(panel.serve(server_stream, || true));
        let (client, states) = Client::from_stream(app_stream).await.unwrap();
        let mut root = Root::default();
        root.attach_service(client, states).await.unwrap();
        let info = root.info.as_ref().unwrap();
        assert_eq!(info.status, "online");
        assert!(info.retry_reason.is_none());

        let http = reqwest::Client::builder().no_proxy().build().unwrap();
        let ban: Value = http.post(format!("{address}/api/platform/bans"))
            .bearer_auth(TOKEN)
            .json(&json!({"actor":"operator","reason":"example reason","kind":"device","value":"example-host"}))
            .send().await.unwrap().error_for_status().unwrap().json().await.unwrap();
        let service = root.service.as_mut().unwrap();
        let info = wait_for_info(service, |info| info.retry_reason.is_some()).await;
        assert_eq!(info.status, "connecting");
        assert_eq!(info.retry_reason.as_deref(), Some("blocked"));
        assert!(info.retry_at_ms.is_some());
        assert!(info.start_error.is_none());

        let ban_id = ban["id"].as_str().unwrap();
        http.post(format!("{address}/api/platform/bans/{ban_id}/revoke"))
            .bearer_auth(TOKEN)
            .json(&json!({"actor":"operator","reason":"example reason"}))
            .send().await.unwrap().error_for_status().unwrap();
        service.call(kd_agent::control_protocol::Command::ReconnectServer).await.unwrap();
        let info = wait_for_info(service, |info| info.status == "online").await;
        assert_eq!(info.device_id.as_deref(), Some("example-host"));
        assert!(info.retry_reason.is_none());
        assert!(info.retry_at_ms.is_none());

        drop(root);
        panel_task.await.unwrap().unwrap();
        host.shutdown().await.unwrap();
        server.shutdown().await.unwrap();
    })
    .unwrap();
}

#[test]
fn device_claim_uses_the_attached_service_registration_and_negotiates_support() {
    kd_sdk::run(async {
        let directory = tempfile::tempdir().unwrap();
        let password = "example administrator password";
        let config = kd_server::Config {
            data_dir: directory.path().join("server"),
            http_listen: "127.0.0.1:0".parse().unwrap(),
            quic_listen: Some("127.0.0.1:0".parse().unwrap()),
            public_url: "http://127.0.0.1:0".into(),
            ..Default::default()
        };
        kd_server::create_admin(&config, "admin".into(), password.into())
            .await
            .unwrap();
        let server = kd_server::start(config).await.unwrap();
        let address = format!("http://{}", server.http_addr);
        let pin = *server.public_key().as_bytes();
        let node = kd_core::Node::new(kd_core::NodeConfig {
            data_dir: Some(directory.path().join("service")),
            server: Some(address.clone()),
            server_key: Some(pin),
            ..Default::default()
        })
        .unwrap();
        let host = Rc::new(
            node.host(kd_core::HostConfig {
                id: Some("service-host".into()),
                pattern: true,
                ..Default::default()
            })
            .await
            .unwrap(),
        );
        let panel = kd_agent::control::Panel::start(
            &node,
            host.clone(),
            false,
            false,
            Rc::new(kd_agent::control::Deny),
        )
        .unwrap();
        let (service, app) = tokio::io::duplex(4096);
        tokio::task::spawn_local(panel.serve(service, || true));
        let (client, states) = Client::from_stream(app).await.unwrap();
        assert!(states.borrow().claim_supported);

        let mut root = Root {
            app_directory: directory.path().join("core"),
            service_directory: directory.path().into(),
            app_server: address.clone(),
            app_pin: Some(pin),
            ..Default::default()
        };
        let desk = root.app_desk(true).await.unwrap();
        desk.core_node().set_controller_only(true).await.unwrap();
        let controller_id = desk.initialize().await.unwrap().device_id;
        assert_ne!(controller_id, "service-host");
        root.desk = Some(desk);
        root.attach_service(client, states).await.unwrap();
        let account = kd_sdk::account::AccountClient::new(&address, &root.app_directory).unwrap();
        let user = account.sign_in("admin", password, None).await.unwrap();
        root.account = Some((address.clone(), account));

        async fn call(root: &mut Root, request: Value) -> Value {
            let (reply, result) = oneshot::channel();
            root.account_call(
                crate::account::request(&request.to_string()).unwrap(),
                reply,
            )
            .await;
            serde_json::from_str(&result.await.unwrap().unwrap()).unwrap()
        }
        let claim = json!({"kind":"claim_this_device","user_id":user.id});
        assert_eq!(call(&mut root, claim.clone()).await, "added");
        let devices = call(&mut root, json!({"kind":"devices"})).await;
        assert_eq!(devices.as_array().unwrap().len(), 1);
        assert_eq!(devices[0]["id"], "service-host");
        assert_eq!(devices[0]["is_local"], true);

        let old_snapshot = Snapshot {
            server: address,
            server_key: Some(pin.to_vec()),
            ..state()
        };
        let (old, states, mut calls, _updates, fake_task) = fake_service(old_snapshot).await;
        root.attach_service(old.clone(), states).await.unwrap();
        assert_eq!(call(&mut root, claim.clone()).await, "unsupported");
        let error = old
            .call(kd_agent::control_protocol::Command::PublishClaimCode {
                device_id: "service-host".into(),
            })
            .await
            .unwrap_err();
        assert_eq!(error.code, "unsupported");
        assert!(calls.try_recv().is_err());
        old.call(kd_agent::control_protocol::Command::RefreshPassword)
            .await
            .unwrap();
        assert_eq!(calls.recv().await.unwrap()["kind"], "RefreshPassword");
        root.app_pin = Some([0; 32]);
        assert_eq!(call(&mut root, claim).await, "different_server");
        fake_task.abort();
        drop(root);
        host.shutdown().await.unwrap();
        server.shutdown().await.unwrap();
    })
    .unwrap();
}

#[test]
fn windows_read_only_service_keeps_public_host_status_separate_from_controller_state() {
    use kd_agent::control_protocol::{WindowsHostStatus, WindowsPanelAccess};

    kd_sdk::run(async {
        let directory = tempfile::tempdir().unwrap();
        let mut root = Root {
            service_directory: directory.path().into(),
            app_directory: directory.path().join("core"),
            ..Default::default()
        };
        TEST_EVENTS.with(|events| events.borrow_mut().clear());
        root.wait_for_windows_service(WindowsServiceAccess::ReadOnly)
            .await
            .unwrap();
        let status = WindowsHostStatus {
            device_id: Some("example-host".into()),
            device_name: "Example PC".into(),
            server_status: "online".into(),
            sessions: Some(Vec::new()),
            current_session_id: 5,
            panel_access: WindowsPanelAccess::VacantConsoleNeedsAdministrator,
        };
        root.publish_windows_host_status(Some(status.clone()));
        root.publish_windows_host_status(Some(status));
        let node = root.desk.as_ref().unwrap().core_node();
        assert!(node.near_desktop_identity().is_none());
        assert!(node.is_own_near_id("example-host"));
        root.desktop_server_status(HostServerStatus::Offline).await;
        assert!(root.service.is_none() && root.host.is_none());
        assert_ne!(
            root.info.as_ref().unwrap().device_id.as_deref(),
            Some("example-host")
        );
        assert!(root.info.as_ref().unwrap().one_time_password.is_empty());
        assert_eq!(
            root.set_device_name("New name").await.unwrap_err().code,
            "offline"
        );
        root.publish_windows_host_status(None);
        root.wait_for_windows_service(WindowsServiceAccess::OtherSession)
            .await
            .unwrap();
        TEST_EVENTS.with(|events| {
            let events = events.borrow();
            let statuses: Vec<Value> = events
                .iter()
                .filter(|event| event.kind == "windows_host_status")
                .map(|event| serde_json::from_str(&event.text).unwrap())
                .collect();
            assert_eq!(statuses.len(), 2);
            assert_eq!(statuses[0]["read_only"], true);
            assert_eq!(statuses[0]["host"]["device_id"], "example-host");
            assert_eq!(statuses[0]["host"]["current_session_id"], 5);
            assert_eq!(
                statuses[0]["host"]["panel_access"],
                "vacant_console_needs_administrator"
            );
            assert!(statuses[1].is_null());
            let reasons: Vec<Value> = events
                .iter()
                .filter(|event| event.kind == "service_mode")
                .map(|event| serde_json::from_str::<Value>(&event.text).unwrap()["reason"].clone())
                .collect();
            assert_eq!(reasons, [json!("read_only"), json!("other_session")]);
        });
    })
    .unwrap();
}

#[test]
fn windows_service_in_another_session_leaves_an_online_controller_without_hosting() {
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
        kd_server::create_admin(
            &config,
            "admin".into(),
            "example administrator password".into(),
        )
        .await
        .unwrap();
        let key = kd_server::load_identity(&config.data_dir)
            .unwrap()
            .0
            .public_identity()
            .to_bytes();
        let address = format!("http://{http_listen}");
        let mut root = Root {
            service_directory: directory.path().into(),
            app_directory: directory.path().join("core"),
            app_server: address.clone(),
            app_pin: Some(key),
            current_console: Some(false),
            ..Default::default()
        };
        TEST_EVENTS.with(|events| events.borrow_mut().clear());
        root.wait_for_windows_service(WindowsServiceAccess::Starting)
            .await
            .unwrap();
        root.wait_for_windows_service(WindowsServiceAccess::OtherSession)
            .await
            .unwrap();
        TEST_EVENTS.with(|events| {
            let reasons: Vec<_> = events
                .borrow()
                .iter()
                .filter(|event| event.kind == "service_mode")
                .map(|event| serde_json::from_str::<Value>(&event.text).unwrap()["reason"].clone())
                .collect();
            assert_eq!(reasons, [json!("starting"), json!("other_session")]);
        });
        let next = |status: &HostServerStatus| {
            matches!(status, HostServerStatus::Connecting { retry_at: Some(_) })
        };
        tokio::time::timeout(
            Duration::from_secs(8),
            root.server_status.as_mut().unwrap().wait_for(next),
        )
        .await
        .unwrap()
        .unwrap();
        assert!(root.host.is_none());

        let server = kd_server::start(config).await.unwrap();
        let (reply, result) = oneshot::channel();
        root.command(Command::ReconnectServer(reply)).await;
        result.await.unwrap().unwrap();
        let status = tokio::time::timeout(
            Duration::from_secs(8),
            root.server_status
                .as_mut()
                .unwrap()
                .wait_for(|status| matches!(status, HostServerStatus::Online)),
        )
        .await
        .unwrap()
        .unwrap()
        .clone();
        root.desktop_server_status(status).await;
        let info = root.info.as_ref().unwrap();
        let controller_id = info.device_id.clone().unwrap();
        assert_eq!(info.status, "online");
        assert!(info.one_time_password.is_empty());
        assert!(root.host.is_none());

        let (reply, result) = oneshot::channel();
        root.cast_call(
            cast::Request::Receive {
                screen: None,
                enabled: Some(true),
            },
            reply,
        )
        .await;
        assert_eq!(result.await.unwrap().unwrap_err().code, "remoteSession");
        assert!(root.casting.listener.is_none());
        let node = root.desk.as_ref().unwrap().core_node();
        assert!(!node.cast_receiving());
        assert!(node.cast_sending_allowed());

        let (reply, result) = oneshot::channel();
        root.client_assistance(
            assistance::AssistanceRequest {
                kind: "kvm".into(),
                text: json!({"kind":"setEnabled", "on":true}).to_string(),
                ..Default::default()
            },
            reply,
        )
        .await;
        assert_eq!(result.await.unwrap().unwrap_err().code, "remoteSession");
        assert!(root.kvm_service_mode);
        assert!(root.kvm.is_none());

        let (reply, result) = oneshot::channel();
        root.second_screen_call(second_screen::Request::Support, reply)
            .await;
        assert_eq!(
            serde_json::from_str::<Value>(&result.await.unwrap().unwrap()).unwrap(),
            json!({"supported":false, "reason":"remoteSession"})
        );
        let (reply, result) = oneshot::channel();
        let request = assistance::request(
            &json!({
                "kind": "second_screen",
                "second_screen": {
                    "action": "start",
                    "id": "test",
                    "target": {
                        "id": "example-display", "name": "Example display", "platform": "windows",
                        "reach": "server", "accepts_casts": true, "trusted": true
                    }
                }
            })
            .to_string(),
        )
        .unwrap();
        root.client_assistance(request, reply).await;
        assert_eq!(result.await.unwrap().unwrap_err().code, "remoteSession");
        assert!(!root.second_screen.has_attempts());

        for request in [
            crate::account::AccountRequest {
                kind: "configure".into(),
                server: address.clone(),
                ..Default::default()
            },
            crate::account::AccountRequest {
                kind: "sign_in".into(),
                username: "admin".into(),
                password: "example administrator password".into(),
                ..Default::default()
            },
            crate::account::AccountRequest {
                kind: "devices".into(),
                ..Default::default()
            },
        ] {
            let devices = request.kind == "devices";
            let (reply, result) = oneshot::channel();
            root.command(Command::Account(request, reply)).await;
            let result = result.await.unwrap().unwrap();
            if devices {
                assert!(!result.contains(&controller_id));
            }
        }
        let account = &root.account.as_ref().unwrap().1;
        let user_id = account.current_user().unwrap().id;
        let (reply, result) = oneshot::channel();
        root.account_call(
            crate::account::AccountRequest {
                kind: "claim_this_device".into(),
                user_id,
                ..Default::default()
            },
            reply,
        )
        .await;
        assert_eq!(result.await.unwrap().unwrap(), r#""service_unavailable""#);

        let peer = KubeDesk::builder()
            .data_dir(directory.path().join("peer"))
            .server(&address)
            .server_key(key)
            .listen("127.0.0.1:0".parse().unwrap())
            .build()
            .unwrap();
        let mut peer_host = peer
            .start_host(
                kd_sdk::HostOptions {
                    id: Some("example-host".into()),
                    pattern: true,
                    approval: Approval::Auto,
                    policy: kd_sdk::HostPolicy {
                        echo_chat: true,
                        ..Default::default()
                    },
                    ..Default::default()
                },
                true,
                12,
            )
            .await
            .unwrap()
            .0;
        let chat = kd_sdk::ConnectOptions {
            permissions: vec![kd_sdk::Permission::Chat],
            ..Default::default()
        };
        let mut outgoing = root
            .desk
            .as_ref()
            .unwrap()
            .connect("example-host", chat)
            .await
            .unwrap();
        outgoing.send_chat("hello").await.unwrap();
        assert_eq!(outgoing.recv_chat().await.unwrap(), "hello");
        outgoing.close().await.unwrap();
        let fingerprint = root.desk.as_ref().unwrap().fingerprint();
        let (client, states, mut calls, _updates, task) = fake_service(Snapshot {
            status: "online".into(),
            device_id: Some("service-device".into()),
            fingerprint: "service-fingerprint".into(),
            near_identity: Some(peer.core_node().near_service_identity()),
            ..Default::default()
        })
        .await;
        root.attach_service(client, states).await.unwrap();
        assert_eq!(root.desk.as_ref().unwrap().fingerprint(), fingerprint);
        assert!(root.casting.listener.is_none());
        assert!(calls.try_recv().is_err());
        assert!(
            root.desk
                .as_ref()
                .unwrap()
                .core_node()
                .is_own_near_id("service-device")
        );
        assert_eq!(
            root.info.as_ref().unwrap().device_id.as_deref(),
            Some("service-device")
        );
        task.abort();
        let (reply, result) = oneshot::channel();
        root.command(Command::Stop(reply)).await;
        result.await.unwrap().unwrap();
        peer_host.stop().await.unwrap();
        server.shutdown().await.unwrap();
    })
    .unwrap();
}

#[test]
fn allowlist_rejection_has_the_same_native_payload_in_app_and_service_modes() {
    kd_sdk::run(async {
        let directory = tempfile::tempdir().unwrap();
        let device = kd_core::Node::new(kd_core::NodeConfig {
            data_dir: Some(directory.path().join("host")),
            server: Some(String::new()),
            listen: "127.0.0.1:0".parse().unwrap(),
            ..Default::default()
        })
        .unwrap();
        let host = Rc::new(
            device
                .host(kd_core::HostConfig {
                    pattern: true,
                    ..Default::default()
                })
                .await
                .unwrap(),
        );
        host.set_host_security(kd_core::HostSecuritySettings {
            ip_allowlist: vec!["192.0.2.0/24".into()],
            ..Default::default()
        })
        .unwrap();
        let mut host_events = host.subscribe();
        let panel = kd_agent::control::Panel::start(
            &device,
            host.clone(),
            false,
            false,
            Rc::new(kd_agent::control::Deny),
        )
        .unwrap();
        let (service, app) = tokio::io::duplex(4096);
        tokio::task::spawn_local(panel.serve(service, || true));
        let (local, states) = Client::from_stream(app).await.unwrap();
        let mut bridge = Root::default();
        bridge.attach_service(local, states).await.unwrap();

        let viewer = KubeDesk::builder()
            .data_dir(directory.path().join("viewer"))
            .server("")
            .build()
            .unwrap();
        assert!(
            viewer
                .connect_direct(
                    device.local_addr().unwrap(),
                    None,
                    kd_sdk::ConnectOptions::default()
                )
                .await
                .is_err()
        );
        let rejection = tokio::time::timeout(Duration::from_secs(5), async {
            loop {
                if let event @ HostEvent::Rejected(_) = host_events.recv().await.unwrap() {
                    break event;
                }
            }
        })
        .await
        .unwrap();
        TEST_EVENTS.with(|events| events.borrow_mut().clear());
        bridge.host_event(Ok(rejection));
        let event = tokio::time::timeout(
            Duration::from_secs(5),
            bridge.service.as_mut().unwrap().events.recv(),
        )
        .await
        .unwrap()
        .unwrap();
        crate::service_host::ServiceHost::event(event);
        TEST_EVENTS.with(|events| {
            let events = events.borrow();
            assert_eq!(events.len(), 2);
            assert!(events.iter().all(|event| event.kind == "host_rejection"));
            assert_eq!(events[0].text, events[1].text);
            let payload: Value = serde_json::from_str(&events[0].text).unwrap();
            assert_eq!(payload["code"], "ip_not_allowed");
            assert_eq!(payload["source_address"], "127.0.0.1");
            assert!(payload["at_ms"].as_i64().unwrap() > 0);
            assert_eq!(payload.as_object().unwrap().len(), 3);
        });
        host.shutdown().await.unwrap();
    })
    .unwrap();
}

#[test]
fn proxy_reconfiguration_keeps_settings_lock_when_registration_fails() {
    kd_sdk::run(async {
        let directory = tempfile::tempdir().unwrap();
        let data = directory.path().join("core").to_string_lossy().into_owned();
        let mut root = Root::default();
        root.start(
            data.clone(),
            String::new(),
            None,
            ApprovalMode::AlwaysConfirm,
            6,
            vec!["view".into()],
            false,
            false,
            None,
        )
        .await
        .unwrap();
        let node = root.desk.as_ref().unwrap().core_node();
        node.set_settings_pin(Some("1234")).unwrap();
        let pin = Some(node.public_key().to_vec());
        let reserved = tokio::net::TcpSocket::new_v4().unwrap();
        reserved.bind("127.0.0.1:0".parse().unwrap()).unwrap();
        let address = format!("http://{}", reserved.local_addr().unwrap());
        let proxy = Some(address.parse::<kd_sdk::ProxyConfig>().unwrap());

        let denied = root
            .start(
                data.clone(),
                address.clone(),
                pin.clone(),
                ApprovalMode::AlwaysConfirm,
                6,
                vec!["view".into()],
                false,
                false,
                proxy.clone(),
            )
            .await
            .unwrap_err();
        assert_eq!(denied.code, "settings_locked");
        root.desk
            .as_ref()
            .unwrap()
            .core_node()
            .unlock_settings("1234")
            .unwrap();
        let info = root
            .start(
                data,
                address,
                pin,
                ApprovalMode::AlwaysConfirm,
                6,
                vec!["view".into()],
                false,
                false,
                proxy.clone(),
            )
            .await
            .unwrap();
        assert_eq!(info.status, "connecting");
        assert!(info.start_error.is_none());
        assert!(root.host.is_some());
        let desk = root.desk.as_ref().unwrap();
        assert_eq!(desk.proxy(), proxy.as_ref());
        desk.core_node().lock_settings();
        let request = assistance::request(r#"{"kind":"settings_check"}"#).unwrap();
        let (reply, result) = oneshot::channel();
        root.client_assistance(request, reply).await;
        assert_eq!(result.await.unwrap().unwrap_err().code, "settings_locked");
    })
    .unwrap();
}

#[test]
fn removed_service_request_emits_its_closed_event_and_cannot_be_approved() {
    kd_sdk::run(async {
        let (client, events, mut calls, _updates, fake) = fake_service(state()).await;
        let mut service = ServiceHost::new(client, events);
        TEST_EVENTS.with(|events| events.borrow_mut().clear());
        let initial = service.states.borrow_and_update().clone();
        service.apply(initial.clone()).unwrap();
        let id = TEST_EVENTS.with(|events| {
            let events = events.borrow();
            let incoming = events
                .iter()
                .find_map(|event| event.incoming.as_ref())
                .expect("published service request");
            assert!(incoming.first_contact);
            incoming.request_id
        });
        let mut withdrawn = initial;
        withdrawn.incoming.clear();
        service.apply(withdrawn).unwrap();
        TEST_EVENTS.with(|events| {
            assert!(
                events.borrow().iter().any(|event| {
                    event.kind == "incoming_closed" && event.text == id.to_string()
                })
            );
        });
        assert_eq!(
            service
                .approve(id, true, vec!["view".into()])
                .await
                .unwrap_err()
                .code,
            "timeout"
        );
        assert!(calls.try_recv().is_err());
        fake.abort();
    })
    .unwrap();
}

#[test]
fn service_fraud_warning_preference_is_writable_and_readable_from_the_bridge() {
    kd_sdk::run(async {
        use kd_agent::control::{Deny, Panel};
        use kd_core::{HostConfig, Node, NodeConfig};

        let directory = tempfile::tempdir().unwrap();
        let node = Node::new(NodeConfig {
            data_dir: Some(directory.path().into()),
            server: Some(String::new()),
            ..Default::default()
        })
        .unwrap();
        let host = Rc::new(
            node.host(HostConfig {
                pattern: true,
                ..Default::default()
            })
            .await
            .unwrap(),
        );
        let panel = Panel::start(&node, host.clone(), false, false, Rc::new(Deny)).unwrap();
        let (service, app) = tokio::io::duplex(4096);
        tokio::task::spawn_local(panel.serve(service, || true));
        let (client, states) = Client::from_stream(app).await.unwrap();
        let mut bridge = Root::default();
        bridge.attach_service(client, states).await.unwrap();

        let (reply, result) = oneshot::channel();
        bridge
            .client_assistance(
                assistance::request(
                    r#"{"kind":"host_security","host_security":{"fraudWarnings":false}}"#,
                )
                .unwrap(),
                reply,
            )
            .await;
        let value: Value = serde_json::from_str(&result.await.unwrap().unwrap()).unwrap();
        assert_eq!(value["hostSecurity"]["fraudWarnings"], false);
        assert!(!node.stored_host_security().fraud_warnings);

        let service = bridge.service.as_mut().unwrap();
        let snapshot = tokio::time::timeout(
            Duration::from_secs(5),
            service
                .states
                .wait_for(|state| !state.host_security.fraud_warnings),
        )
        .await
        .unwrap()
        .unwrap()
        .clone();
        service.apply(snapshot).unwrap();
        let (reply, result) = oneshot::channel();
        bridge
            .client_assistance(
                assistance::request(r#"{"kind":"settings_state"}"#).unwrap(),
                reply,
            )
            .await;
        let value: Value = serde_json::from_str(&result.await.unwrap().unwrap()).unwrap();
        assert_eq!(value["hostSecurity"]["fraudWarnings"], false);
        host.shutdown().await.unwrap();
    })
    .unwrap();
}

#[test]
fn legacy_service_does_not_receive_an_unsupported_fraud_warning_update() {
    kd_sdk::run(async {
        let snapshot = Snapshot {
            host_security_supported: true,
            ..Default::default()
        };
        let (client, states, mut calls, _updates, fake) = fake_service(snapshot).await;
        let mut bridge = Root::default();
        bridge.attach_service(client, states).await.unwrap();

        let (reply, result) = oneshot::channel();
        bridge
            .client_assistance(
                assistance::request(
                    r#"{"kind":"host_security","host_security":{"fraudWarnings":false}}"#,
                )
                .unwrap(),
                reply,
            )
            .await;
        assert_eq!(result.await.unwrap().unwrap_err().code, "unsupported");
        assert!(calls.try_recv().is_err());

        let (reply, result) = oneshot::channel();
        bridge
            .client_assistance(
                assistance::request(
                    r#"{"kind":"host_security","host_security":{"idleDisconnectMinutes":4}}"#,
                )
                .unwrap(),
                reply,
            )
            .await;
        result.await.unwrap().unwrap();
        let command = calls.recv().await.unwrap();
        assert_eq!(command["kind"], "HostSecurity");
        assert_eq!(command["settings"]["idleDisconnectMinutes"], 4);
        assert!(command["settings"].get("fraudWarnings").is_none());
        fake.abort();
    })
    .unwrap();
}

#[test]
fn service_commands_preserve_the_controller_and_restore_local_hosting() {
    kd_sdk::run(async {
        TEST_EVENTS.with(|events| events.borrow_mut().clear());
        let directory = tempfile::tempdir().unwrap();
        let mut root = Root::default();
        root.start(
            directory.path().join("app/core").to_string_lossy().into(),
            String::new(),
            None,
            ApprovalMode::AlwaysConfirm,
            6,
            vec!["view".into(), "input".into()],
            false,
            false,
            None,
        )
        .await
        .unwrap();
        let own_key = root.desk.as_ref().unwrap().public_key();
        let own_fingerprint = root.desk.as_ref().unwrap().fingerprint();
        if cfg!(windows) {
            root.wait_for_windows_service(WindowsServiceAccess::Starting)
                .await
                .unwrap();
            let controller = root.desk.as_ref().unwrap();
            assert_eq!(
                controller.data_dir(),
                root.service_directory.join("controller")
            );
            assert_ne!(controller.public_key(), own_key);
        }
        let controller_key = root.desk.as_ref().unwrap().public_key();
        let peer = KubeDesk::builder()
            .data_dir(directory.path().join("peer"))
            .server("")
            .listen("127.0.0.1:0".parse().unwrap())
            .build()
            .unwrap();
        let mut peer_host = peer
            .host(kd_sdk::HostOptions {
                approval: kd_sdk::Approval::Auto,
                pattern: true,
                ..Default::default()
            })
            .await
            .unwrap();
        let mut outgoing = root
            .desk
            .as_ref()
            .unwrap()
            .connect_direct(
                peer.local_addr().unwrap(),
                None,
                kd_sdk::ConnectOptions::default(),
            )
            .await
            .unwrap();
        assert!(outgoing.next_frame().await.is_some());
        let (client, events, mut calls, states, fake) = fake_service(state()).await;
        root.attach_service(client, events).await.unwrap();
        assert!(root.host.is_none());
        let (reply, received) = oneshot::channel();
        root.client_assistance(
            assistance::request(
                r#"{"kind":"guest_create","permissions":["view"],"ttl_seconds":60}"#,
            )
            .unwrap(),
            reply,
        )
        .await;
        assert_eq!(received.await.unwrap().unwrap_err().code, "unsupported");
        assert!(calls.try_recv().is_err());
        let chat = || {
            assistance::request(r#"{"kind":"host_group_chat_send","text":"from local"}"#).unwrap()
        };
        let (reply, received) = oneshot::channel();
        root.client_assistance(chat(), reply).await;
        assert_eq!(received.await.unwrap().unwrap_err().code, "unsupported");
        assert!(calls.try_recv().is_err());
        root.service
            .as_mut()
            .unwrap()
            .apply(Snapshot {
                group_chat_supported: true,
                ..state()
            })
            .unwrap();
        let (reply, received) = oneshot::channel();
        root.client_assistance(chat(), reply).await;
        received.await.unwrap().unwrap();
        assert_eq!(
            calls.recv().await.unwrap(),
            json!({"kind":"GroupChat","text":"from local"})
        );
        assert_eq!(
            root.info.as_ref().unwrap().device_id.as_deref(),
            Some("service-device")
        );
        assert_eq!(
            root.info.as_ref().unwrap().one_time_password,
            "service-once"
        );
        assert_eq!(root.desk.as_ref().unwrap().public_key(), controller_key);
        assert!(outgoing.next_frame().await.is_some());
        let (request, confirmation) = TEST_EVENTS.with(|events| {
            let events = events.borrow();
            (
                events
                    .iter()
                    .rev()
                    .find_map(|event| event.incoming.as_ref())
                    .unwrap()
                    .request_id,
                serde_json::from_str::<Value>(
                    &events
                        .iter()
                        .rev()
                        .find(|event| event.kind == "agent_confirmation")
                        .unwrap()
                        .text,
                )
                .unwrap()["id"]
                    .as_str()
                    .unwrap()
                    .to_owned(),
            )
        });
        let (reply, received) = oneshot::channel();
        root.command(Command::Refresh(reply)).await;
        assert_eq!(received.await.unwrap().unwrap(), "service-next");
        assert_eq!(calls.recv().await.unwrap()["kind"], "RefreshPassword");
        let (reply, received) = oneshot::channel();
        root.command(Command::Password(None, reply)).await;
        received.await.unwrap().unwrap();
        assert_eq!(
            calls.recv().await.unwrap(),
            json!({"kind":"SetPassword","password":null})
        );
        let (reply, received) = oneshot::channel();
        root.command(Command::Approve(
            request,
            true,
            vec!["view".into(), "input".into()],
            reply,
        ))
        .await;
        received.await.unwrap().unwrap();
        let approve = calls.recv().await.unwrap();
        assert_eq!(approve["id"], "approval-one");
        let mut expected = vec![
            kd_sdk::Permission::View as i32,
            kd_sdk::Permission::Chat as i32,
            kd_sdk::Permission::Input as i32,
        ];
        // Linux has no privacy screen to grant.
        if !cfg!(target_os = "linux") {
            expected.push(kd_sdk::Permission::Privacy as i32);
        }
        assert_eq!(approve["permissions"], json!(expected));
        for payload in [
            json!({"kind":"host_permissions","session_id":"host-session","permissions":["view"]}),
            json!({"kind":"agent_answer","id":confirmation,"allow":false}),
            json!({"kind":"agent_enabled","enabled":false}),
            json!({"kind":"lan_discovery","enabled":true}),
        ] {
            let (reply, received) = oneshot::channel();
            root.client_assistance(assistance::request(&payload.to_string()).unwrap(), reply)
                .await;
            received.await.unwrap().unwrap();
            calls.recv().await.unwrap();
        }
        for (kind, expected) in [
            ("host_annotation_clear", "AnnotationClear"),
            ("host_annotation_close", "AnnotationClose"),
        ] {
            let (reply, received) = oneshot::channel();
            root.client_assistance(
                assistance::request(&json!({"kind":kind}).to_string()).unwrap(),
                reply,
            )
            .await;
            received.await.unwrap().unwrap();
            assert_eq!(calls.recv().await.unwrap()["kind"], expected);
        }
        let (reply, received) = oneshot::channel();
        root.command(Command::DisconnectHost("host-session".into(), reply))
            .await;
        received.await.unwrap().unwrap();
        assert_eq!(
            calls.recv().await.unwrap(),
            json!({"kind":"Disconnect","session_id":"host-session"})
        );
        root.service.as_mut().unwrap().apply(state()).unwrap();
        assert_eq!(
            TEST_EVENTS.with(|events| events
                .borrow()
                .iter()
                .filter(|event| event.kind == "agent_confirmation")
                .count()),
            1
        );
        let mut updated = state();
        updated.confirmations.clear();
        updated.incoming.clear();
        states.send_replace(updated);
        let service = root.service.as_mut().unwrap();
        service.states.changed().await.unwrap();
        let snapshot = service.states.borrow_and_update().clone();
        service.apply(snapshot).unwrap();
        fake.abort();
        root.service_lost().await;
        assert!(root.service.is_none());
        assert!(root.host.is_some());
        assert_eq!(root.info.as_ref().unwrap().fingerprint, own_fingerprint);
        assert_eq!(root.desk.as_ref().unwrap().public_key(), own_key);
        assert!(outgoing.next_frame().await.is_some());
        let (reply, received) = oneshot::channel();
        root.command(Command::Approve(request, true, vec!["view".into()], reply))
            .await;
        assert_eq!(received.await.unwrap().unwrap_err().code, "timeout");
        outgoing.close().await.unwrap();
        peer_host.stop().await.unwrap();
        let (reply, received) = oneshot::channel();
        root.command(Command::Stop(reply)).await;
        received.await.unwrap().unwrap();
    })
    .unwrap();
}

#[test]
fn service_agent_consent_and_dynamic_opt_in_use_the_real_core() {
    kd_sdk::run(async {
        let _ = rustls::crypto::ring::default_provider().install_default();
        let directory = tempfile::tempdir().unwrap();
        let config = kd_server::Config { data_dir: directory.path().join("server"), http_listen: "127.0.0.1:0".parse().unwrap(), quic_listen: Some("127.0.0.1:0".parse().unwrap()), public_url: "http://127.0.0.1:0".into(), ..Default::default() };
        kd_server::create_admin(&config, "admin".into(), "example administrator password".into()).await.unwrap();
        let server = kd_server::start(config).await.unwrap();
        let address = format!("http://{}", server.http_addr);
        let http = reqwest::Client::new();
        let login: Value = http.post(format!("{address}/api/v1/auth/login")).json(&json!({"username":"admin","password":"example administrator password"})).send().await.unwrap().error_for_status().unwrap().json().await.unwrap();
        let admin = login["access_token"].as_str().unwrap();
        let policy_url = format!("{address}/api/v1/policies/global");
        let mut policy: Value = http.get(&policy_url).bearer_auth(admin).send().await.unwrap().error_for_status().unwrap().json().await.unwrap();
        policy["permissions"]["agent"] = true.into();
        http.put(&policy_url).bearer_auth(admin).json(&policy).send().await.unwrap().error_for_status().unwrap();
        tokio::time::timeout(Duration::from_secs(60), async {
            let node = kd_core::Node::new(kd_core::NodeConfig { data_dir: Some(directory.path().join("service")), server: Some(address.clone()), listen: "127.0.0.1:0".parse().unwrap(), ..Default::default() }).unwrap();
            let host = Rc::new(node.host(kd_core::HostConfig { id: Some("panel-agent".into()), approval: kd_core::Approval::Auto, pattern: true, one_time: true, agent_control: true, ..Default::default() }).await.unwrap());
            let panel = kd_agent::control::Panel::start(&node, host.clone(), false, false, Rc::new(kd_agent::control::Deny)).unwrap();
            let (service, app) = tokio::io::duplex(4096);
            tokio::task::spawn_local(panel.serve(service, || true));
            let (local, states) = Client::from_stream(app).await.unwrap();
            let mut bridge = Root::default();
            bridge.attach_service(local, states).await.unwrap();
            let token: Value = http.post(format!("{address}/api/v1/agent-tokens")).bearer_auth(admin).json(&json!({"name":"Example local panel","scopes":["devices:read","sessions:create"],"device_ids":["panel-agent"]})).send().await.unwrap().error_for_status().unwrap().json().await.unwrap();
            let viewer = KubeDesk::builder().data_dir(directory.path().join("controller")).server(&address).listen("127.0.0.1:0".parse().unwrap()).build().unwrap();
            let controller = kd_sdk::AgentClient::new(viewer, &address, token["token"].as_str().unwrap().into()).unwrap();
            let password = bridge.service.as_ref().unwrap().call(kd_agent::control_protocol::Command::RefreshPassword).await.unwrap().as_str().unwrap().to_owned();
            assert!(controller.connect("panel-agent", Some(password)).await.is_err());
            let (reply, received) = oneshot::channel();
            bridge.client_assistance(assistance::request(r#"{"kind":"agent_enabled","enabled":true}"#).unwrap(), reply).await;
            received.await.unwrap().unwrap();
            let password = bridge.service.as_ref().unwrap().call(kd_agent::control_protocol::Command::RefreshPassword).await.unwrap().as_str().unwrap().to_owned();
            let mut session = controller.connect("panel-agent", Some(password)).await.unwrap();
            for allow in [false, true] {
                TEST_EVENTS.with(|events| events.borrow_mut().clear());
                let argv = if cfg!(windows) { vec!["cmd", "/C", "echo panel-approved"] } else { vec!["sh", "-c", "printf panel-approved"] };
                let call = session.agent_call("exec", json!({"argv":argv}));
                tokio::pin!(call);
                let mut answered = false;
                let result = loop {
                    tokio::select! {
                        result = &mut call => break result.unwrap(),
                        changed = bridge.service.as_mut().unwrap().states.changed() => {
                            changed.unwrap();
                            let service = bridge.service.as_mut().unwrap();
                            let snapshot = service.states.borrow_and_update().clone();
                            service.apply(snapshot).unwrap();
                            let id = TEST_EVENTS.with(|events| events.borrow().iter().rev().find(|event| event.kind == "agent_confirmation").map(|event| serde_json::from_str::<Value>(&event.text).unwrap()["id"].as_str().unwrap().to_owned()));
                            if !answered && let Some(id) = id {
                                let (reply, received) = oneshot::channel();
                                bridge.client_assistance(assistance::request(&json!({"kind":"agent_answer","id":id,"allow":allow}).to_string()).unwrap(), reply).await;
                                received.await.unwrap().unwrap();
                                let (reply, received) = oneshot::channel();
                                bridge.client_assistance(assistance::request(&json!({"kind":"agent_answer","id":id,"allow":true}).to_string()).unwrap(), reply).await;
                                assert_eq!(received.await.unwrap().unwrap_err().code, "timeout");
                                answered = true;
                            }
                        }
                    }
                };
                assert!(answered);
                assert_eq!(result.status, if allow { kd_sdk::AgentStatus::Ok } else { kd_sdk::AgentStatus::Denied });
                if allow { assert_eq!(result.result["stdout"].as_str().unwrap().trim(), "panel-approved"); }
            }
            for enabled in [false, true] {
                let (reply, received) = oneshot::channel();
                bridge.client_assistance(assistance::request(&json!({"kind":"agent_enabled","enabled":enabled}).to_string()).unwrap(), reply).await;
                received.await.unwrap().unwrap();
            }
            tokio::time::timeout(Duration::from_secs(5), session.wait_closed()).await.unwrap();
            assert!(bridge.host.is_none());
            session.close().await.unwrap();
            bridge.service = None;
            host.shutdown().await.unwrap();
        }).await.unwrap();
        server.shutdown().await.unwrap();
    }).unwrap();
}

#[test]
fn failed_fallback_registration_cannot_leave_a_service_identity_online() {
    kd_sdk::run(async {
        let directory = tempfile::tempdir().unwrap();
        let reserved = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let address = format!("http://{}", reserved.local_addr().unwrap());
        drop(reserved);
        let desk = KubeDesk::builder()
            .data_dir(directory.path())
            .server(&address)
            .build()
            .unwrap();
        let fingerprint = desk.fingerprint();
        let mut root = Root {
            desk: Some(desk),
            app_directory: directory.path().to_path_buf(),
            service_directory: directory.path().join("service"),
            app_server: address,
            otp_length: 6,
            host_permissions: vec![kd_sdk::Permission::View],
            info: Some(ClientInfo {
                device_id: Some("service-device".into()),
                fingerprint: "service-fingerprint".into(),
                status: "online".into(),
                one_time_password: "service-once".into(),
                has_fixed_password: true,
                start_error: None,
                retry_at_ms: None,
                retry_reason: None,
            }),
            ..Default::default()
        };
        root.service_lost().await;
        let info = root.info.as_ref().unwrap();
        assert_eq!(info.fingerprint, fingerprint);
        assert_eq!(info.status, "connecting");
        assert_ne!(info.one_time_password, "service-once");
        assert!(root.host.is_some());
    })
    .unwrap();
}
