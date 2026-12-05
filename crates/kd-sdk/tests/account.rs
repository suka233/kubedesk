use kd_sdk::{
    Error,
    account::{AccountClient, CaptchaAnswer, DeviceClaimResult, EntryInput, EntryUpdate},
};
use kd_testkit::proxy::{Protocol, TestProxy};
use serde_json::{Value, json};

#[tokio::test]
async fn qr_sign_in_and_device_claim_use_the_account_and_a_fresh_proof() {
    tokio::task::LocalSet::new()
        .run_until(qr_sign_in_and_claim_device())
        .await;
}

async fn qr_sign_in_and_claim_device() {
    let _ = rustls::crypto::ring::default_provider().install_default();
    let root = tempfile::tempdir().unwrap();
    let config = kd_server::Config {
        data_dir: root.path().join("server"),
        http_listen: "127.0.0.1:0".parse().unwrap(),
        quic_listen: Some("127.0.0.1:0".parse().unwrap()),
        public_url: "http://127.0.0.1:0".into(),
        ..Default::default()
    };
    let password = "account-test-password";
    kd_server::create_admin(&config, "admin".into(), password.into())
        .await
        .unwrap();
    let server = kd_server::start(config).await.unwrap();
    let address = format!("http://{}", server.http_addr);
    let http = reqwest::Client::new();
    let admin = api(
        &http,
        &address,
        reqwest::Method::POST,
        "auth/login",
        None,
        Some(json!({"username":"admin","password":password})),
    )
    .await;
    for user in ["owner", "other"] {
        api(
            &http,
            &address,
            reqwest::Method::POST,
            "users",
            admin["access_token"].as_str(),
            Some(json!({"username":user,"password":password,"role":"user","display_name":user})),
        )
        .await;
    }
    let approver = AccountClient::new(&address, root.path().join("approver")).unwrap();
    let owner = approver.sign_in("owner", password, None).await.unwrap();
    let account = AccountClient::new(&address, root.path().join("client")).unwrap();
    let challenge = account.start_qr_sign_in().await.unwrap();
    assert!(
        account
            .poll_qr_sign_in(&challenge.qr_id)
            .await
            .unwrap()
            .is_none()
    );
    approver
        .answer_web_login(&challenge.qr_id, true)
        .await
        .unwrap();
    assert_eq!(
        account
            .poll_qr_sign_in(&challenge.qr_id)
            .await
            .unwrap()
            .unwrap()
            .id,
        owner.id
    );
    assert!(matches!(
        account.poll_qr_sign_in(&challenge.qr_id).await,
        Err(Error::Api { status: 410, .. })
    ));

    let node = kd_core::Node::new(kd_core::NodeConfig {
        data_dir: Some(root.path().join("device")),
        server: Some(address.clone()),
        server_key: Some(*server.public_key().as_bytes()),
        ..Default::default()
    })
    .unwrap();
    let host = node
        .host(kd_core::HostConfig {
            pattern: true,
            one_time: false,
            ..Default::default()
        })
        .await
        .unwrap();
    let device_id = host.id().unwrap().to_owned();
    let mut host_status = host.server_status();
    assert!(matches!(
        *host_status.borrow_and_update(),
        kd_core::HostServerStatus::Online
    ));
    let codes = std::cell::RefCell::new(Vec::new());
    let result = account
        .claim_device(&owner.id, Some(&device_id), false, || {
            let first = codes.borrow().is_empty();
            let codes = &codes;
            let node = &node;
            let id = &device_id;
            // The first proof has become invalid by the time the HTTP request runs.
            async move {
                let code = node.publish_device_claim_code(id).await?;
                if first {
                    node.publish_device_claim_code(id).await?;
                }
                codes.borrow_mut().push(code.clone());
                Ok(code)
            }
        })
        .await
        .unwrap();
    assert_eq!(result, Some(DeviceClaimResult::Added));
    let codes = codes.into_inner();
    assert_eq!(codes.len(), 2);
    assert!(codes.iter().all(|code| code.len() == 43));
    assert!(codes[0].as_str() != codes[1].as_str());
    let account_file = std::fs::read_to_string(root.path().join("client/account.json")).unwrap();
    assert!(
        codes
            .iter()
            .all(|code| !account_file.contains(code.as_str()))
    );

    assert_eq!(
        account
            .claim_device(&owner.id, Some(&device_id), false, || async {
                panic!("an owned device needs no code")
            })
            .await
            .unwrap(),
        Some(DeviceClaimResult::AlreadyOwned)
    );
    assert!(
        !host_status.has_changed().unwrap(),
        "the host went offline while the owner claimed it"
    );
    let other = AccountClient::new(&address, root.path().join("other")).unwrap();
    let other_user = other.sign_in("other", password, None).await.unwrap();
    let publications = std::cell::Cell::new(0);
    assert_eq!(
        other
            .claim_device(&other_user.id, Some(&device_id), false, || async {
                publications.set(publications.get() + 1);
                let code = node.publish_device_claim_code(&device_id).await?;
                assert_eq!(code.len(), 43);
                Ok(code)
            })
            .await
            .unwrap(),
        Some(DeviceClaimResult::OwnedByAnotherAccount)
    );
    assert_eq!(publications.get(), 1);
    assert!(
        !host_status.has_changed().unwrap(),
        "the host went offline while another account attempted to claim it"
    );
    let devices = account.devices().await.unwrap();
    assert_eq!(devices[0].id, device_id);
    assert!(devices[0].online, "the host registration stayed connected");
    assert!(other.devices().await.unwrap().is_empty());
    assert!(matches!(
        other.release_device(&device_id, false).await,
        Err(Error::Api { status: 404, .. })
    ));
    account.release_device(&device_id, true).await.unwrap();
    assert!(account.devices().await.unwrap().is_empty());
    host.shutdown().await.unwrap();
    server.shutdown().await.unwrap();
}

#[tokio::test]
async fn pending_claim_survives_transport_failure_but_not_account_replacement_or_logout() {
    let _ = rustls::crypto::ring::default_provider().install_default();
    let root = tempfile::tempdir().unwrap();
    let config = kd_server::Config {
        data_dir: root.path().join("server"),
        http_listen: "127.0.0.1:0".parse().unwrap(),
        quic_listen: Some("127.0.0.1:0".parse().unwrap()),
        public_url: "http://127.0.0.1:0".into(),
        ..Default::default()
    };
    let password = "account-test-password";
    kd_server::create_admin(&config, "admin".into(), password.into())
        .await
        .unwrap();
    let server = kd_server::start(config.clone()).await.unwrap();
    let address = format!("http://{}", server.http_addr);
    let http = reqwest::Client::new();
    let admin = api(
        &http,
        &address,
        reqwest::Method::POST,
        "auth/login",
        None,
        Some(json!({"username":"admin","password":password})),
    )
    .await;
    api(
        &http,
        &address,
        reqwest::Method::POST,
        "users",
        admin["access_token"].as_str(),
        Some(json!({"username":"next","password":password,"role":"user","display_name":"Next"})),
    )
    .await;
    let path = root.path().join("client");
    let account = AccountClient::new(&address, &path).unwrap();
    let user = account.sign_in("admin", password, None).await.unwrap();
    let config = kd_server::Config {
        http_listen: server.http_addr,
        ..config
    };
    server.shutdown().await.unwrap();
    let no_publish = || async { panic!("the control link cannot publish while offline") };
    assert_eq!(
        account
            .claim_device(&user.id, Some("example-device"), false, no_publish)
            .await
            .unwrap(),
        Some(DeviceClaimResult::Pending)
    );
    let pending = || {
        let storage: Value =
            serde_json::from_slice(&std::fs::read(path.join("account.json")).unwrap()).unwrap();
        storage["pending_claim"].clone()
    };
    assert_eq!(pending(), user.id);
    drop(account);
    let account = AccountClient::new(&address, &path).unwrap();
    assert!(matches!(
        account.claim_device(&user.id, None, true, no_publish).await,
        Err(Error::NotSignedIn)
    ));
    let server = kd_server::start(config).await.unwrap();
    assert_eq!(account.restore().await.unwrap().unwrap().id, user.id);
    assert_eq!(pending(), user.id);
    let replacement = account.sign_in("next", password, None).await.unwrap();
    assert!(pending().is_null());
    assert_eq!(
        account
            .claim_device(&replacement.id, None, true, no_publish)
            .await
            .unwrap(),
        None
    );
    assert_eq!(
        account
            .claim_device(&replacement.id, None, false, no_publish)
            .await
            .unwrap(),
        Some(DeviceClaimResult::Pending)
    );
    server.shutdown().await.unwrap();
    assert!(account.sign_out().await.is_err());
    assert!(!path.join("account.json").exists());
}

#[tokio::test]
async fn account_api_uses_both_proxy_protocols() {
    let directory = tempfile::tempdir().unwrap();
    let config = kd_server::Config {
        data_dir: directory.path().join("server"),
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
    for protocol in [Protocol::Socks5, Protocol::Http] {
        let proxy = TestProxy::start(protocol, server.http_addr, true).await;
        let client_dir = tempfile::tempdir().unwrap();
        let wrong = proxy.url(Some("user:wrong")).parse().unwrap();
        let account = AccountClient::with_proxy(&address, client_dir.path(), Some(&wrong)).unwrap();
        assert!(matches!(
            account
                .sign_in("admin", "account-test-password", None)
                .await,
            Err(Error::Proxy(_))
        ));
        assert!(proxy.requests().is_empty());
        let settings = proxy.url(Some("user:pass")).parse().unwrap();
        let account =
            AccountClient::with_proxy(&address, client_dir.path(), Some(&settings)).unwrap();
        let user = account
            .sign_in("admin", "account-test-password", None)
            .await
            .unwrap();
        assert_eq!(user.username, "admin");
        assert_eq!(account.me().await.unwrap(), user);
        assert!(
            proxy
                .requests()
                .contains(&"POST /api/v1/auth/login HTTP/1.1".into())
        );
    }
    server.shutdown().await.unwrap();
}

#[tokio::test]
async fn sdk_carries_captcha_cooldown_and_login_history() {
    let root = tempfile::tempdir().unwrap();
    let config = kd_server::Config {
        data_dir: root.path().join("server"),
        http_listen: "127.0.0.1:0".parse().unwrap(),
        quic_listen: Some("127.0.0.1:0".parse().unwrap()),
        public_url: "http://127.0.0.1:0".into(),
        ..Default::default()
    };
    let password = "account-test-password";
    kd_server::create_admin(&config, "admin".into(), password.into())
        .await
        .unwrap();
    let server = kd_server::start(config).await.unwrap();
    let account = AccountClient::new(
        &format!("http://{}", server.http_addr),
        root.path().join("client"),
    )
    .unwrap();
    assert!(matches!(
        account.recent_logins(None).await,
        Err(Error::NotSignedIn)
    ));
    assert!(
        !account
            .sign_in("admin", password, None)
            .await
            .unwrap()
            .totp_enabled
    );
    for _ in 0..3 {
        assert!(matches!(account.sign_in("admin", "wrong", None).await,
            Err(Error::Api { status: 401, code, retry_after: None }) if code == "invalid_credentials"));
    }
    assert!(matches!(account.sign_in("admin", password, None).await,
        Err(Error::Api { status: 403, code, retry_after: None }) if code == "captcha_required"));
    let captcha = account.login_captcha().await.unwrap();
    assert_eq!(captcha.content_type, "image/png");
    assert!(captcha.image_base64.starts_with("iVBORw0K"));
    for _ in 0..2 {
        let answer = CaptchaAnswer {
            id: &captcha.captcha_id,
            answer: "?",
        };
        assert!(
            matches!(account.sign_in_with_captcha("admin", password, None, Some(answer)).await,
            Err(Error::Api { status: 403, code, .. }) if code == "captcha_required")
        );
    }
    assert!(matches!(account.sign_in("admin", password, None).await,
        Err(Error::Api { status: 429, code, retry_after: Some(1..=60) }) if code == "login_locked"));
    let history = account.recent_logins(Some(20)).await.unwrap();
    assert_eq!(history.len(), 8);
    assert!(
        history
            .iter()
            .all(|event| event.username.as_deref() == Some("admin"))
    );
    assert!(history.iter().any(|event| event.result == "login_locked"));
    assert!(
        history
            .iter()
            .any(|event| event.reason.as_deref() == Some("captcha_invalid"))
    );
    assert!(history.iter().any(|event| event.result == "success"));
    server.shutdown().await.unwrap();
}

#[tokio::test]
async fn administrator_qr_details_and_decisions_follow_the_account_session() {
    let _ = rustls::crypto::ring::default_provider().install_default();
    for trusted in [false, true] {
        let root = tempfile::tempdir().unwrap();
        let mut config = kd_server::Config {
            data_dir: root.path().join("server"),
            http_listen: "127.0.0.1:0".parse().unwrap(),
            quic_listen: Some("127.0.0.1:0".parse().unwrap()),
            public_url: "http://127.0.0.1:0".into(),
            ..Default::default()
        };
        if !trusted {
            config.admin_allowlist.clear();
        }
        kd_server::create_admin(&config, "admin".into(), "account-test-password".into())
            .await
            .unwrap();
        let server = kd_server::start(config).await.unwrap();
        let address = format!("http://{}", server.http_addr);
        let http = reqwest::Client::new();
        let qr: Value = http
            .post(format!("{address}/api/v1/auth/qr/start?admin=true"))
            .header("x-forwarded-for", "192.0.2.41")
            .header(reqwest::header::USER_AGENT, "Browser/1.0")
            .send()
            .await
            .unwrap()
            .error_for_status()
            .unwrap()
            .json()
            .await
            .unwrap();
        let id = qr["qr_id"].as_str().unwrap();
        let client_dir = root.path().join("client");
        let account = AccountClient::new(&address, &client_dir).unwrap();
        assert!(matches!(
            account.web_login_details(id).await,
            Err(Error::NotSignedIn)
        ));
        assert!(matches!(
            account.web_login_pending(id).await,
            Err(Error::Api { status: 401, .. })
        ));

        let user = account
            .sign_in("admin", "account-test-password", None)
            .await
            .unwrap();
        assert_eq!(user.role, "admin");
        assert_eq!(user.admin_trusted, trusted);
        assert_eq!(account.me().await.unwrap(), user);
        drop(account);
        let account = AccountClient::new(&address, &client_dir).unwrap();
        let details = account.web_login_details(id).await.unwrap();
        assert_eq!(account.current_user().unwrap(), user);
        assert_eq!(details.status, "pending");
        assert!(details.admin);
        assert_eq!(details.client_ip.as_deref(), Some("192.0.2.41"));
        assert_eq!(details.user_agent.as_deref(), Some("Browser/1.0"));
        assert_eq!(details.expires_at.as_deref(), qr["expires_at"].as_str());

        if trusted {
            account.answer_web_login(id, true).await.unwrap();
            assert_eq!(
                account.web_login_details(id).await.unwrap().status,
                "expired"
            );
        } else {
            for approve in [true, false] {
                assert!(matches!(
                    account.answer_web_login(id, approve).await,
                    Err(Error::Api { status: 403, code, .. }) if code == "qr_approver_untrusted"
                ));
                assert_eq!(
                    account.web_login_details(id).await.unwrap().status,
                    "pending"
                );
            }
        }
        let browser: Value = http
            .get(format!("{address}/api/v1/auth/qr/{id}"))
            .header("x-qr-poll-token", qr["poll_token"].as_str().unwrap())
            .send()
            .await
            .unwrap()
            .error_for_status()
            .unwrap()
            .json()
            .await
            .unwrap();
        assert_eq!(
            browser["status"],
            if trusted { "approved" } else { "pending" }
        );
        server.shutdown().await.unwrap();
    }
}

async fn api(
    http: &reqwest::Client,
    server: &str,
    method: reqwest::Method,
    path: &str,
    token: Option<&str>,
    body: Option<Value>,
) -> Value {
    let mut request = http.request(method, format!("{server}/api/v1/{path}"));
    if let Some(token) = token {
        request = request.bearer_auth(token);
    }
    if let Some(body) = body {
        request = request.json(&body);
    }
    let response = request.send().await.unwrap().error_for_status().unwrap();
    if response.status() == reqwest::StatusCode::NO_CONTENT {
        Value::Null
    } else {
        response.json().await.unwrap()
    }
}
fn refresh_file(directory: &std::path::Path) -> String {
    let stored: Value =
        serde_json::from_slice(&std::fs::read(directory.join("account.json")).unwrap()).unwrap();
    assert!(stored.get("access_token").is_none());
    assert!(stored.get("password").is_none());
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        assert_eq!(
            std::fs::metadata(directory.join("account.json"))
                .unwrap()
                .permissions()
                .mode()
                & 0o777,
            0o600
        );
    }
    stored["refresh_token"].as_str().unwrap().into()
}

#[tokio::test]
async fn saved_account_can_be_restored_after_a_server_outage() {
    let root = tempfile::tempdir().unwrap();
    let listener = "127.0.0.1:0".parse().unwrap();
    let mut config = kd_server::Config {
        data_dir: root.path().join("server"),
        http_listen: listener,
        quic_listen: Some(listener),
        public_url: "http://127.0.0.1:0".into(),
        ..Default::default()
    };
    kd_server::create_admin(&config, "example-admin".into(), "example-password".into())
        .await
        .unwrap();
    let server = kd_server::start(config.clone()).await.unwrap();
    config.http_listen = server.http_addr;
    let address = format!("http://{}", server.http_addr);
    let directory = root.path().join("client");
    let account = AccountClient::new(&address, &directory).unwrap();
    let user = account
        .sign_in("example-admin", "example-password", None)
        .await
        .unwrap();
    let refresh = refresh_file(&directory);
    drop(account);
    server.shutdown().await.unwrap();

    let account = AccountClient::new(&address, &directory).unwrap();
    assert!(matches!(account.restore().await, Err(Error::Connection(_))));
    assert_eq!(refresh_file(&directory), refresh);

    let server = kd_server::start(config).await.unwrap();
    assert_eq!(account.restore().await.unwrap(), Some(user));
    assert_ne!(refresh_file(&directory), refresh);
    server.shutdown().await.unwrap();
}
fn code(secret: &str, step: u64) -> String {
    let mut key = Vec::new();
    let (mut buffer, mut bits) = (0u32, 0);
    for byte in secret.bytes() {
        let n = b"ABCDEFGHIJKLMNOPQRSTUVWXYZ234567"
            .iter()
            .position(|v| *v == byte)
            .unwrap();
        buffer = (buffer << 5) | n as u32;
        bits += 5;
        if bits >= 8 {
            bits -= 8;
            key.push((buffer >> bits) as u8);
        }
    }
    let key = ring::hmac::Key::new(ring::hmac::HMAC_SHA1_FOR_LEGACY_USE_ONLY, &key);
    let tag = ring::hmac::sign(&key, &step.to_be_bytes());
    let bytes = tag.as_ref();
    let offset = (bytes[19] & 15) as usize;
    format!(
        "{:06}",
        (u32::from_be_bytes(bytes[offset..offset + 4].try_into().unwrap()) & 0x7fff_ffff)
            % 1_000_000
    )
}

#[tokio::test]
async fn public_account_manages_totp_without_upgrading_its_session() {
    let root = tempfile::tempdir().unwrap();
    let config = kd_server::Config {
        data_dir: root.path().join("server"),
        http_listen: "127.0.0.1:0".parse().unwrap(),
        quic_listen: Some("127.0.0.1:0".parse().unwrap()),
        public_url: "http://127.0.0.1:0".into(),
        admin_allowlist: Vec::new(),
        ..Default::default()
    };
    let password = "account-test-password";
    kd_server::create_admin(&config, "admin".into(), password.into())
        .await
        .unwrap();
    let server = kd_server::start(config.clone()).await.unwrap();
    let directory = root.path().join("client");
    let account = AccountClient::new(&format!("http://{}", server.http_addr), &directory).unwrap();
    assert!(matches!(
        account.totp_setup().await,
        Err(Error::NotSignedIn)
    ));

    let user = account.sign_in("admin", password, None).await.unwrap();
    assert!(!user.admin_trusted);
    assert!(!user.totp_enabled);
    // An administrator on an untrusted session needs an operator grant.
    assert!(matches!(account.totp_setup().await,
        Err(Error::Api { status: 403, code, .. }) if code == "two_step_setup_untrusted"));
    kd_server::allow_two_step_setup(&config, "admin")
        .await
        .unwrap();
    let mut changes = account.user_changes();
    let setup = account.totp_setup().await.unwrap();
    assert!(setup.otpauth_url.starts_with("otpauth://totp/"));
    assert!(
        setup
            .otpauth_url
            .contains(&format!("secret={}", setup.secret))
    );

    let refresh = refresh_file(&directory);
    assert!(matches!(account.totp_enable("12345").await,
        Err(Error::Api { status: 401, code, .. }) if code == "invalid_credentials"));
    assert!(!changes.has_changed().unwrap());
    assert_eq!(account.current_user().unwrap(), user);
    assert_eq!(refresh_file(&directory), refresh);

    let step = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap()
        .as_secs()
        / 30;
    let confirmation = code(&setup.secret, step);
    let enabled = account.totp_enable(&confirmation).await.unwrap();
    assert!(enabled.totp_enabled);
    assert!(!enabled.admin_trusted);
    assert_eq!(account.current_user().as_ref(), Some(&enabled));
    assert!(changes.has_changed().unwrap());
    assert_eq!(changes.borrow_and_update().as_ref(), Some(&enabled));
    assert_eq!(account.refresh().await.unwrap(), enabled);
    assert!(matches!(account.sign_in("admin", password, None).await,
        Err(Error::Api { status: 401, code, .. }) if code == "totp_required"));

    let refresh = refresh_file(&directory);
    assert!(matches!(account.totp_disable(&confirmation).await,
        Err(Error::Api { status: 401, code, .. }) if code == "invalid_credentials"));
    assert_eq!(account.current_user().unwrap(), enabled);
    assert_eq!(refresh_file(&directory), refresh);
    changes.borrow_and_update();

    let disabled = account
        .totp_disable(&code(&setup.secret, step + 1))
        .await
        .unwrap();
    assert_eq!(disabled, user);
    assert_eq!(account.current_user().as_ref(), Some(&disabled));
    assert!(changes.has_changed().unwrap());
    assert_eq!(changes.borrow_and_update().as_ref(), Some(&disabled));
    assert_eq!(account.me().await.unwrap(), disabled);
    account.sign_out().await.unwrap();
    assert_eq!(
        account.sign_in("admin", password, None).await.unwrap(),
        disabled
    );
    server.shutdown().await.unwrap();
}

#[tokio::test]
async fn real_server_account_lifecycle_ownership_and_address_books() {
    let _ = rustls::crypto::ring::default_provider().install_default();
    tokio::task::LocalSet::new().run_until(async {
        let root = tempfile::tempdir().unwrap();
        let config = kd_server::Config {
            data_dir: root.path().join("server"), http_listen: "127.0.0.1:0".parse().unwrap(), quic_listen: Some("127.0.0.1:0".parse().unwrap()),
            public_url: "http://127.0.0.1:0".into(), ..Default::default()
        };
        kd_server::create_admin(&config, "admin".into(), "account-test-password".into()).await.unwrap();
        let server = kd_server::start(config).await.unwrap();
        let address = format!("http://{}", server.http_addr);
        let http = reqwest::Client::new();
        let admin = api(&http, &address, reqwest::Method::POST, "auth/login", None, Some(json!({"username":"admin","password":"account-test-password"}))).await;
        let admin = admin["access_token"].as_str().unwrap();
        let mut users = Vec::new();
        for name in ["first", "second"] {
            users.push(api(&http, &address, reqwest::Method::POST, "users", Some(admin), Some(json!({"username":name,"password":"user-test-password","role":"user","display_name":name}))).await);
        }
        let directory = root.path().join("client");
        let account = AccountClient::new(&address, &directory).unwrap();
        assert!(account.restore().await.unwrap().is_none());
        assert!(matches!(account.devices().await, Err(Error::NotSignedIn)));
        assert!(matches!(account.sign_in("first", "wrong-password", None).await, Err(Error::Api { code, .. }) if code == "invalid_credentials"));
        let user = account.sign_in("first", "user-test-password", None).await.unwrap();
        assert_eq!(user.id, users[0]["id"]);
        assert_eq!(account.me().await.unwrap(), user);
        let qr = api(&http, &address, reqwest::Method::POST, "auth/qr/start", None, None).await;
        let qr_id = qr["qr_id"].as_str().unwrap();
        assert!(account.web_login_pending(qr_id).await.unwrap());
        account.answer_web_login(qr_id, false).await.unwrap();
        assert!(!account.web_login_pending(qr_id).await.unwrap());
        let first = refresh_file(&directory);
        account.refresh().await.unwrap();
        let next = refresh_file(&directory);
        assert!(first != next);
        assert_eq!(http.post(format!("{address}/api/v1/auth/refresh")).json(&json!({"refresh_token":first})).send().await.unwrap().status(), 401);
        // Restart restoration refreshes automatically because no access token is persisted.
        drop(account);
        let account = AccountClient::new(&address, &directory).unwrap();
        assert!(account.current_user().is_none());
        assert_eq!(account.restore().await.unwrap().unwrap(), user);
        assert!(next != refresh_file(&directory));
        let other = AccountClient::new("http://127.0.0.1:1", &directory).unwrap();
        assert!(other.restore().await.unwrap().is_none());
        other.sign_out().await.unwrap();
        assert!(directory.join("account.json").exists());
        // Register real devices on the local server and assign different owners.
        let mut devices = Vec::new();
        for (index, owner) in users.iter().enumerate() {
            let desk = kd_sdk::KubeDesk::builder().data_dir(root.path().join(format!("device-{index}"))).server(&address).server_key(*server.public_key().as_bytes()).build().unwrap();
            let registered = desk.initialize().await.unwrap();
            let id = registered.device_id;
            api(&http, &address, reqwest::Method::PATCH, &format!("devices/{id}"), Some(admin), Some(json!({"owner_id":owner["id"]}))).await;
            devices.push((desk, id));
        }
        let visible = account.devices().await.unwrap();
        assert_eq!(visible.len(), 1);
        assert_eq!(visible[0].id, devices[0].1);
        let book = account.create_address_book("Home").await.unwrap();
        assert_eq!(account.address_book(&book.id).await.unwrap().name, "Home");
        assert_eq!(account.update_address_book(&book.id, "Work").await.unwrap().name, "Work");
        let entry = account.add_entry(&book.id, EntryInput { device_id: devices[0].1.clone(), alias: "Desk".into(), tags: vec!["saved".into()], note: "A note".into() }).await.unwrap();
        assert_eq!(entry.online, Some(true));
        assert_eq!(entry.platform.as_deref(), Some(visible[0].platform.as_str()));
        assert_eq!(entry.device_name.as_deref(), Some(visible[0].name.as_str()));
        let entry = account.update_entry(&book.id, &entry.id, EntryUpdate { alias: Some("Renamed".into()), note: Some(String::new()), ..Default::default() }).await.unwrap();
        assert_eq!(entry.alias, "Renamed");
        assert!(entry.note.is_empty());
        assert_eq!(entry.tags, ["saved"]);
        let listed = account.entry(&book.id, &entry.id).await.unwrap();
        assert_eq!(listed.device_id, devices[0].1);
        assert_eq!(listed.online, Some(true));
        assert_eq!(listed.platform, entry.platform);
        assert_eq!(listed.device_name, entry.device_name);
        let other_entry = account.add_entry(&book.id, EntryInput { device_id: devices[1].1.clone(), ..Default::default() }).await.unwrap();
        assert_eq!(other_entry.online, None);
        assert_eq!(other_entry.platform, None);
        assert_eq!(other_entry.device_name, None);
        assert_eq!(account.entry(&book.id, &other_entry.id).await.unwrap().online, None);
        account.remove_entry(&book.id, &other_entry.id).await.unwrap();
        #[cfg(feature = "assist")] {
            let public_origin = "https://example.com:8443";
            let mut settings = api(&http, &address, reqwest::Method::GET, "settings", Some(admin), None).await;
            settings["public_url"] = json!(public_origin);
            api(&http, &address, reqwest::Method::PUT, "settings", Some(admin), Some(settings)).await;
            let (desk, device_id) = &devices[0];
            let account_link = account.create_guest_link(device_id, vec!["view".into()], 60).await.unwrap();
            let token_link = desk.create_guest_link(device_id, admin, vec!["view".into()], 60).await.unwrap();
            for share in [account_link, token_link] {
                assert_eq!(&share.device_id, device_id);
                assert_eq!(share.guest_link, format!("{public_origin}/g/{}", share.connect_code));
            }
        }
        account.remove_entry(&book.id, &entry.id).await.unwrap();
        assert!(account.entries(&book.id).await.unwrap().is_empty());
        account.delete_address_book(&book.id).await.unwrap();
        assert!(account.address_books().await.unwrap().is_empty());
        let refresh = refresh_file(&directory);
        account.sign_out().await.unwrap();
        assert!(account.current_user().is_none());
        assert!(!directory.join("account.json").exists());
        assert_eq!(http.post(format!("{address}/api/v1/auth/refresh")).json(&json!({"refresh_token":refresh})).send().await.unwrap().status(), 401);
        // Enable TOTP through the real API; the older step leaves the current code unused.
        let login = api(&http, &address, reqwest::Method::POST, "auth/login", None, Some(json!({"username":"second","password":"user-test-password"}))).await;
        let token = login["access_token"].as_str().unwrap();
        let setup = api(&http, &address, reqwest::Method::POST, "auth/totp/setup", Some(token), None).await;
        let secret = setup["secret"].as_str().unwrap();
        let step = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_secs()/30;
        api(&http, &address, reqwest::Method::POST, "auth/totp/enable", Some(token), Some(json!({"code":code(secret,step-1)}))).await;
        assert!(matches!(account.sign_in("second", "user-test-password", None).await, Err(Error::Api { code, .. }) if code == "totp_required"));
        assert!(account.current_user().is_none());
        let login_step = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_secs()/30;
        let user = account.sign_in("second", "user-test-password", Some(&code(secret,login_step))).await.unwrap();
        assert!(user.totp_enabled);
        assert_eq!(account.devices().await.unwrap()[0].id, devices[1].1);
        // Server revocation invalidates both JWT and refresh; the retry clears local identity.
        api(&http, &address, reqwest::Method::PATCH, &format!("users/{}", user.id), Some(admin), Some(json!({"disabled":true}))).await;
        assert!(matches!(account.devices().await, Err(Error::NotSignedIn)));
        assert!(account.current_user().is_none());
        assert!(!directory.join("account.json").exists());
        drop(devices);
        server.shutdown().await.unwrap();
    }).await;
}

#[cfg(feature = "assist")]
#[tokio::test]
async fn lan_retry_preserves_authentication_errors_across_unreachable_addresses() {
    tokio::task::LocalSet::new()
        .run_until(async {
            let root = tempfile::tempdir().unwrap();
            let node = kd_sdk::KubeDesk::builder()
                .data_dir(root.path().join("host"))
                .server("")
                .listen("127.0.0.1:0".parse().unwrap())
                .build()
                .unwrap();
            let mut host = node
                .host(kd_sdk::HostOptions {
                    password: Some("host-test-password".into()),
                    approval: kd_sdk::Approval::Auto,
                    pattern: true,
                    ..Default::default()
                })
                .await
                .unwrap();
            let viewer = kd_sdk::KubeDesk::builder()
                .data_dir(root.path().join("viewer"))
                .server("")
                .listen("127.0.0.1:0".parse().unwrap())
                .build()
                .unwrap();
            let mut initial = viewer
                .connect_direct(
                    node.local_addr().unwrap(),
                    None,
                    kd_sdk::ConnectOptions {
                        password: Some("host-test-password".into()),
                        ..Default::default()
                    },
                )
                .await
                .unwrap();
            let device = kd_sdk::LanDevice {
                id: initial.peer().id.clone(),
                name: "Host".into(),
                fingerprint: node.fingerprint(),
                addresses: vec![node.local_addr().unwrap(), "127.0.0.1:0".parse().unwrap()],
            };
            initial.close().await.unwrap();
            let result = viewer
                .connect_lan(
                    &device,
                    kd_sdk::ConnectOptions {
                        password: Some("wrong-password".into()),
                        ..Default::default()
                    },
                )
                .await;
            assert!(matches!(result, Err(kd_sdk::Error::WrongPassword)));
            let mut retried = viewer
                .connect_lan(
                    &device,
                    kd_sdk::ConnectOptions {
                        password: Some("host-test-password".into()),
                        view_only: true,
                        accept_new_key: true,
                        ..Default::default()
                    },
                )
                .await
                .unwrap();
            assert!(retried.view_only());
            retried.close().await.unwrap();
            host.stop().await.unwrap();
        })
        .await;
}

#[tokio::test]
async fn public_cleartext_is_rejected_without_sending_credentials() {
    let root = tempfile::tempdir().unwrap();
    assert!(matches!(
        AccountClient::new("http://192.0.2.1", root.path()),
        Err(Error::InsecureTransport)
    ));
    let desk = kd_sdk::KubeDesk::builder()
        .data_dir(root.path().join("device"))
        .server("")
        .build()
        .unwrap();
    #[cfg(feature = "agent")]
    assert!(matches!(
        kd_sdk::AgentClient::new(desk, "http://192.0.2.1", "example-token".into()),
        Err(Error::InsecureTransport)
    ));
    #[cfg(not(feature = "agent"))]
    drop(desk);
}
