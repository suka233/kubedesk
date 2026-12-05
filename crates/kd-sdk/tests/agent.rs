#![cfg(all(feature = "agent", unix))]

use kd_sdk::{AgentClient, AgentPolicy, AgentStatus, Approval, HostOptions, KubeDesk};
use serde_json::{Value, json};

#[tokio::test]
async fn agent_connections_use_only_compiled_permissions() {
    tokio::task::LocalSet::new()
        .run_until(async {
            let _ = rustls::crypto::ring::default_provider().install_default();
            let root = tempfile::tempdir().unwrap();
            let config = kd_server::Config {
                data_dir: root.path().join("server"),
                http_listen: "127.0.0.1:0".parse().unwrap(),
                quic_listen: Some("127.0.0.1:0".parse().unwrap()),
                public_url: "http://127.0.0.1:0".into(),
                ..Default::default()
            };
            kd_server::create_admin(&config, "admin".into(), "sdk-test-password".into())
                .await
                .unwrap();
            let server = kd_server::start(config).await.unwrap();
            let address = format!("http://{}", server.http_addr);
            let http = reqwest::Client::new();
            let login: Value = http
                .post(format!("{address}/api/v1/auth/login"))
                .json(&json!({"username":"admin","password":"sdk-test-password"}))
                .send()
                .await
                .unwrap()
                .error_for_status()
                .unwrap()
                .json()
                .await
                .unwrap();
            let admin = login["access_token"].as_str().unwrap();
            let policy_url = format!("{address}/api/v1/policies/global");
            let mut policy: Value = http
                .get(&policy_url)
                .bearer_auth(admin)
                .send()
                .await
                .unwrap()
                .error_for_status()
                .unwrap()
                .json()
                .await
                .unwrap();
            policy["permissions"]["agent"] = true.into();
            http.put(&policy_url)
                .bearer_auth(admin)
                .json(&policy)
                .send()
                .await
                .unwrap()
                .error_for_status()
                .unwrap();
            let desk = KubeDesk::builder()
                .data_dir(root.path().join("host"))
                .server(&address)
                .build()
                .unwrap();
            let mut host = desk
                .host(HostOptions {
                    id: Some("device-sdk".into()),
                    approval: Approval::Auto,
                    pattern: true,
                    agent: AgentPolicy {
                        enabled: true,
                        confirm: Vec::new(),
                        ..Default::default()
                    },
                    ..Default::default()
                })
                .await
                .unwrap();
            let mut activity = host.agent_events();
            let token: Value = http
                .post(format!("{address}/api/v1/agent-tokens"))
                .bearer_auth(admin)
                .json(&json!({"name":"SDK test","scopes":["devices:read","sessions:create"],"device_ids":["device-sdk"]}))
                .send()
                .await
                .unwrap()
                .error_for_status()
                .unwrap()
                .json()
                .await
                .unwrap();
            let viewer = KubeDesk::builder()
                .data_dir(root.path().join("viewer"))
                .server(&address)
                .build()
                .unwrap();
            let client = AgentClient::new(
                viewer,
                &address,
                token["token"].as_str().unwrap().into(),
            )
            .unwrap();
            let mut session = client.connect("device-sdk", None).await.unwrap();
            assert!(session.permissions().contains(&kd_sdk::Permission::Agent));
            assert!(
                session
                    .permissions()
                    .iter()
                    .all(|permission| kd_sdk::available_permissions().contains(permission))
            );
            let reply = session
                .agent_call("exec", json!({"argv":["/bin/sh","-c","printf sdk-agent"]}))
                .await
                .unwrap();
            assert_eq!(reply.status, AgentStatus::Ok, "{}", reply.error);
            assert_eq!(reply.result["stdout"], "sdk-agent");
            loop {
                if let kd_sdk::AgentEvent::Activity { session_id, peer_name, method, allowed, status, at } = activity.recv().await.unwrap() {
                    assert_eq!(session_id, session.session_id());
                    assert!(!peer_name.is_empty());
                    assert_eq!(method, "exec");
                    assert!(allowed);
                    assert_eq!(status, AgentStatus::Ok);
                    assert!(at <= std::time::SystemTime::now());
                    break;
                }
            }
            session.close().await.unwrap();
            host.stop().await.unwrap();
            server.shutdown().await.unwrap();
        })
        .await;
}
