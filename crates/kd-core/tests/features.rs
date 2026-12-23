#[path = "../../kd-session/tests/support/clipboard.rs"]
mod clipboard;
use axum::{
    Router,
    body::{Body, to_bytes},
    extract::ConnectInfo,
    http::Request,
};
use clipboard::FakeClipboard;
use kd_core::{
    Approval, ApprovalMode, ConnectConfig, ConnectionPath, HostConfig, HostEvent, HostPolicy, Node,
    NodeConfig, Permission as P,
};
use kd_testkit::terminal::terminal_lines;
use serde_json::{Value, json};
use std::{
    sync::{Arc, atomic::Ordering},
    time::Duration,
};
use tokio::{
    io::{AsyncReadExt, AsyncWriteExt},
    task::LocalSet,
    time::Instant,
};
use tower::ServiceExt;

async fn call(
    router: &Router,
    method: &str,
    path: &str,
    token: &str,
    body: Option<Value>,
) -> (u16, Value) {
    let mut request = Request::builder()
        .method(method)
        .uri(format!("/api/v1{path}"));
    if !token.is_empty() {
        request = request.header("Authorization", format!("Bearer {token}"));
    }
    let mut request = request
        .header("Content-Type", "application/json")
        .body(body.map_or_else(Body::empty, |v| Body::from(v.to_string())))
        .unwrap();
    request.extensions_mut().insert(ConnectInfo(
        "127.0.0.1:12345".parse::<std::net::SocketAddr>().unwrap(),
    ));
    let response = router.clone().oneshot(request).await.unwrap();
    let status = response.status().as_u16();
    let bytes = to_bytes(response.into_body(), 2 * 1024 * 1024)
        .await
        .unwrap();
    (
        status,
        if bytes.is_empty() {
            Value::Null
        } else {
            serde_json::from_slice(&bytes).unwrap()
        },
    )
}
fn node(root: &std::path::Path, name: &str, address: &str) -> Arc<Node> {
    Node::new(NodeConfig {
        data_dir: Some(root.join(name)),
        server: Some(address.into()),
        listen: "127.0.0.1:0".parse().unwrap(),
        ..Default::default()
    })
    .unwrap()
}
const POLICY_WAIT: Duration = Duration::from_secs(15);

async fn until(mut predicate: impl FnMut() -> bool) {
    tokio::time::timeout(POLICY_WAIT, async {
        while !predicate() {
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
    })
    .await
    .unwrap();
}
async fn fixture(root: &std::path::Path) -> (kd_server::RunningServer, Router, String, String) {
    let config = kd_server::Config {
        data_dir: root.join("server"),
        http_listen: "127.0.0.1:0".parse().unwrap(),
        quic_listen: Some("127.0.0.1:0".parse().unwrap()),
        public_url: "http://127.0.0.1:0".into(),
        ..Default::default()
    };
    kd_server::create_admin(&config, "admin".into(), "admin-test-password".into())
        .await
        .unwrap();
    let server = kd_server::start(config).await.unwrap();
    let router = server.router();
    let (status, login) = call(
        &router,
        "POST",
        "/auth/login",
        "",
        Some(json!({"username":"admin","password":"admin-test-password"})),
    )
    .await;
    assert_eq!(status, 200);
    let token = login["access_token"].as_str().unwrap().to_owned();
    let address = format!("http://{}", server.http_addr);
    (server, router, token, address)
}

#[tokio::test]
async fn required_server_approval_overrides_verified_fixed_password() {
    LocalSet::new()
        .run_until(async {
            let root = tempfile::tempdir().unwrap();
            let (server, router, token, address) = fixture(root.path()).await;
            let (_, mut policy) = call(&router, "GET", "/policies/global", &token, None).await;
            policy["require_approval"] = json!(true);
            policy["fraud_warnings"] = json!(false);
            assert_eq!(
                call(
                    &router,
                    "PUT",
                    "/policies/global",
                    &token,
                    Some(policy.clone())
                )
                .await
                .0,
                200
            );
            let device = node(root.path(), "host", &address);
            let viewer = node(root.path(), "viewer", &address);
            let fixed = "example fixed password";
            for mode in [
                ApprovalMode::FixedPasswordDirect,
                ApprovalMode::PasswordDirect,
            ] {
                let mut host = device
                    .host(HostConfig {
                        pattern: true,
                        password: Some(fixed.into()),
                        approval: Approval::Mode(mode),
                        ..Default::default()
                    })
                    .await
                    .unwrap();
                let id = host.id().unwrap().to_owned();
                assert!(host.host_security().managed.contains("approvalMode"));
                assert!(matches!(
                    host.set_approval_mode(ApprovalMode::AlwaysConfirm),
                    Err(kd_core::Error::Settings {
                        code: "managed",
                        ..
                    })
                ));
                host.set_approval_mode(mode).unwrap();
                let connect = viewer.connect(
                    &id,
                    ConnectConfig {
                        password: Some(fixed.into()),
                        permissions: vec![P::View],
                        ..Default::default()
                    },
                );
                tokio::pin!(connect);
                let mut prompted = false;
                tokio::time::timeout(Duration::from_secs(15), async {
                    loop {
                        tokio::select! {
                            result = &mut connect => {
                                assert!(prompted, "{mode:?} bypassed server policy");
                                assert!(result.is_err());
                                break;
                            }
                            event = host.next_event() => {
                                if let HostEvent::ConnectionRequest(request) = event.unwrap() {
                                    assert!(!request.first_contact);
                                    prompted = host.approve(request.request_id, false);
                                }
                            }
                        }
                    }
                })
                .await
                .unwrap();
                if mode == ApprovalMode::PasswordDirect {
                    policy["require_approval"] = json!(false);
                    assert_eq!(
                        call(
                            &router,
                            "PUT",
                            "/policies/global",
                            &token,
                            Some(policy.clone())
                        )
                        .await
                        .0,
                        200
                    );
                    tokio::time::timeout(Duration::from_secs(5), async {
                        loop {
                            if let HostEvent::SecurityChanged(settings) =
                                host.next_event().await.unwrap()
                            {
                                assert!(!settings.managed.contains("approvalMode"));
                                break;
                            }
                        }
                    })
                    .await
                    .unwrap();
                    host.set_approval_mode(ApprovalMode::AlwaysConfirm).unwrap();
                }
                host.stop().await.unwrap();
            }
            server.shutdown().await.unwrap();
        })
        .await;
}

#[tokio::test]
async fn either_fraud_warning_switch_leaves_the_selected_approval_mode_in_control() {
    LocalSet::new()
        .run_until(async {
            let root = tempfile::tempdir().unwrap();
            let (server, router, token, address) = fixture(root.path()).await;
            let device = node(root.path(), "host", &address);
            let fixed = "example fixed password";
            let mut host = device
                .host(HostConfig {
                    pattern: true,
                    password: Some(fixed.into()),
                    approval: Approval::Mode(ApprovalMode::FixedPasswordDirect),
                    ..Default::default()
                })
                .await
                .unwrap();
            let id = host.id().unwrap().to_owned();
            host.set_host_security(kd_core::HostSecuritySettings {
                fraud_warnings: false,
                ..host.host_security()
            })
            .unwrap();
            for local_enabled in [false, true] {
                if local_enabled {
                    host.set_host_security(kd_core::HostSecuritySettings {
                        fraud_warnings: true,
                        ..host.host_security()
                    })
                    .unwrap();
                    let mut events = host.subscribe();
                    let (_, mut policy) = call(&router, "GET", "/policies/global", &token, None).await;
                    policy["fraud_warnings"] = json!(false);
                    assert_eq!(call(&router, "PUT", "/policies/global", &token, Some(policy)).await.0, 200);
                    tokio::time::timeout(Duration::from_secs(5), async {
                        while !matches!(events.recv().await.unwrap(), HostEvent::SecurityChanged(_)) {}
                    })
                    .await
                    .unwrap();
                }
                for (mode, expected) in [
                    (ApprovalMode::FixedPasswordDirect, None),
                    (ApprovalMode::AlwaysConfirm, Some(false)),
                ] {
                    host.set_approval_mode(mode).unwrap();
                    let viewer = node(root.path(), &format!("viewer-{local_enabled}-{mode:?}"), &address);
                    let connect = viewer.connect(
                        &id,
                        ConnectConfig {
                            password: Some(fixed.into()),
                            permissions: vec![P::Chat],
                            ..Default::default()
                        },
                    );
                    tokio::pin!(connect);
                    let mut first_contact = None;
                    let mut session = tokio::time::timeout(Duration::from_secs(10), async {
                        loop {
                            tokio::select! {
                                result = &mut connect => break result.unwrap(),
                                event = host.next_event() => {
                                    if let HostEvent::ConnectionRequest(request) = event.unwrap() {
                                        assert!(request.peer.first_use);
                                        assert!(first_contact.replace(request.first_contact).is_none());
                                        assert!(host.approve(request.request_id, true));
                                    }
                                }
                            }
                        }
                    })
                    .await
                    .unwrap();
                    assert_eq!(first_contact, expected);
                    session.close().await.unwrap();
                }
            }
            host.stop().await.unwrap();
            server.shutdown().await.unwrap();
        })
        .await;
}

#[tokio::test]
async fn fraud_warning_policy_manages_the_effective_switch_without_changing_local_preferences() {
    LocalSet::new()
        .run_until(async {
            let root = tempfile::tempdir().unwrap();
            let (server, router, token, address) = fixture(root.path()).await;
            let device = node(root.path(), "host", &address);
            let mut host = device
                .host(HostConfig {
                    pattern: true,
                    ..Default::default()
                })
                .await
                .unwrap();
            let (_, mut policy) = call(&router, "GET", "/policies/global", &token, None).await;
            let mut events = host.subscribe();

            for local_preference in [true, false] {
                host.set_host_security(kd_core::HostSecuritySettings {
                    fraud_warnings: local_preference,
                    ..host.host_security()
                })
                .unwrap();

                for policy_enabled in [false, true] {
                    policy["fraud_warnings"] = json!(policy_enabled);
                    assert_eq!(
                        call(&router, "PUT", "/policies/global", &token, Some(policy.clone()))
                            .await
                            .0,
                        200
                    );
                    let applied = tokio::time::timeout(Duration::from_secs(5), async {
                        loop {
                            if let HostEvent::SecurityChanged(settings) = events.recv().await.unwrap()
                                && settings.managed.contains("fraudWarnings") != policy_enabled
                            {
                                break settings;
                            }
                        }
                    })
                    .await
                    .unwrap();
                    assert_eq!(applied.fraud_warnings, policy_enabled && local_preference);
                    assert_eq!(applied, host.host_security());
                    if !policy_enabled {
                        assert!(matches!(
                            host.set_host_security(kd_core::HostSecuritySettings {
                                fraud_warnings: true,
                                ..applied.clone()
                            }),
                            Err(kd_core::Error::Settings { code: "managed", message }) if message == "fraudWarnings"
                        ));
                        host.set_host_security(kd_core::HostSecuritySettings {
                            idle_disconnect_minutes: 3,
                            ..applied
                        })
                        .unwrap();
                        assert_eq!(host.host_security().idle_disconnect_minutes, 3);
                    }
                    assert_eq!(device.stored_host_security().fraud_warnings, local_preference);
                    assert!(!device.stored_host_security().managed.contains("fraudWarnings"));
                }
            }
            host.stop().await.unwrap();
            server.shutdown().await.unwrap();
        })
        .await;
}

#[tokio::test]
async fn renaming_preserves_registration_and_updates_the_server() {
    LocalSet::new()
        .run_until(async {
            let root = tempfile::tempdir().unwrap();
            let (server, router, token, address) = fixture(root.path()).await;
            let device = node(root.path(), "host", &address);
            let mut host = device
                .host(HostConfig {
                    pattern: true,
                    ..Default::default()
                })
                .await
                .unwrap();
            let id = host.id().unwrap().to_owned();
            let path = format!("/devices/{id}");
            assert_eq!(
                host.set_device_name("  Renamed device  ").await.unwrap(),
                "Renamed device"
            );
            assert_eq!(device.registered_id().as_deref(), Some(id.as_str()));
            let (_, stored) = call(&router, "GET", &path, &token, None).await;
            assert_eq!(stored["name"], "Renamed device");
            assert_eq!(stored["online"], true);
            host.stop().await.unwrap();
            drop(host);
            drop(device);
            let reopened = node(root.path(), "host", &address);
            assert_eq!(reopened.name(), "Renamed device");
            server.shutdown().await.unwrap();
        })
        .await;
}

#[test]
fn server_inactivity_policy_is_enforced_and_intersects_live_host_preferences() {
    let root = tempfile::tempdir().unwrap();
    // Server maintenance and SQLx acquisition use real time while session timers advance.
    let server_runtime = tokio::runtime::Builder::new_multi_thread()
        .worker_threads(1)
        .enable_all()
        .build()
        .unwrap();
    let session_runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap();
    let (server, router, token, address) = server_runtime.block_on(fixture(root.path()));
    for (index, (local, server_minutes, effective)) in
        [(0, 1, 1), (3, 2, 2), (1, 2, 1)].into_iter().enumerate()
    {
        server_runtime.block_on(async {
            let (status, mut policy) = call(&router, "GET", "/policies/global", &token, None).await;
            assert_eq!(status, 200);
            policy["idle_disconnect_minutes"] = json!(server_minutes);
            assert_eq!(
                call(&router, "PUT", "/policies/global", &token, Some(policy))
                    .await
                    .0,
                200
            );
        });
        LocalSet::new().block_on(&session_runtime, async {
            let device = node(root.path(), &format!("host-{index}"), &address);
            let controller = node(root.path(), &format!("controller-{index}"), &address);
            let mut host = device
                .host(HostConfig {
                    pattern: true,
                    approval: Approval::Auto,
                    policy: HostPolicy {
                        permissions: vec![P::Chat],
                        ..Default::default()
                    },
                    ..Default::default()
                })
                .await
                .unwrap();
            host.set_host_security(kd_core::HostSecuritySettings {
                idle_disconnect_minutes: local,
                ..Default::default()
            })
            .unwrap();
            assert_eq!(
                host.host_security().server_idle_disconnect_minutes,
                server_minutes
            );
            let mut events = host.subscribe();
            let remote = controller
                .connect_direct(
                    device.local_addr().unwrap(),
                    None,
                    ConnectConfig {
                        path: ConnectionPath::DirectOnly,
                        permissions: vec![P::Chat],
                        ..Default::default()
                    },
                )
                .await
                .unwrap();
            let activity = "start idle interval";
            let activity_start = Instant::now();
            tokio::time::timeout(POLICY_WAIT, async {
                remote.send_chat(activity).await.unwrap();
                loop {
                    if let HostEvent::Chat { session_id, text } = events.recv().await.unwrap() {
                        assert_eq!(session_id, remote.session_id());
                        assert_eq!(text, activity);
                        break;
                    }
                }
            })
            .await
            .expect("host did not receive the controller activity");

            let idle_limit = Duration::from_secs(effective * 60);
            let margin = Duration::from_secs(5);
            tokio::time::pause();
            let latest_idle_deadline = Instant::now() + idle_limit;
            tokio::time::sleep_until(activity_start + idle_limit - margin).await;
            assert_eq!(remote.close_reason(), None, "closed before {idle_limit:?}");
            // The QUIC driver runs on another runtime. Wake the idle timer
            // in one jump and let the close exchange run on real time.
            tokio::time::advance(latest_idle_deadline - Instant::now()).await;
            tokio::time::resume();
            tokio::time::timeout(margin, async {
                let end = remote.wait_closed().await;
                assert_eq!(remote.close_reason(), Some("idle_timeout"), "{end}");
                loop {
                    if let HostEvent::SessionEnded {
                        session_id,
                        reason_code,
                        ..
                    } = events.recv().await.unwrap()
                    {
                        assert_eq!(session_id, remote.session_id());
                        assert_eq!(reason_code, "idle_timeout");
                        break;
                    }
                }
            })
            .await
            .expect("host and controller did not report the idle disconnect");
            host.stop().await.unwrap();
        });
    }
    server_runtime.block_on(server.shutdown()).unwrap();
}

#[tokio::test]
async fn the_device_owner_can_disconnect_others_without_the_fixed_password() {
    LocalSet::new()
        .run_until(async {
            let root = tempfile::tempdir().unwrap();
            let (server, router, token, address) = fixture(root.path()).await;
            let (_, account) = call(&router, "GET", "/auth/me", &token, None).await;
            let device = node(root.path(), "host", &address);
            let mut host = device
                .host(HostConfig {
                    id: Some("owned-device".into()),
                    approval: Approval::Auto,
                    pattern: true,
                    ..Default::default()
                })
                .await
                .unwrap();
            let viewer = node(root.path(), "viewer", &address);
            let mut previous: Option<kd_core::RemoteSession> = None;
            // A session that continues the previous one goes by who owns the device now.
            for (owned, continues) in [(false, false), (true, true), (true, false), (false, true)] {
                let (_, devices) = call(&router, "GET", "/devices", &token, None).await;
                let devices = devices["items"].as_array().unwrap();
                assert_eq!(
                    devices.len(),
                    if previous.is_some() { 2 } else { 1 },
                    "{devices:?}"
                );
                for device in devices {
                    let owner = if owned {
                        account["id"].clone()
                    } else {
                        json!(null)
                    };
                    let (status, body) = call(
                        &router,
                        "PATCH",
                        &format!("/devices/{}", device["id"].as_str().unwrap()),
                        &token,
                        Some(json!({"owner_id":owner})),
                    )
                    .await;
                    assert_eq!(status, 200, "{body}");
                }
                let config = ConnectConfig {
                    path: ConnectionPath::DirectOnly,
                    permissions: vec![P::View, P::Input],
                    ..Default::default()
                };
                let session = match &previous {
                    Some(previous) if continues => {
                        Box::pin(viewer.connect_unattended("owned-device", previous, config)).await
                    }
                    _ => viewer.connect("owned-device", config).await,
                }
                .unwrap();
                let mut presence = session.collaboration().unwrap().changes();
                let mut state = presence.latest();
                while state.self_id.is_none() {
                    state = presence.changed().await.unwrap();
                }
                assert_eq!(state.can_disconnect, Some(owned));
                previous = Some(session);
            }
            previous.unwrap().close().await.unwrap();
            host.stop().await.unwrap();
            server.shutdown().await.unwrap();
        })
        .await;
}

#[tokio::test]
async fn server_policy_revokes_live_clipboard_and_termination_uses_session_id() {
    LocalSet::new()
        .run_until(async {
            let root = tempfile::tempdir().unwrap();
            let (server, router, token, address) = fixture(root.path()).await;
            let host_node = node(root.path(), "host", &address);
            let host_clip: Arc<FakeClipboard> = Arc::default();
            let viewer_clip: Arc<FakeClipboard> = Arc::default();
            let mut host = host_node
                .host(HostConfig {
                    id: Some("device-events".into()),
                    approval: Approval::Auto,
                    pattern: true,
                    clipboard: Some(host_clip.clone()),
                    ..Default::default()
                })
                .await
                .unwrap();
            let viewer = node(root.path(), "viewer", &address);
            let options = || ConnectConfig {
                path: ConnectionPath::DirectOnly,
                clipboard: Some(viewer_clip.clone()),
                permissions: vec![P::ClipboardRead, P::ClipboardWrite, P::Chat],
                ..Default::default()
            };
            let mut operator = options();
            operator.permissions.extend([P::View, P::Input]);
            let mut host_events = host.subscribe();
            let mut first = viewer.connect("device-events", operator).await.unwrap();
            let collaboration = first.collaboration().unwrap();
            let mut presence = collaboration.changes();
            collaboration.request_control().await.unwrap();
            tokio::select! {
                _ = until(|| {
                    let state = presence.latest();
                    state.self_id.is_some() && state.self_id == state.holder_id
                }) => {},
                end = first.wait_closed() => panic!("operator session closed before taking control: {end}"),
            }
            let clipboard = first.features();
            if let Err(error) = clipboard.set_clipboard_enabled(true).await {
                let viewer_end = tokio::time::timeout(Duration::from_secs(3), first.wait_closed())
                    .await
                    .ok();
                let mut host_errors = Vec::new();
                while let Ok(event) = host_events.try_recv() {
                    match event {
                        HostEvent::SessionEnded { session_id, reason, .. }
                            if session_id == first.session_id() => host_errors.push(reason),
                        HostEvent::Error(error) => host_errors.push(error),
                        _ => {}
                    }
                }
                panic!("could not enable clipboard: {error:?}; viewer end: {viewer_end:?}; host: {host_errors:?}");
            }
            until(|| {
                host_clip.watchers.load(Ordering::SeqCst) > 0
                    && viewer_clip.watchers.load(Ordering::SeqCst) > 0
            })
            .await;
            let mut second = viewer.connect("device-events", options()).await.unwrap();
            assert_ne!(first.session_id(), second.session_id());
            viewer_clip.external(
                vec![kd_core::ClipboardContent::Text("before revocation".into())],
                None,
            );
            until(|| {
                host_clip.contents()
                    == vec![kd_core::ClipboardContent::Text("before revocation".into())]
            })
            .await;
            let (_, mut policy) = call(&router, "GET", "/policies/global", &token, None).await;
            policy["permissions"]["clipboard"] = json!(false);
            assert_eq!(
                call(&router, "PUT", "/policies/global", &token, Some(policy))
                    .await
                    .0,
                200
            );
            until(|| {
                !first.permissions().contains(&P::ClipboardWrite)
                    && !second.permissions().contains(&P::ClipboardRead)
                    && !clipboard.clipboard_enabled()
            })
            .await;
            assert!(matches!(
                clipboard.set_clipboard_enabled(true).await,
                Err(kd_session::Error::PermissionDenied)
            ));
            let writes = host_clip.writes.load(Ordering::SeqCst);
            viewer_clip.external(
                vec![kd_core::ClipboardContent::Text("after revocation".into())],
                None,
            );
            tokio::time::sleep(Duration::from_millis(200)).await;
            assert_eq!(host_clip.writes.load(Ordering::SeqCst), writes);
            first.send_chat("accounted direct bytes").await.unwrap();
            assert_eq!(first.recv_chat().await.unwrap(), "accounted direct bytes");
            let session_id = first.session_id().to_owned();
            assert_eq!(
                call(
                    &router,
                    "POST",
                    &format!("/sessions/{session_id}/terminate"),
                    &token,
                    None
                )
                .await
                .0,
                204
            );
            let reason = tokio::time::timeout(POLICY_WAIT, first.wait_closed())
                .await
                .unwrap();
            assert_eq!(reason, "Closed(EndedByPolicy)");
            let ended = tokio::time::timeout(POLICY_WAIT, async {
                loop {
                    if let HostEvent::SessionEnded {
                        session_id: id,
                        reason,
                        ..
                    } = host.next_event().await.unwrap()
                        && id == session_id
                    {
                        break reason;
                    }
                }
            })
            .await
            .unwrap();
            assert_eq!(ended, "Closed(EndedByPolicy)");
            second
                .send_chat("other session remains open")
                .await
                .unwrap();
            assert_eq!(
                second.recv_chat().await.unwrap(),
                "other session remains open"
            );
            first.close().await.unwrap();
            second.close().await.unwrap();
            let mut relay = viewer
                .connect(
                    "device-events",
                    ConnectConfig {
                        path: ConnectionPath::RelayOnly,
                        permissions: vec![P::Chat],
                        ..Default::default()
                    },
                )
                .await
                .unwrap();
            relay.send_chat("relay termination marker").await.unwrap();
            assert_eq!(relay.recv_chat().await.unwrap(), "relay termination marker");
            assert_eq!(
                call(
                    &router,
                    "POST",
                    &format!("/sessions/{}/terminate", relay.session_id()),
                    &token,
                    None
                )
                .await
                .0,
                204
            );
            let relay_end = tokio::time::timeout(POLICY_WAIT, relay.wait_closed())
                .await
                .unwrap();
            assert_eq!(relay_end, "Closed(EndedByPolicy)");
            println!("server relay terminate: {relay_end}");
            relay.close().await.unwrap();
            let items = tokio::time::timeout(POLICY_WAIT, async {
                loop {
                    let (_, sessions) = call(&router, "GET", "/sessions", &token, None).await;
                    if let Some(row) = sessions["items"]
                        .as_array()
                        .unwrap()
                        .iter()
                        .find(|row| row["id"] == session_id)
                        && row["bytes"].as_u64().unwrap() > 0
                        && !row["ended_at"].is_null()
                    {
                        break sessions;
                    }
                    tokio::time::sleep(Duration::from_millis(20)).await;
                }
            })
            .await
            .unwrap();
            let row = items["items"]
                .as_array()
                .unwrap()
                .iter()
                .find(|row| row["id"] == session_id)
                .unwrap();
            assert_eq!(row["path"], "direct");
            assert!(!row["ended_at"].is_null());
            println!(
                "server terminate: encrypted close={ended}; direct bytes={}",
                row["bytes"]
            );
            host.stop().await.unwrap();
            server.shutdown().await.unwrap();
        })
        .await;
}

#[tokio::test]
async fn actual_session_file_terminal_tunnel_and_local_policy_intersection() {
    const CHANNEL_DEADLINE: Duration = Duration::from_secs(45);
    LocalSet::new().run_until(async {
    let root = tempfile::tempdir().unwrap(); let (server, router, token, address) = fixture(root.path()).await;
    let (_, mut policy) = call(&router, "GET", "/policies/global", &token, None).await; policy["permissions"]["terminal"] = json!(true); policy["permissions"]["tunnel"] = json!(true);
    assert_eq!(call(&router, "PUT", "/policies/global", &token, Some(policy)).await.0, 200);
    let remote = root.path().join("remote"); let local = root.path().join("local"); std::fs::create_dir_all(&remote).unwrap(); std::fs::create_dir_all(&local).unwrap();
    let bytes = vec![79; 1_000_000]; std::fs::write(local.join("data.bin"), &bytes).unwrap();
    let host_node = node(root.path(), "host", &address); let mut host = host_node.host(HostConfig { id: Some("device-features".into()), approval: Approval::Auto, pattern: true, policy: HostPolicy { file_root: Some(remote.clone()), ..Default::default() }, ..Default::default() }).await.unwrap();
    let viewer = node(root.path(), "viewer", &address); let mut session = viewer.connect("device-features", ConnectConfig { path: ConnectionPath::DirectOnly, permissions: vec![P::FileRead, P::FileWrite, P::Terminal, P::Tunnel, P::Chat], ..Default::default() }).await.unwrap();
    let files = session.features().files(&local).await.unwrap(); let mut events = files.subscribe(); let job = files.upload(vec!["data.bin".into()], String::new(), kd_core::ConflictPolicy::Overwrite).unwrap();
    tokio::time::timeout(CHANNEL_DEADLINE, async { loop { match events.recv().await.unwrap() { kd_core::TransferEvent::Completed { task_id, .. } if task_id == job.id => break, kd_core::TransferEvent::Failed { message, .. } => panic!("{message}"), _ => {} } } }).await.unwrap();
    assert_eq!(std::fs::read(remote.join("data.bin")).unwrap(), bytes);
    std::fs::create_dir(local.join("out")).unwrap(); let job = files.download(vec!["data.bin".into()], "out".into(), kd_core::ConflictPolicy::Overwrite).unwrap();
    tokio::time::timeout(CHANNEL_DEADLINE, async { loop { match events.recv().await.unwrap() { kd_core::TransferEvent::Completed { task_id, .. } if task_id == job.id => break, kd_core::TransferEvent::Failed { message, .. } => panic!("{message}"), _ => {} } } }).await.unwrap(); assert_eq!(std::fs::read(local.join("out/data.bin")).unwrap(), bytes);
    let mut terminal = session.features().open_terminal(if cfg!(windows) { "cmd.exe" } else { "/bin/sh" }, 24, 80).await.unwrap(); terminal.write(b"echo hello\rexit\r").await.unwrap();
    let mut output = Vec::new(); tokio::time::timeout(CHANNEL_DEADLINE, async { loop { match terminal.read().await.unwrap() { kd_core::TerminalEvent::Data(bytes) => output.extend(bytes), kd_core::TerminalEvent::Exit(code) => { assert_eq!(code, 0); break; } } } }).await.unwrap();
    let raw_output = String::from_utf8_lossy(&output);
    assert!(terminal_lines(&raw_output).split_inclusive('\n').any(|line| line == "hello\n"), "{raw_output:?}");
    let echo = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap(); let port = echo.local_addr().unwrap().port();
    let echo_task = tokio::spawn(async move { let (stream, _) = echo.accept().await.unwrap(); let (mut read, mut write) = stream.into_split(); tokio::io::copy(&mut read, &mut write).await.unwrap(); });
    let forward = session.features().open_port_forward(0, "localhost", port).await.unwrap(); let mut stream = tokio::net::TcpStream::connect(forward.local_addr()).await.unwrap(); stream.write_all(b"tunnel echo").await.unwrap(); stream.shutdown().await.unwrap(); let mut output = Vec::new(); stream.read_to_end(&mut output).await.unwrap(); assert_eq!(output, b"tunnel echo"); forward.close(); echo_task.await.unwrap();
    session.close().await.unwrap(); host.stop().await.unwrap();
    let limited = node(root.path(), "limited", &address); let mut limited_host = limited.host(HostConfig { id: Some("device-limits".into()), approval: Approval::Auto, pattern: true, policy: HostPolicy { permissions: vec![P::Chat], ..Default::default() }, ..Default::default() }).await.unwrap();
    let mut session = viewer.connect("device-limits", ConnectConfig { permissions: vec![P::FileRead, P::FileWrite, P::Terminal, P::Tunnel, P::ClipboardRead, P::ClipboardWrite, P::Chat], ..Default::default() }).await.unwrap(); assert_eq!(session.permissions(), vec![P::Chat]); assert!(session.features().open_terminal("", 24, 80).await.is_err()); assert!(session.features().open_port_forward(0, "localhost", port).await.is_err()); assert!(session.features().files(local).await.is_err()); assert!(session.features().set_clipboard_enabled(true).await.is_err());
    println!("server feature channels: upload/download verified; PTY hello; tunnel echo; local permission ceiling enforced");
    session.close().await.unwrap(); limited_host.stop().await.unwrap(); server.shutdown().await.unwrap();
}).await;
}

#[tokio::test]
async fn server_authorization_codes_preserve_approval_and_scope_limits() {
    LocalSet::new().run_until(async {
        let root = tempfile::tempdir().unwrap();
        let (server, router, token, address) = fixture(root.path()).await;
        let (_, mut policy) = call(&router, "GET", "/policies/global", &token, None).await;
        policy["permissions"]["restart"] = json!(true);
        assert_eq!(call(&router, "PUT", "/policies/global", &token, Some(policy)).await.0, 200);
        let host_node = node(root.path(), "host", &address);
        let mut host = host_node.host(HostConfig {
            id: Some("device-code".into()), password: Some("local password".into()),
            approval: Approval::Auto, pattern: true,
            policy: HostPolicy { permissions: vec![P::Chat, P::ClipboardRead, P::FileWrite, P::Restart], ..Default::default() }, ..Default::default()
        }).await.unwrap();
        let issued = host_node.create_guest_link("device-code", &token, vec!["chat".into()], 60).await.unwrap();
        assert_eq!(issued.guest_link, format!("{address}/g/{}", issued.connect_code));
        let viewer = node(root.path(), "viewer", &address);
        for approve in [false, true] {
            let (status, code) = call(&router, "POST", "/integrations/sessions", &token, Some(json!({"device_id":"device-code","scopes":["chat","restart"],"ttl_seconds":60}))).await;
            assert_eq!(status, 201, "{code}");
            let connect = viewer.connect("device-code", ConnectConfig {
                path: ConnectionPath::DirectOnly, password: Some("local password".into()),
                connect_code: code["connect_code"].as_str().unwrap().into(),
                permissions: vec![P::Chat, P::ClipboardRead, P::FileWrite, P::Restart], ..Default::default()
            });
            tokio::pin!(connect);
            let result = tokio::time::timeout(Duration::from_secs(15), async {
                let mut prompted = false;
                loop { tokio::select! {
                    result = &mut connect => { assert!(prompted, "authorization code bypassed approval"); break result; }
                    event = host.next_event() => if let HostEvent::ConnectionRequest(request) = event.unwrap() { prompted = true; host.approve(request.request_id, approve); }
                }}
            }).await.unwrap();
            if approve {
                let mut session = result.unwrap(); assert_eq!(session.permissions(), vec![P::Chat, P::Restart]); session.close().await.unwrap();
            } else { assert!(result.is_err()); }
            let reused = viewer.connect("device-code", ConnectConfig { connect_code: code["connect_code"].as_str().unwrap().into(), permissions: vec![P::Chat], ..Default::default() }).await;
            assert!(reused.is_err(), "a consumed guest credential was accepted twice");
        }
        println!("server authorization: approval still required; local permission ceiling retained");
        host.stop().await.unwrap(); server.shutdown().await.unwrap();
    }).await;
}

#[tokio::test]
async fn mandatory_recording_policy_is_applied_before_the_first_session() {
    LocalSet::new()
        .run_until(async {
            let root = tempfile::tempdir().unwrap();
            let (server, router, token, address) = fixture(root.path()).await;
            let (_, mut policy) = call(&router, "GET", "/policies/global", &token, None).await;
            policy["recording"] = json!("always");
            assert_eq!(
                call(&router, "PUT", "/policies/global", &token, Some(policy))
                    .await
                    .0,
                200
            );
            let host_node = node(root.path(), "recording-host", &address);
            let mut host = host_node
                .host(HostConfig {
                    id: Some("device-recording".into()),
                    pattern: true,
                    approval: Approval::Auto,
                    ..Default::default()
                })
                .await
                .unwrap();
            let viewer = node(root.path(), "recording-viewer", &address);
            assert!(
                viewer
                    .connect(
                        "device-recording",
                        ConnectConfig {
                            permissions: vec![P::View],
                            ..Default::default()
                        }
                    )
                    .await
                    .is_err()
            );
            let path = root.path().join("video.capture");
            let mut session = viewer
                .connect(
                    "device-recording",
                    ConnectConfig {
                        permissions: vec![P::View],
                        recording: Some(path.clone()),
                        ..Default::default()
                    },
                )
                .await
                .unwrap();
            assert!(session.is_recording());
            assert!(session.stop_recording().is_err());
            for _ in 0..3 {
                tokio::time::timeout(Duration::from_secs(10), session.next_frame())
                    .await
                    .unwrap()
                    .unwrap();
            }
            session.close().await.unwrap();
            let paths = session.recorded_paths();
            assert_eq!(paths.len(), 1);
            assert!(!path.exists());
            assert!(std::fs::metadata(&paths[0]).unwrap().len() > 100);
            host.stop().await.unwrap();
            server.shutdown().await.unwrap();
        })
        .await;
}
