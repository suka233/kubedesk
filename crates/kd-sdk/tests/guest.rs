#![cfg(feature = "assist")]

use kd_sdk::{
    Approval, ConnectOptions, Error, HostEvent, HostOptions, KubeDesk, Permission,
    account::AccountClient,
};
use kd_testkit::proxy::{Protocol, TestProxy};
use std::time::Duration;

#[test]
fn guest_links_use_the_configured_server_and_require_host_approval() {
    kd_sdk::run(async {
        let root = tempfile::tempdir().unwrap();
        let config = kd_server::Config {
            data_dir: root.path().join("server"),
            http_listen: "127.0.0.1:0".parse().unwrap(),
            quic_listen: Some("127.0.0.1:0".parse().unwrap()),
            public_url: "http://127.0.0.1:0".into(),
            ..Default::default()
        };
        kd_server::create_admin(&config, "admin".into(), "account-test-password".into())
            .await
            .unwrap();
        let server = kd_server::start(config).await.unwrap();
        let address = format!("http://{}", server.http_addr);
        let server_key = *server.public_key().as_bytes();
        let desk = KubeDesk::builder()
            .data_dir(root.path().join("host"))
            .server(&address)
            .server_key(server_key)
            .build()
            .unwrap();
        let device_id = "guest-device";
        let mut host = desk
            .host(HostOptions {
                id: Some(device_id.into()),
                pattern: true,
                approval: Approval::Auto,
                ..Default::default()
            })
            .await
            .unwrap();
        let account = AccountClient::new(&address, root.path().join("account")).unwrap();
        account.sign_in("admin", "account-test-password", None).await.unwrap();
        let short = account.create_guest_link(device_id, vec!["view".into()], 60).await.unwrap();
        let proxy = TestProxy::start(Protocol::Http, server.http_addr, true).await;
        let viewer = KubeDesk::builder()
            .data_dir(root.path().join("viewer"))
            .server(&address)
            .server_key(server_key)
            .proxy(proxy.url(Some("user:pass")).parse().unwrap())
            .build()
            .unwrap();
        let wrong_origin = format!("https://example.com/g/{}", short.connect_code);
        assert!(matches!(
            viewer.connect_guest(&wrong_origin, ConnectOptions::default()).await,
            Err(Error::Connection(message)) if message.contains("configured for its server")
        ));
        assert!(proxy.requests().is_empty());

        let wrong_key = kd_core::internal::kd_crypto::DeviceIdentity::from_seed([1; 32]);
        let untrusted_viewer = KubeDesk::builder()
            .data_dir(root.path().join("untrusted"))
            .server(&address)
            .server_key(wrong_key.public_identity().to_bytes())
            .proxy(proxy.url(Some("user:pass")).parse().unwrap())
            .build()
            .unwrap();
        assert!(matches!(
            untrusted_viewer.connect_guest(&short.guest_link, ConnectOptions::default()).await,
            Err(Error::ServerKeyMismatch)
        ));
        assert_eq!(proxy.requests(), ["GET /.well-known/kubedesk HTTP/1.1"; 2]);

        let old = account.create_guest_link(device_id, vec!["view".into()], 60).await.unwrap();
        let mut old_url = reqwest::Url::parse("kubedesk://guest").unwrap();
        old_url.query_pairs_mut()
            .append_pair("server", &address)
            .append_pair("id", device_id)
            .append_pair("code", &old.connect_code);

        for url in [&short.guest_link, old_url.as_str()] {
            let options = ConnectOptions {
                permissions: vec![Permission::View, Permission::Input],
                ..Default::default()
            };
            let mut connect = std::pin::pin!(viewer.connect_guest(url, options));
            let mut session = tokio::time::timeout(Duration::from_secs(20), async {
                loop {
                    tokio::select! {
                        _ = &mut connect => panic!("guest connection finished before host approval"),
                        event = host.next_event() => {
                            if let HostEvent::ConnectionRequest(request) = event.unwrap() {
                                assert!(host.approve(request.request_id, true));
                                break connect.await.unwrap();
                            }
                        }
                    }
                }
            }).await.unwrap();
            assert_eq!(session.peer().id, device_id);
            assert_eq!(session.permissions(), [Permission::View]);
            session.close().await.unwrap();
        }
        let requests = proxy.requests();
        assert!(requests.contains(&format!(
            "GET /api/v1/integrations/sessions/{} HTTP/1.1", short.connect_code
        )));
        assert!(!requests.iter().any(|line| line.starts_with("GET /api/v1/integrations/sessions/")
            && line.contains(&old.connect_code)));

        let expired = account.create_guest_link(device_id, vec!["view".into()], 1).await.unwrap();
        tokio::time::sleep(Duration::from_secs(1)).await;
        for invalid in [short.guest_link, expired.guest_link] {
            assert!(matches!(
                viewer.connect_guest(&invalid, ConnectOptions::default()).await,
                Err(Error::GuestLinkUnavailable)
            ));
        }
        host.stop().await.unwrap();
        server.shutdown().await.unwrap();
    })
    .unwrap();
}
