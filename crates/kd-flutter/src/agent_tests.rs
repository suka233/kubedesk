use super::*;
use serde_json::{Value, json};

#[test]
fn confirmations_wait_for_authenticated_controller_metadata() {
    TEST_EVENTS.with(|events| events.borrow_mut().clear());
    let mut bridge = Root::default();
    bridge.agent_event(Ok(kd_sdk::AgentEvent::Confirmation {
        approval_id: 1,
        session_id: "agent-session".into(),
        method: "exec".into(),
        params: json!({"argv":["example"]}),
        requested_at: std::time::SystemTime::now(),
        expires_at: std::time::SystemTime::now() + Duration::from_secs(45),
    }));
    assert!(TEST_EVENTS.with(|events| {
        events
            .borrow()
            .iter()
            .all(|event| event.kind != "agent_confirmation")
    }));
    bridge.host_event(Ok(HostEvent::SessionStarted {
        session_id: "agent-session".into(),
        peer: kd_sdk::PeerInfo {
            id: "controller-one".into(),
            name: "Authenticated controller".into(),
            public_key: [0; 32],
            fingerprint: "example-fingerprint".into(),
            sas: "123456".into(),
            first_use: true,
        },
        path: kd_sdk::SessionPath::Direct(kd_sdk::DirectRoute::Lan),
        bytes_sent: 0,
        bytes_received: 0,
        permissions: vec![kd_sdk::Permission::Agent],
        controller_platform: kd_sdk::Platform::Windows,
        approval: kd_sdk::SessionApproval::Automatic,
    }));
    let confirmation = TEST_EVENTS.with(|events| {
        events
            .borrow()
            .iter()
            .find(|event| event.kind == "agent_confirmation")
            .unwrap()
            .clone()
    });
    let value: Value = serde_json::from_str(&confirmation.text).unwrap();
    assert_eq!(value["peer_name"], "Authenticated controller");
    assert_eq!(value["method"], "exec");
    assert!(bridge.agent_confirmation_events.is_empty());
}

#[test]
fn a_late_local_answer_publishes_the_core_closed_confirmation_id() {
    kd_sdk::run(async {
        TEST_EVENTS.with(|events| events.borrow_mut().clear());
        let mut bridge = Root::default();
        bridge.agent_confirmations.insert(
            "late-answer".into(),
            (1, "example-session".into(), Instant::now()),
        );
        let (reply, received) = oneshot::channel();
        bridge
            .client_assistance(
                assistance::AssistanceRequest {
                    kind: "agent_answer".into(),
                    id: "late-answer".into(),
                    allow: true,
                    ..Default::default()
                },
                reply,
            )
            .await;
        assert_eq!(received.await.unwrap().unwrap_err().code, "timeout");
        assert!(TEST_EVENTS.with(|events| {
            events.borrow().iter().any(|event| {
                event.kind == "agent_confirmation_closed" && event.text == "late-answer"
            })
        }));
    })
    .unwrap();
}

#[test]
fn agent_defaults_to_denied_and_local_confirmations_are_single_use() {
    kd_sdk::run(async {
        let _ = rustls::crypto::ring::default_provider().install_default();
            let root = tempfile::tempdir().unwrap();
            let config = kd_server::Config {
                data_dir: root.path().join("server"),
                http_listen: "127.0.0.1:0".parse().unwrap(),
                quic_listen: Some("127.0.0.1:0".parse().unwrap()),
                public_url: "http://127.0.0.1:0".into(),
                ..Default::default()
            };
            kd_server::create_admin(&config, "admin".into(), "bridge-test-password".into()).await.unwrap();
            let server = kd_server::start(config).await.unwrap();
            let address = format!("http://{}", server.http_addr);
            let http = reqwest::Client::new();
            let login: Value = http.post(format!("{address}/api/v1/auth/login"))
                .json(&json!({"username":"admin","password":"bridge-test-password"})).send().await.unwrap()
                .error_for_status().unwrap().json().await.unwrap();
        let admin = login["access_token"].as_str().unwrap();
        tokio::time::timeout(Duration::from_secs(30), async {
            let policy_url = format!("{address}/api/v1/policies/global");
            let mut policy: Value = http.get(&policy_url).bearer_auth(admin).send().await.unwrap()
                .error_for_status().unwrap().json().await.unwrap();
            policy["permissions"]["agent"] = true.into();
            http.put(&policy_url).bearer_auth(admin).json(&policy).send().await.unwrap().error_for_status().unwrap();
            let desk = KubeDesk::builder().data_dir(root.path().join("host")).server(&address)
                .listen("127.0.0.1:0".parse().unwrap()).build().unwrap();
            let mut host = desk.host(kd_sdk::HostOptions {
                id: Some("bridge-agent".into()), approval: kd_sdk::Approval::Auto, pattern: true, ..Default::default()
            }).await.unwrap();
            let token: Value = http.post(format!("{address}/api/v1/agent-tokens")).bearer_auth(admin)
                .json(&json!({"name":"Bridge test","scopes":["devices:read","sessions:create"],"device_ids":["bridge-agent"]}))
                .send().await.unwrap().error_for_status().unwrap().json().await.unwrap();
            let viewer = KubeDesk::builder().data_dir(root.path().join("viewer")).server(&address)
                .listen("127.0.0.1:0".parse().unwrap()).build().unwrap();
            let client = kd_sdk::AgentClient::new(viewer, &address, token["token"].as_str().unwrap().into()).unwrap();
            assert!(client.connect("bridge-agent", None).await.is_err());
            host.stop().await.unwrap();
            let host = desk.host(kd_sdk::HostOptions {
                id: Some("bridge-agent".into()), approval: kd_sdk::Approval::Auto, pattern: true,
                agent: kd_sdk::AgentPolicy { enabled: true, ..Default::default() }, ..Default::default()
            }).await.unwrap();
            let mut bridge = Root { desk: Some(desk), agent_enabled: true, otp_length: 12, ..Default::default() };
            bridge.subscribe_agent(&host);
            bridge.host = Some(host);
            let mut session = client.connect("bridge-agent", None).await.unwrap();
            for allow in [false, true] {
                let argv = if cfg!(windows) { vec!["cmd", "/C", "echo bridge-approved"] }
                    else { vec!["sh", "-c", "printf bridge-approved"] };
                let call = session.agent_call("exec", json!({"argv":argv}));
                tokio::pin!(call);
                let mut answered = false;
                let result = loop {
                    tokio::select! {
                        event = bridge.host.as_mut().unwrap().next_event() => {
                            bridge.host_event(event);
                        }
                        result = &mut call => break result.unwrap(),
                        event = bridge.agent_events.as_mut().unwrap().recv() => {
                            let confirmation = matches!(&event, Ok(kd_sdk::AgentEvent::Confirmation { .. }));
                            bridge.agent_event(event);
                            if confirmation {
                                while bridge.agent_confirmation_events.values().any(|event| event.session_id == session.session_id()) {
                                    let event = bridge.host.as_mut().unwrap().next_event().await;
                                    bridge.host_event(event);
                                }
                                let id = bridge.agent_confirmations.keys().next().unwrap().clone();
                                let (reply, received) = oneshot::channel();
                                bridge.client_assistance(assistance::AssistanceRequest { kind: "agent_answer".into(), id: id.clone(), allow, ..Default::default() }, reply).await;
                                received.await.unwrap().unwrap();
                                let (reply, received) = oneshot::channel();
                                bridge.client_assistance(assistance::AssistanceRequest { kind: "agent_answer".into(), id, allow: true, ..Default::default() }, reply).await;
                                assert_eq!(received.await.unwrap().unwrap_err().code, "timeout");
                                answered = true;
                            }
                        }
                    }
                };
                assert!(answered);
                assert_eq!(result.status, if allow { kd_sdk::AgentStatus::Ok } else { kd_sdk::AgentStatus::Denied }, "{}", result.error);
                if allow { assert_eq!(result.result["stdout"].as_str().unwrap().trim(), "bridge-approved"); }
            }
            bridge.set_agent_enabled(false).await.unwrap();
            assert!(!bridge.agent_enabled);
            session.wait_closed().await;
            assert!(client.connect("bridge-agent", None).await.is_err());
            session.close().await.unwrap();
            bridge.host.as_mut().unwrap().stop().await.unwrap();
            server.shutdown().await.unwrap();
        }).await.unwrap();
    }).unwrap();
}
