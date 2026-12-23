extern crate sqlx_storage as sqlx;

use axum::{
    Router,
    body::{Body, to_bytes},
    extract::ConnectInfo,
    http::{HeaderMap, Request, StatusCode},
};
use base64::{Engine, prelude::BASE64_URL_SAFE_NO_PAD};
use kd_crypto::DeviceIdentity;
use kd_proto::v1::{PeerRole, Platform, SessionReport};
use kd_rendezvous::{ControlConnection, Event, ServerPin, Transports, discover_with_pin};
use kd_server::{Config, RunningServer};
use ring::signature::{self, KeyPair};
use serde_json::{Value, json};
use std::{
    sync::{
        Arc,
        atomic::{AtomicUsize, Ordering},
    },
    time::Duration,
};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tower::ServiceExt;

#[path = "api/admin_access.rs"]
mod admin_access;
#[path = "api/device_approval.rs"]
mod device_approval;
#[path = "api/login_links.rs"]
mod login_links;
#[path = "api/login_protection.rs"]
mod login_protection;
#[path = "api/platform.rs"]
mod platform;
#[path = "api/tenants.rs"]
mod tenants;

fn config(dir: &tempfile::TempDir) -> Config {
    Config {
        data_dir: dir.path().into(),
        http_listen: "127.0.0.1:0".parse().unwrap(),
        quic_listen: Some("127.0.0.1:0".parse().unwrap()),
        public_url: "http://127.0.0.1:0".into(),
        ..Config::default()
    }
}

#[test]
fn retention_days_accepts_environment_and_command_line_precedence() {
    let dir = tempfile::tempdir().unwrap();
    kd_server::load_identity(dir.path()).unwrap();
    let run = |days: &str, flags: &[&str]| {
        std::process::Command::new(env!("CARGO_BIN_EXE_kubedesk-server"))
            .arg("--data-dir")
            .arg(dir.path())
            .args(flags)
            .args(["key", "show"])
            .env("KD_RETENTION_DAYS", days)
            .output()
            .unwrap()
    };
    assert!(run("90", &[]).status.success());
    let invalid = run("0", &[]);
    assert!(!invalid.status.success());
    assert!(String::from_utf8_lossy(&invalid.stderr).contains("KD_RETENTION_DAYS"));
    assert!(run("0", &["--retention-days", "30"]).status.success());
}

struct TestServer {
    server: RunningServer,
    router: Router,
    admin: String,
    admin_id: String,
    _dir: tempfile::TempDir,
}
impl TestServer {
    async fn new() -> Self {
        Self::with_config(|_| {}).await
    }
    async fn with_config(configure: impl FnOnce(&mut Config)) -> Self {
        let dir = tempfile::tempdir().unwrap();
        let mut config = config(&dir);
        configure(&mut config);
        kd_server::create_admin(&config, "admin".into(), "admin-test-password".into())
            .await
            .unwrap();
        let server = kd_server::start(config).await.unwrap();
        let router = server.router();
        let (_, login, _) = call(
            &router,
            "POST",
            "/auth/login",
            None,
            Some(json!({"username":"admin","password":"admin-test-password"})),
        )
        .await;
        Self {
            server,
            router,
            admin: login["access_token"].as_str().unwrap().into(),
            admin_id: login["user"]["id"].as_str().unwrap().into(),
            _dir: dir,
        }
    }
    async fn call(
        &self,
        method: &str,
        path: &str,
        body: Option<Value>,
    ) -> (StatusCode, Value, HeaderMap) {
        call(&self.router, method, path, Some(&self.admin), body).await
    }
    async fn user(&self, name: &str) -> (Value, String) {
        let (status,user,_)=self.call("POST","/users",Some(json!({"username":name,"password":"user-test-password","role":"user","display_name":name}))).await;
        assert_eq!(status, StatusCode::CREATED, "{user}");
        let (status, tokens, _) = call(
            &self.router,
            "POST",
            "/auth/login",
            None,
            Some(json!({"username":name,"password":"user-test-password"})),
        )
        .await;
        assert_eq!(status, StatusCode::OK, "{tokens}");
        (user, tokens["access_token"].as_str().unwrap().into())
    }
    async fn device(
        &self,
        name: &str,
    ) -> (
        ControlConnection,
        String,
        tokio::sync::broadcast::Receiver<Event>,
    ) {
        let device =
            connect_control(&self.server, Arc::new(DeviceIdentity::generate().unwrap())).await;
        let events = device.events();
        let id = device
            .register(None, name, Platform::Linux, vec![])
            .await
            .unwrap();
        (device, id, events)
    }
}

async fn connect_control(
    server: &RunningServer,
    identity: Arc<DeviceIdentity>,
) -> ControlConnection {
    let info = discover_with_pin(
        &format!("http://{}", server.http_addr),
        &mut ServerPin::Manual(server.public_key()),
    )
    .await
    .unwrap()
    .0;
    ControlConnection::connect(info, identity, Transports::websocket_only())
        .await
        .unwrap()
}

async fn guest_page(
    router: &Router,
    code: &str,
    languages: &str,
) -> (StatusCode, HeaderMap, String) {
    let response = router
        .clone()
        .oneshot(
            Request::get(format!("/g/{code}"))
                .header("Accept-Language", languages)
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    let (parts, body) = response.into_parts();
    let bytes = to_bytes(body, 32 * 1024).await.unwrap();
    (
        parts.status,
        parts.headers,
        String::from_utf8(bytes.to_vec()).unwrap(),
    )
}

async fn raw(
    router: &Router,
    method: &str,
    path: &str,
    token: Option<&str>,
    body: Option<Value>,
) -> axum::response::Response {
    let mut request = Request::builder()
        .method(method)
        .uri(format!("/api/v1{path}"));
    if let Some(token) = token {
        request = request.header("Authorization", format!("Bearer {token}"));
    }
    if body.is_some() {
        request = request.header("Content-Type", "application/json");
    }
    let mut request = request
        .body(body.map_or_else(Body::empty, |v| Body::from(v.to_string())))
        .unwrap();
    request.extensions_mut().insert(ConnectInfo(
        "127.0.0.1:12345".parse::<std::net::SocketAddr>().unwrap(),
    ));
    router.clone().oneshot(request).await.unwrap()
}
async fn call(
    router: &Router,
    method: &str,
    path: &str,
    token: Option<&str>,
    body: Option<Value>,
) -> (StatusCode, Value, HeaderMap) {
    let response = raw(router, method, path, token, body).await;
    let status = response.status();
    let headers = response.headers().clone();
    let bytes = to_bytes(response.into_body(), 2 * 1024 * 1024)
        .await
        .unwrap();
    let value = if bytes.is_empty() {
        Value::Null
    } else {
        serde_json::from_slice(&bytes)
            .unwrap_or_else(|_| panic!("Non-JSON response: {}", String::from_utf8_lossy(&bytes)))
    };
    (status, value, headers)
}
async fn policy_event(events: &mut tokio::sync::broadcast::Receiver<Event>) -> Value {
    tokio::time::timeout(Duration::from_secs(3), async {
        loop {
            if let Event::PolicyUpdate(policy) = events.recv().await.unwrap() {
                return serde_json::from_str(&policy.policy_json).unwrap();
            }
        }
    })
    .await
    .unwrap()
}
async fn incoming(
    events: &mut tokio::sync::broadcast::Receiver<Event>,
) -> kd_proto::v1::IncomingConnection {
    tokio::time::timeout(Duration::from_secs(3), async {
        loop {
            if let Event::IncomingConnection(value) = events.recv().await.unwrap() {
                return value;
            }
        }
    })
    .await
    .unwrap()
}

#[tokio::test]
async fn auth_rotation_logout_signature_validation_and_public_setup() {
    let fixture = TestServer::new().await;
    let (status, body, headers) = call(
        &fixture.router,
        "POST",
        "/auth/login",
        None,
        Some(json!({"username":"admin","password":"bad"})),
    )
    .await;
    assert_eq!(status, StatusCode::UNAUTHORIZED);
    assert_eq!(body["error"]["code"], "invalid_credentials");
    assert_eq!(headers["cache-control"], "no-store");
    assert_eq!(
        fixture.call("GET", "/setup/status", None).await.1["needs_admin"],
        false
    );
    assert_eq!(
        fixture.call("GET", "/server/info", None).await.1["version"],
        env!("CARGO_PKG_VERSION")
    );
    let (_, tokens, _) = call(
        &fixture.router,
        "POST",
        "/auth/login",
        None,
        Some(json!({"username":"admin","password":"admin-test-password"})),
    )
    .await;
    let access = tokens["access_token"].as_str().unwrap();
    let parts: Vec<_> = access.split('.').collect();
    assert_eq!(
        serde_json::from_slice::<Value>(&BASE64_URL_SAFE_NO_PAD.decode(parts[0]).unwrap()).unwrap()
            ["alg"],
        "EdDSA"
    );
    signature::UnparsedPublicKey::new(&signature::ED25519, fixture.server.public_key().as_bytes())
        .verify(
            format!("{}.{}", parts[0], parts[1]).as_bytes(),
            &BASE64_URL_SAFE_NO_PAD.decode(parts[2]).unwrap(),
        )
        .unwrap();
    assert_eq!(tokens["expires_in"], 900);
    let request = json!({"refresh_token":tokens["refresh_token"]});
    let (a, b) = tokio::join!(
        call(
            &fixture.router,
            "POST",
            "/auth/refresh",
            None,
            Some(request.clone())
        ),
        call(
            &fixture.router,
            "POST",
            "/auth/refresh",
            None,
            Some(request)
        )
    );
    assert_eq!(
        [a.0, b.0].iter().filter(|s| **s == StatusCode::OK).count(),
        1
    );
    assert_eq!(
        [a.0, b.0]
            .iter()
            .filter(|s| **s == StatusCode::UNAUTHORIZED)
            .count(),
        1
    );
    let next = if a.0 == StatusCode::OK { a.1 } else { b.1 };
    assert_ne!(next["refresh_token"], tokens["refresh_token"]);
    assert_eq!(
        call(
            &fixture.router,
            "POST",
            "/auth/logout",
            next["access_token"].as_str(),
            Some(json!({"refresh_token":next["refresh_token"]}))
        )
        .await
        .0,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        call(
            &fixture.router,
            "POST",
            "/auth/refresh",
            None,
            Some(json!({"refresh_token":next["refresh_token"]}))
        )
        .await
        .0,
        StatusCode::UNAUTHORIZED
    );
    let mut invalid = access.to_string();
    invalid.push('x');
    assert_eq!(
        call(&fixture.router, "GET", "/auth/me", Some(&invalid), None)
            .await
            .0,
        StatusCode::UNAUTHORIZED
    );
    let (status, error, _) = call(
        &fixture.router,
        "POST",
        "/auth/login",
        None,
        Some(json!({"username":[],"password":"x"})),
    )
    .await;
    assert_eq!(status, StatusCode::UNPROCESSABLE_ENTITY);
    assert_eq!(error["error"]["code"], "invalid_request");
    fixture.server.shutdown().await.unwrap();
}

fn totp(secret: &str, offset: i64) -> String {
    let mut bytes = Vec::new();
    let mut accumulator = 0u32;
    let mut bits = 0;
    for c in secret.bytes() {
        let n = b"ABCDEFGHIJKLMNOPQRSTUVWXYZ234567"
            .iter()
            .position(|b| *b == c)
            .unwrap();
        accumulator = (accumulator << 5) | n as u32;
        bits += 5;
        if bits >= 8 {
            bits -= 8;
            bytes.push((accumulator >> bits) as u8)
        }
    }
    let step = time::OffsetDateTime::now_utc().unix_timestamp() / 30 + offset;
    let tag = ring::hmac::sign(
        &ring::hmac::Key::new(ring::hmac::HMAC_SHA1_FOR_LEGACY_USE_ONLY, &bytes),
        &step.to_be_bytes(),
    );
    let data = tag.as_ref();
    let index = (data[19] & 15) as usize;
    let number = u32::from_be_bytes(data[index..index + 4].try_into().unwrap()) & 0x7fffffff;
    format!("{:06}", number % 1_000_000)
}
#[tokio::test]
async fn totp_setup_enable_login_disable_and_replay_rejection() {
    let fixture = TestServer::new().await;
    let (_, token) = fixture.user("two-step").await;
    let (status, setup, _) = call(
        &fixture.router,
        "POST",
        "/auth/totp/setup",
        Some(&token),
        None,
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    let secret = setup["secret"].as_str().unwrap();
    assert!(
        setup["otpauth_url"]
            .as_str()
            .unwrap()
            .starts_with("otpauth://totp/")
    );
    let code = totp(secret, -1);
    assert_eq!(
        call(
            &fixture.router,
            "POST",
            "/auth/totp/enable",
            Some(&token),
            Some(json!({"code":code}))
        )
        .await
        .0,
        StatusCode::NO_CONTENT
    );
    let login = json!({"username":"two-step","password":"user-test-password"});
    let result = call(
        &fixture.router,
        "POST",
        "/auth/login",
        None,
        Some(login.clone()),
    )
    .await;
    assert_eq!(result.1["error"]["code"], "totp_required");
    let mut with_code = login.clone();
    with_code["totp"] = json!(code);
    assert_eq!(
        call(
            &fixture.router,
            "POST",
            "/auth/login",
            None,
            Some(with_code.clone())
        )
        .await
        .0,
        StatusCode::UNAUTHORIZED
    );
    with_code["totp"] = json!(totp(secret, 0));
    let (status, tokens, _) = call(
        &fixture.router,
        "POST",
        "/auth/login",
        None,
        Some(with_code.clone()),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{tokens}");
    let (status, user, _) = call(
        &fixture.router,
        "GET",
        "/auth/me",
        tokens["access_token"].as_str(),
        None,
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{user}");
    assert_eq!(user["admin_trusted"], true);
    assert_eq!(
        call(
            &fixture.router,
            "POST",
            "/auth/login",
            None,
            Some(with_code)
        )
        .await
        .0,
        StatusCode::UNAUTHORIZED
    );
    assert_eq!(
        call(
            &fixture.router,
            "POST",
            "/auth/totp/disable",
            tokens["access_token"].as_str(),
            Some(json!({"code":totp(secret,1)}))
        )
        .await
        .0,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        call(&fixture.router, "POST", "/auth/login", None, Some(login))
            .await
            .0,
        StatusCode::OK
    );
    fixture.server.shutdown().await.unwrap();
}

#[tokio::test]
async fn concurrent_password_attempts_stop_at_the_captcha_threshold() {
    let fixture = TestServer::new().await;
    // Submit the entire burst before waiting for individual password hashes.
    // Slow verification must not space the attempts across rate-limit windows.
    let replies = futures::future::join_all((0..11).map(|_| {
        call(
            &fixture.router,
            "POST",
            "/auth/login",
            None,
            Some(json!({"username":"absent","password":"bad"})),
        )
    }))
    .await;
    let (invalid, challenged): (Vec<_>, Vec<_>) = replies
        .into_iter()
        .partition(|(status, _, _)| *status == StatusCode::UNAUTHORIZED);
    assert_eq!(invalid.len(), 3);
    assert_eq!(challenged.len(), 8);
    for (status, body, _) in challenged {
        assert_eq!(status, StatusCode::FORBIDDEN);
        assert_eq!(body["error"]["code"], "captcha_required");
    }
    assert_eq!(
        fixture.call("POST", "/auth/qr/start", None).await.0,
        StatusCode::OK
    );
    let qr = fixture.call("POST", "/auth/qr/start", None).await.1;
    assert_eq!(
        fixture
            .call(
                "GET",
                &format!("/auth/qr/{}", qr["qr_id"].as_str().unwrap()),
                None
            )
            .await
            .1["status"],
        "pending"
    );
    assert_eq!(
        fixture.call("GET", "/auth/qr/missing", None).await.1["status"],
        "expired"
    );
    fixture.server.shutdown().await.unwrap();
}

#[tokio::test]
async fn owned_device_can_publish_a_claim_code_and_keep_using_control() {
    let fixture = TestServer::new().await;
    let (host, id, mut events) = fixture.device("Example host").await;
    let (peer, peer_id, _) = fixture.device("Example peer").await;
    let code = "example-device-claim-code";
    host.publish_claim_code(code.into()).await.unwrap();
    let (status, claimed, _) = fixture
        .call(
            "POST",
            &format!("/devices/{id}/claim"),
            Some(json!({"code":code})),
        )
        .await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(claimed["owner"]["id"], fixture.admin_id);

    let mut status = host.status();
    assert!(matches!(
        *status.borrow_and_update(),
        kd_rendezvous::ControlStatus::Connected(_)
    ));
    host.publish_claim_code("another-device-claim-code".into())
        .await
        .unwrap();

    let plan = peer.connect_request(&id, vec![]).await.unwrap();
    let invitation = incoming(&mut events).await;
    assert_eq!(invitation.token, plan.token);
    assert_eq!(invitation.controller_id, peer_id);
    host.connect_request(&peer_id, vec![]).await.unwrap();
    assert!(
        !status.has_changed().unwrap(),
        "the host control link changed"
    );
    fixture.server.shutdown().await.unwrap();
}

#[tokio::test]
async fn invalid_claim_code_length_disconnects_control() {
    let fixture = TestServer::new().await;
    for length in [5, 129] {
        let (host, _, _) = fixture.device("Example host").await;
        assert!(matches!(
            host.publish_claim_code("x".repeat(length)).await,
            Err(kd_rendezvous::Error::Disconnected)
        ));
    }
    fixture.server.shutdown().await.unwrap();
}

#[tokio::test]
async fn releasing_an_owned_device_keeps_it_online_and_audits_the_owner() {
    let fixture = TestServer::new().await;
    let (owner, owner_token) = fixture.user("owner").await;
    let (_, other_token) = fixture.user("other").await;
    let (host, id, _) = fixture.device("Example host").await;
    let device = format!("/devices/{id}");
    let claim = format!("{device}/claim");
    let release = format!("{device}/release");
    let code = "sample-device-claim-code";
    host.publish_claim_code(code.into()).await.unwrap();

    let mut db = <sqlx::SqliteConnection as sqlx::Connection>::connect_with(
        &sqlx::sqlite::SqliteConnectOptions::new()
            .filename(fixture._dir.path().join("devices.sqlite3")),
    )
    .await
    .unwrap();
    sqlx::query("UPDATE devices SET claim_expires_at = 1 WHERE id = ?")
        .bind(&id)
        .execute(&mut db)
        .await
        .unwrap();
    assert_eq!(
        call(
            &fixture.router,
            "POST",
            &claim,
            Some(&owner_token),
            Some(json!({"code":code}))
        )
        .await
        .0,
        StatusCode::BAD_REQUEST
    );
    let fresh = "fresh-device-claim-code";
    host.publish_claim_code(fresh.into()).await.unwrap();
    let (status, claimed, _) = call(
        &fixture.router,
        "POST",
        &claim,
        Some(&owner_token),
        Some(json!({"code":fresh})),
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(claimed["owner"]["id"], owner["id"]);
    assert_eq!(
        call(
            &fixture.router,
            "POST",
            &claim,
            Some(&other_token),
            Some(json!({"code":""}))
        )
        .await
        .0,
        StatusCode::CONFLICT
    );
    assert_eq!(
        call(&fixture.router, "POST", &release, None, None).await.0,
        StatusCode::UNAUTHORIZED
    );
    for token in [&other_token, &fixture.admin] {
        assert_eq!(
            call(&fixture.router, "POST", &release, Some(token), None)
                .await
                .0,
            StatusCode::NOT_FOUND
        );
    }
    assert_eq!(
        call(&fixture.router, "POST", &release, Some(&owner_token), None)
            .await
            .0,
        StatusCode::NO_CONTENT
    );
    let (status, released, _) = fixture.call("GET", &device, None).await;
    assert_eq!(status, StatusCode::OK);
    assert!(released["owner"].is_null());
    for field in ["id", "name", "fingerprint", "online", "pending_approval"] {
        assert_eq!(released[field], claimed[field]);
    }
    assert_eq!(
        call(&fixture.router, "GET", &device, Some(&owner_token), None)
            .await
            .0,
        StatusCode::NOT_FOUND
    );
    assert_eq!(
        call(
            &fixture.router,
            "POST",
            &claim,
            Some(&owner_token),
            Some(json!({"code":fresh}))
        )
        .await
        .0,
        StatusCode::BAD_REQUEST
    );
    let (status, audit, _) = fixture
        .call(
            "GET",
            &format!("/audit?type=admin_action&device_id={id}"),
            None,
        )
        .await;
    assert_eq!(status, StatusCode::OK);
    let events = audit["items"].as_array().unwrap();
    assert_eq!(events.len(), 2);
    for action in ["device_claimed", "device_released"] {
        let event = events
            .iter()
            .find(|event| event["detail"]["action"] == action)
            .unwrap();
        assert_eq!(event["device_id"], id);
        assert_eq!(event["actor"]["user_id"], owner["id"]);
        assert!(event["detail"].get("code").is_none());
    }
    fixture.server.shutdown().await.unwrap();
}

#[tokio::test]
async fn devices_ownership_claim_filters_tags_pagination_and_unbind() {
    let fixture = TestServer::new().await;
    let (alice, alice_token) = fixture.user("alice").await;
    let (bob, bob_token) = fixture.user("bob").await;
    let (device, id, _) = fixture.device("Alpha").await;
    let (other, other_id, _) = fixture.device("Beta").await;
    device.publish_claim_code("12345678".into()).await.unwrap();
    let claim_path = format!("/devices/{id}/claim");
    assert_eq!(
        call(
            &fixture.router,
            "POST",
            &claim_path,
            Some(&alice_token),
            Some(json!({"code":"87654321"}))
        )
        .await
        .0,
        StatusCode::BAD_REQUEST
    );
    assert_eq!(
        call(
            &fixture.router,
            "POST",
            &claim_path,
            Some(&alice_token),
            Some(json!({"code":"12345678"}))
        )
        .await
        .0,
        StatusCode::OK
    );
    assert_eq!(
        call(
            &fixture.router,
            "POST",
            &claim_path,
            Some(&bob_token),
            Some(json!({"code":"12345678"}))
        )
        .await
        .0,
        StatusCode::CONFLICT
    );
    let path = format!("/devices/{id}");
    let (status, item, _) = call(
        &fixture.router,
        "PATCH",
        &path,
        Some(&alice_token),
        Some(json!({"alias":"Home","tags":["home","home"]})),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{item}");
    assert_eq!(item["tags"], json!(["home"]));
    assert_eq!(item["owner"]["id"], alice["id"]);
    assert!(item["online"].as_bool().unwrap());
    assert_eq!(
        call(&fixture.router, "GET", &path, Some(&bob_token), None)
            .await
            .0,
        StatusCode::NOT_FOUND
    );
    assert_eq!(
        call(
            &fixture.router,
            "PATCH",
            &path,
            Some(&alice_token),
            Some(json!({"owner_id":bob["id"]}))
        )
        .await
        .0,
        StatusCode::FORBIDDEN
    );
    assert_eq!(
        fixture
            .call(
                "PATCH",
                &format!("/devices/{other_id}"),
                Some(json!({"owner_id":bob["id"],"tags":["work"]}))
            )
            .await
            .0,
        StatusCode::OK
    );
    let (_, list, _) = call(&fixture.router, "GET", "/devices", Some(&alice_token), None).await;
    assert_eq!(list["items"].as_array().unwrap().len(), 1);
    assert_eq!(
        call(&fixture.router, "GET", "/tags", Some(&alice_token), None)
            .await
            .1,
        json!([{"tag":"home","count":1}])
    );
    let (_, list, _) = fixture
        .call(
            "GET",
            "/devices?limit=1&sort=name&order=desc&online=true",
            None,
        )
        .await;
    assert_eq!(list["items"][0]["id"], other_id);
    let cursor = list["next_cursor"].as_str().unwrap();
    let (_, next, _) = fixture
        .call(
            "GET",
            &format!("/devices?limit=1&sort=name&order=desc&online=true&cursor={cursor}"),
            None,
        )
        .await;
    assert_eq!(next["items"][0]["id"], id);
    assert!(next["next_cursor"].is_null());
    assert_eq!(
        fixture
            .call(
                "GET",
                &format!(
                    "/devices?tag=home&q=Home&owner_id={}",
                    alice["id"].as_str().unwrap()
                ),
                None
            )
            .await
            .1["items"]
            .as_array()
            .unwrap()
            .len(),
        1
    );
    assert_eq!(
        fixture.call("GET", "/devices?sort=sql", None).await.0,
        StatusCode::BAD_REQUEST
    );
    assert_eq!(
        fixture
            .call("GET", "/tags?sort=tag&order=desc", None)
            .await
            .1[0]["tag"],
        "work"
    );
    assert_eq!(
        fixture
            .call("GET", "/tags?sort=count&order=asc", None)
            .await
            .1[0]["tag"],
        "home"
    );
    assert_eq!(
        fixture.call("GET", "/tags?sort=invalid", None).await.0,
        StatusCode::BAD_REQUEST
    );
    assert_eq!(
        fixture.call("GET", "/devices?online=maybe", None).await.0,
        StatusCode::BAD_REQUEST
    );
    assert_eq!(
        call(&fixture.router, "DELETE", &path, Some(&alice_token), None)
            .await
            .0,
        StatusCode::FORBIDDEN
    );
    assert_eq!(
        fixture.call("DELETE", &path, None).await.0,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        fixture.call("GET", &path, None).await.0,
        StatusCode::NOT_FOUND
    );
    drop(device);
    drop(other);
    fixture.server.shutdown().await.unwrap();
}

#[tokio::test]
async fn users_groups_address_book_shares_entries_and_revocation() {
    let fixture = TestServer::new().await;
    let (alice, a) = fixture.user("alice").await;
    let (bob, b) = fixture.user("bob").await;
    assert_eq!(
        call(&fixture.router, "GET", "/users", Some(&a), None)
            .await
            .0,
        StatusCode::FORBIDDEN
    );
    assert_eq!(
        fixture
            .call(
                "GET",
                &format!("/users/{}", alice["id"].as_str().unwrap()),
                None
            )
            .await
            .1["username"],
        "alice"
    );
    let (_, group, _) = fixture
        .call(
            "POST",
            "/groups",
            Some(json!({"name":"Team","description":"Devices"})),
        )
        .await;
    let group_path = format!("/groups/{}", group["id"].as_str().unwrap());
    assert_eq!(
        fixture
            .call("PATCH", &group_path, Some(json!({"description":"Updated"})))
            .await
            .1["description"],
        "Updated"
    );
    assert_eq!(
        fixture
            .call("GET", "/groups?sort=device_count", None)
            .await
            .1["items"][0]["device_count"],
        0
    );
    let (status, book, _) = call(
        &fixture.router,
        "POST",
        "/address-books",
        Some(&a),
        Some(json!({"name":"Shared","shared_with":[bob["id"]]})),
    )
    .await;
    assert_eq!(status, StatusCode::CREATED, "{book}");
    let path = format!("/address-books/{}", book["id"].as_str().unwrap());
    assert_eq!(
        call(&fixture.router, "GET", "/address-books", Some(&b), None)
            .await
            .1["items"]
            .as_array()
            .unwrap()
            .len(),
        1
    );
    assert!(
        fixture.call("GET", "/address-books", None).await.1["items"]
            .as_array()
            .unwrap()
            .is_empty()
    );
    assert_eq!(
        call(
            &fixture.router,
            "PATCH",
            &path,
            Some(&b),
            Some(json!({"name":"No"}))
        )
        .await
        .0,
        StatusCode::NOT_FOUND
    );
    let entry_path = format!("{path}/entries");
    let (device, device_id, _) = fixture.device("Desk").await;
    assert_eq!(
        fixture
            .call(
                "PATCH",
                &format!("/devices/{device_id}"),
                Some(json!({"owner_id":alice["id"]}))
            )
            .await
            .0,
        StatusCode::OK
    );
    let (status, entry, _) = call(
        &fixture.router,
        "POST",
        &entry_path,
        Some(&a),
        Some(json!({"device_id":device_id,"alias":"Desk","tags":["home"],"note":"Use approval"})),
    )
    .await;
    assert_eq!(status, StatusCode::CREATED);
    assert!(entry["password_hint"].is_null());
    assert_eq!(entry["online"], true);
    assert_eq!(entry["platform"], "linux");
    assert_eq!(entry["device_name"], "Desk");
    let item_path = format!("{entry_path}/{}", entry["id"].as_str().unwrap());
    let (_, updated, _) = call(
        &fixture.router,
        "PATCH",
        &item_path,
        Some(&a),
        Some(json!({"note":"Changed"})),
    )
    .await;
    assert_eq!(updated["note"], "Changed");
    assert_eq!(updated["platform"], "linux");
    assert_eq!(updated["device_name"], "Desk");
    let (_, viewed, _) = call(&fixture.router, "GET", &entry_path, Some(&b), None).await;
    assert_eq!(viewed["items"].as_array().unwrap().len(), 1);
    assert_eq!(viewed["items"][0]["device_id"], device_id);
    assert_eq!(viewed["items"][0]["online"], Value::Null);
    assert_eq!(viewed["items"][0]["platform"], Value::Null);
    assert_eq!(viewed["items"][0]["device_name"], Value::Null);
    device.disconnect();
    tokio::time::timeout(Duration::from_secs(5), async {
        loop {
            let (_, listed, _) = call(&fixture.router, "GET", &entry_path, Some(&a), None).await;
            if listed["items"][0]["online"] == false {
                assert_eq!(listed["items"][0]["platform"], "linux");
                assert_eq!(listed["items"][0]["device_name"], "Desk");
                break;
            }
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
    })
    .await
    .unwrap();
    assert_eq!(
        call(&fixture.router, "DELETE", &item_path, Some(&b), None)
            .await
            .0,
        StatusCode::NOT_FOUND
    );
    assert_eq!(
        call(
            &fixture.router,
            "POST",
            &entry_path,
            Some(&a),
            Some(json!({"device_id":"device_01","password":"never-store"}))
        )
        .await
        .0,
        StatusCode::UNPROCESSABLE_ENTITY
    );
    assert_eq!(
        call(&fixture.router, "DELETE", &item_path, Some(&a), None)
            .await
            .0,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        call(
            &fixture.router,
            "PATCH",
            &path,
            Some(&a),
            Some(json!({"shared_with":[]}))
        )
        .await
        .0,
        StatusCode::OK
    );
    assert!(
        call(&fixture.router, "GET", "/address-books", Some(&b), None)
            .await
            .1["items"]
            .as_array()
            .unwrap()
            .is_empty()
    );
    assert_eq!(
        call(&fixture.router, "DELETE", &path, Some(&a), None)
            .await
            .0,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        fixture.call("DELETE", &group_path, None).await.0,
        StatusCode::NO_CONTENT
    );
    let user_path = format!("/users/{}", alice["id"].as_str().unwrap());
    assert_eq!(
        fixture
            .call("PATCH", &user_path, Some(json!({"disabled":true})))
            .await
            .0,
        StatusCode::OK
    );
    assert_eq!(
        call(&fixture.router, "GET", "/auth/me", Some(&a), None)
            .await
            .0,
        StatusCode::UNAUTHORIZED
    );
    assert_eq!(
        fixture.call("DELETE", &user_path, None).await.0,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        fixture
            .call("DELETE", &format!("/users/{}", fixture.admin_id), None)
            .await
            .0,
        StatusCode::CONFLICT
    );
    fixture.server.shutdown().await.unwrap();
}

const NEARBY_PERMISSIONS: [&str; 4] = ["cast_send", "cast_receive", "second_screen", "kvm"];

#[tokio::test]
async fn policy_overrides_deletion_and_live_device_push() {
    let fixture = TestServer::new().await;
    let (device, id, mut events) = fixture.device("Policy device").await;
    let initial = policy_event(&mut events).await;
    assert_eq!(initial["require_approval"], false);
    assert_eq!(initial["fraud_warnings"], true);
    assert_eq!(initial["permissions"]["voice"], false);
    assert_eq!(initial["permissions"]["camera"], false);
    for key in NEARBY_PERMISSIONS {
        assert_eq!(initial["permissions"][key], true, "{key}");
    }
    let (status, value, _) = fixture.call("GET", "/policies/global", None).await;
    assert_eq!((status, value), (StatusCode::OK, initial.clone()));
    let (_, group, _) = fixture
        .call(
            "POST",
            "/groups",
            Some(json!({"name":"Restricted","description":""})),
        )
        .await;
    let group_id = group["id"].as_str().unwrap();
    assert_eq!(
        fixture
            .call(
                "PATCH",
                &format!("/devices/{id}"),
                Some(json!({"group_id":group_id})),
            )
            .await
            .0,
        StatusCode::OK
    );
    assert_eq!(policy_event(&mut events).await, initial);
    let path = format!("/policies/groups/{group_id}");
    assert_eq!(
        fixture.call("GET", &path, None).await.0,
        StatusCode::NOT_FOUND
    );
    let mut policy = initial.clone();
    policy["require_approval"] = json!(true);
    policy["fraud_warnings"] = json!(false);
    policy["recording"] = json!("always");
    policy["permissions"]["voice"] = json!(true);
    policy["permissions"]["camera"] = json!(true);
    policy["permissions"]["cast_send"] = json!(false);
    policy["permissions"]["second_screen"] = json!(false);
    assert_eq!(
        fixture.call("PUT", &path, Some(policy.clone())).await.0,
        StatusCode::OK
    );
    assert_eq!(policy_event(&mut events).await, policy);
    assert_eq!(fixture.call("GET", &path, None).await.1, policy);

    let mut global = initial.clone();
    global["fraud_warnings"] = json!(false);
    global["permissions"]["cast_receive"] = json!(false);
    global["permissions"]["kvm"] = json!(false);
    let (status, value, _) = fixture
        .call("PUT", "/policies/global", Some(global.clone()))
        .await;
    assert_eq!((status, value), (StatusCode::OK, global.clone()));
    assert_eq!(policy_event(&mut events).await, policy);

    assert_eq!(
        fixture.call("DELETE", &path, None).await.0,
        StatusCode::NO_CONTENT
    );
    assert_eq!(policy_event(&mut events).await, global);
    assert_eq!(
        fixture.call("GET", &path, None).await.0,
        StatusCode::NOT_FOUND
    );
    let mut old_policy = global.clone();
    old_policy.as_object_mut().unwrap().remove("fraud_warnings");
    let permissions = old_policy["permissions"].as_object_mut().unwrap();
    for key in NEARBY_PERMISSIONS {
        permissions.remove(key);
    }
    assert_eq!(
        fixture
            .call("PUT", "/policies/global", Some(old_policy))
            .await
            .0,
        StatusCode::OK
    );
    assert_eq!(policy_event(&mut events).await, initial);
    let mut invalid = policy.clone();
    invalid["recording"] = json!("invalid");
    assert_eq!(
        fixture
            .call("PUT", "/policies/global", Some(invalid))
            .await
            .0,
        StatusCode::BAD_REQUEST
    );
    let (status, audit, _) = fixture
        .call("GET", "/audit?type=policy_changed", None)
        .await;
    assert_eq!(status, StatusCode::OK);
    let events = audit["items"].as_array().unwrap();
    assert_eq!(events.len(), 4);
    for detail in [
        json!({"group_id":group_id,"policy":policy,"ip":"127.0.0.1"}),
        json!({"group_id":null,"policy":global,"ip":"127.0.0.1"}),
        json!({"group_id":group_id,"inherit_global":true,"ip":"127.0.0.1"}),
        json!({"group_id":null,"policy":initial,"ip":"127.0.0.1"}),
    ] {
        assert!(
            events.iter().any(|event| {
                event["type"] == "policy_changed"
                    && event["actor"]["user_id"] == fixture.admin_id
                    && event["detail"] == detail
            }),
            "missing audit detail: {detail}"
        );
    }
    drop(device);
    fixture.server.shutdown().await.unwrap();
}

#[tokio::test]
async fn controller_registration_can_connect_without_being_listed_or_reachable() {
    let fixture = TestServer::new().await;
    let (host, host_id, mut events) = fixture.device("Example device").await;
    let (controller, controller_id, _) = fixture.device("Example device").await;
    controller
        .register_controller(
            Some(controller_id.clone()),
            "Example device",
            Platform::Windows,
            vec![],
        )
        .await
        .unwrap();
    let (_, listed, _) = fixture.call("GET", "/devices", None).await;
    let items = listed["items"].as_array().unwrap();
    assert_eq!(items.len(), 1);
    assert_eq!(items[0]["id"], host_id);
    assert_eq!(items[0]["online"], true);

    let plan = controller.connect_request(&host_id, vec![]).await.unwrap();
    let incoming = tokio::time::timeout(Duration::from_secs(5), async {
        loop {
            if let Event::IncomingConnection(incoming) = events.recv().await.unwrap() {
                break incoming;
            }
        }
    })
    .await
    .unwrap();
    assert_eq!(plan.token, incoming.token);
    assert_eq!(incoming.controller_id, controller_id);
    assert!(matches!(
        host.connect_request(&controller_id, vec![]).await,
        Err(kd_rendezvous::Error::ConnectRejected(
            kd_proto::v1::ConnectErrorCode::Offline
        ))
    ));
    drop(controller);
    drop(host);
    fixture.server.shutdown().await.unwrap();
}

#[tokio::test]
async fn incoming_connection_tells_whether_the_controller_account_owns_the_device() {
    let fixture = TestServer::new().await;
    let (alice, alice_token) = fixture.user("alice").await;
    let (bob, _) = fixture.user("bob").await;
    let (_host, host_id, mut events) = fixture.device("Studio").await;
    let (controller, controller_id, _) = fixture.device("Laptop").await;
    let assign = async |id: &str, owner: &Value| {
        let (status, body, _) = fixture
            .call(
                "PATCH",
                &format!("/devices/{id}"),
                Some(json!({"owner_id":owner})),
            )
            .await;
        assert_eq!(status, StatusCode::OK, "{body}");
    };

    for (host_owner, controller_owner, expected) in [
        (&Value::Null, &Value::Null, false),
        (&alice["id"], &Value::Null, false),
        (&alice["id"], &bob["id"], false),
        (&alice["id"], &alice["id"], true),
    ] {
        assign(&host_id, host_owner).await;
        assign(&controller_id, controller_owner).await;
        controller.connect_request(&host_id, vec![]).await.unwrap();
        assert_eq!(
            incoming(&mut events).await.controller_owns_device,
            expected,
            "host owner {host_owner}, controller owner {controller_owner}"
        );
    }

    // A connection code created by the owner does not make its holder the owner.
    assign(&controller_id, &bob["id"]).await;
    let (status, code, _) = call(
        &fixture.router,
        "POST",
        "/integrations/sessions",
        Some(&alice_token),
        Some(json!({"device_id":host_id,"scopes":["view"],"ttl_seconds":60})),
    )
    .await;
    assert_eq!(status, StatusCode::CREATED, "{code}");
    controller
        .connect_request_with_code(
            &host_id,
            vec![],
            code["connect_code"].as_str().unwrap().into(),
        )
        .await
        .unwrap();
    let invitation = incoming(&mut events).await;
    assert!(invitation.server_authorized);
    assert!(!invitation.controller_owns_device);
    fixture.server.shutdown().await.unwrap();
}

async fn termination_event(events: &mut tokio::sync::broadcast::Receiver<Event>, id: &str) {
    tokio::time::timeout(Duration::from_secs(5), async {
        loop {
            if let Event::TerminateSession(message) = events.recv().await.unwrap() {
                assert_eq!(message.session_id, id);
                assert_eq!(message.reason, "administrator");
                break;
            }
        }
    })
    .await
    .unwrap();
}

async fn relay_marker(a: &dyn kd_transport::Link, b: &dyn kd_transport::Link) {
    let outgoing = async {
        let (mut send, mut recv) = a.open_stream().await.unwrap();
        send.write_all(b"termination marker").await.unwrap();
        send.shutdown().await.unwrap();
        let mut echo = Vec::new();
        recv.read_to_end(&mut echo).await.unwrap();
        assert_eq!(echo, b"termination marker");
    };
    let incoming = async {
        let (mut send, mut recv) = b.accept_stream().await.unwrap();
        let mut data = Vec::new();
        recv.read_to_end(&mut data).await.unwrap();
        send.write_all(&data).await.unwrap();
        send.shutdown().await.unwrap();
    };
    tokio::time::timeout(Duration::from_secs(2), async {
        tokio::join!(outgoing, incoming);
    })
    .await
    .unwrap();
}

#[tokio::test]
async fn relay_termination_waits_for_ended_report_or_grace_timeout() {
    let fixture = TestServer::new().await;
    let (device, id, mut events) = fixture.device("Controlled").await;
    let (controller, _, mut controller_events) = fixture.device("Controller").await;
    for acknowledge in [true, false] {
        let plan = controller.connect_request(&id, vec![]).await.unwrap();
        let _ = incoming(&mut events).await;
        let other = controller.connect_request(&id, vec![]).await.unwrap();
        let _ = incoming(&mut events).await;
        let (a, b) = tokio::join!(
            device.relay_bind(&plan.token, PeerRole::Device),
            controller.relay_bind(&plan.token, PeerRole::Controller)
        );
        let (a, b) = (a.unwrap(), b.unwrap());
        let path = format!("/sessions/{}/terminate", plan.session_id);
        let started = tokio::time::Instant::now();
        let terminate = fixture.call("POST", &path, None);
        let peer = async {
            termination_event(&mut events, &plan.session_id).await;
            termination_event(&mut controller_events, &plan.session_id).await;
            // Neither an in-progress report nor another session's ended report
            // permits disconnecting this relay.
            device
                .report_session(SessionReport {
                    session_id: plan.session_id.clone(),
                    ended: false,
                    path: "relay".into(),
                    bytes: 0,
                    ..Default::default()
                })
                .await
                .unwrap();
            device
                .report_session(SessionReport {
                    session_id: other.session_id.clone(),
                    ended: true,
                    path: "direct".into(),
                    bytes: 0,
                    ..Default::default()
                })
                .await
                .unwrap();
            relay_marker(&*a, &*b).await;
            assert!(
                tokio::time::timeout(Duration::from_millis(100), a.closed())
                    .await
                    .is_err()
            );
            if acknowledge {
                device
                    .report_session(SessionReport {
                        session_id: plan.session_id.clone(),
                        ended: true,
                        path: "relay".into(),
                        bytes: 0,
                        ..Default::default()
                    })
                    .await
                    .unwrap();
            }
        };
        let ((status, _, _), ()) = tokio::time::timeout(Duration::from_secs(6), async {
            tokio::join!(terminate, peer)
        })
        .await
        .unwrap();
        assert_eq!(status, StatusCode::NO_CONTENT);
        if acknowledge {
            assert!(started.elapsed() < Duration::from_secs(3));
        } else {
            assert!(started.elapsed() >= Duration::from_secs(3));
        }
        tokio::time::timeout(Duration::from_secs(1), async {
            tokio::join!(a.closed(), b.closed());
        })
        .await
        .unwrap();
        let (_, sessions, _) = fixture.call("GET", "/sessions", None).await;
        let session = sessions["items"]
            .as_array()
            .unwrap()
            .iter()
            .find(|s| s["id"] == plan.session_id)
            .unwrap();
        assert!(!session["ended_at"].is_null());
    }
    drop(device);
    drop(controller);
    fixture.server.shutdown().await.unwrap();
}

#[tokio::test]
async fn guest_landing_uses_the_published_origin_and_optional_download() {
    let fixture = TestServer::with_config(|config| {
        config.guest_download_url =
            Some("https://example.com/download?platform=desktop&source=guest".into());
    })
    .await;
    let (device, id, _) = fixture.device("Controlled").await;
    let (_, mut settings, _) = fixture.call("GET", "/settings", None).await;
    settings["public_url"] = json!("https://example.com/");
    assert_eq!(
        fixture.call("PUT", "/settings", Some(settings)).await.0,
        StatusCode::OK
    );
    let (status, share, _) = fixture
        .call(
            "POST",
            "/integrations/sessions",
            Some(json!({"device_id":id,"scopes":["view"],"ttl_seconds":60})),
        )
        .await;
    assert_eq!(status, StatusCode::CREATED);
    let code = share["connect_code"].as_str().unwrap();
    assert_eq!(BASE64_URL_SAFE_NO_PAD.decode(code).unwrap().len(), 32);
    assert_eq!(share["guest_link"], format!("https://example.com/g/{code}"));

    let (status, headers, html) = guest_page(&fixture.router, code, "en;q=0.4, zh-CN;q=0.9").await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(headers["content-language"], "zh");
    assert_eq!(headers["cache-control"], "no-store");
    assert_eq!(headers["referrer-policy"], "no-referrer");
    assert!(
        headers["content-security-policy"]
            .to_str()
            .unwrap()
            .contains("script-src 'sha256-")
    );
    assert!(html.contains("用 KubeDesk 打开"));
    // The header mark is the pixel icon, drawn inline with its own gradient.
    assert!(html.contains(
        r#"<div class="brand"><svg aria-hidden="true" focusable="false" viewBox="0 0 16 16""#
    ));
    assert!(html.contains(r##"fill="url(#plate)""##));
    assert!(html.contains(&format!(
        "kubedesk://guest?server=https%3A%2F%2Fexample.com&amp;id={id}&amp;code={code}"
    )));
    assert!(html.contains(&format!("/web/?guest={code}")));
    assert!(html.contains("https://example.com/download?platform=desktop&amp;source=guest"));
    assert!(html.contains("下载 KubeDesk"));
    let (_, headers, html) = guest_page(&fixture.router, code, "en-GB, zh;q=0.5").await;
    assert_eq!(headers["content-language"], "en");
    assert!(html.contains("Connect in your browser"));
    drop(device);
    fixture.server.shutdown().await.unwrap();
}

#[tokio::test]
async fn one_use_codes_direct_reports_relay_bytes_and_termination_end_to_end() {
    let fixture = TestServer::new().await;
    let (device, id, mut events) = fixture.device("Controlled").await;
    let (controller, controller_id, mut controller_events) = fixture.device("Controller").await;
    let (_, code, _) = fixture
        .call(
            "POST",
            "/integrations/sessions",
            Some(json!({"device_id":id,"scopes":["view","input"],"ttl_seconds":60})),
        )
        .await;
    let code = code["connect_code"].as_str().unwrap().to_owned();
    let (status, _, html) = guest_page(&fixture.router, &code, "en").await;
    assert_eq!(status, StatusCode::OK);
    assert!(!html.contains("Download KubeDesk"));
    let path = format!("/integrations/sessions/{code}");
    let resolved = call(&fixture.router, "GET", &path, None, None).await;
    assert_eq!(resolved.0, StatusCode::OK);
    assert_eq!(resolved.1, json!({"device_id": id}));
    assert!(
        controller
            .connect_request_with_code(&controller_id, vec![], code.clone())
            .await
            .is_err()
    );
    let plan = controller
        .connect_request_with_code(&id, vec![], code.clone())
        .await
        .unwrap();
    let invitation = incoming(&mut events).await;
    assert!(invitation.server_authorized);
    assert_eq!(invitation.scopes, ["view", "input"]);
    assert_eq!(invitation.session_id, plan.session_id);
    assert!(
        controller
            .connect_request_with_code(&id, vec![], code.clone())
            .await
            .is_err()
    );
    let invalid = guest_page(&fixture.router, &code, "en").await;
    assert_eq!(invalid.0, StatusCode::NOT_FOUND);
    assert!(invalid.2.contains("This link is no longer valid"));
    assert!(!invalid.2.contains(&id));
    assert_eq!(
        call(&fixture.router, "GET", &path, None, None).await.0,
        StatusCode::NOT_FOUND
    );
    device
        .report_session(SessionReport {
            session_id: plan.session_id.clone(),
            ended: false,
            path: "direct".into(),
            bytes: 100,
            ..Default::default()
        })
        .await
        .unwrap();
    assert_eq!(
        fixture.call("GET", "/sessions?active=true", None).await.1["items"]
            .as_array()
            .unwrap()
            .len(),
        1
    );
    device
        .report_session(SessionReport {
            session_id: plan.session_id.clone(),
            ended: true,
            path: "direct".into(),
            bytes: 1024,
            ..Default::default()
        })
        .await
        .unwrap();
    let (_, ended, _) = fixture.call("GET", "/sessions?active=false", None).await;
    assert_eq!(ended["items"][0]["bytes"], 1024);
    assert_eq!(ended["items"][0]["controller"]["device_id"], controller_id);
    let plan = controller.connect_request(&id, vec![]).await.unwrap();
    let _ = incoming(&mut events).await;
    let (a, b) = tokio::join!(
        device.relay_bind(&plan.token, PeerRole::Device),
        controller.relay_bind(&plan.token, PeerRole::Controller)
    );
    let (a, b) = (a.unwrap(), b.unwrap());
    let outgoing = async {
        let (mut send, mut recv) = b.open_stream().await.unwrap();
        send.write_all(&[7; 1000]).await.unwrap();
        send.shutdown().await.unwrap();
        let mut echo = Vec::new();
        recv.read_to_end(&mut echo).await.unwrap();
        assert_eq!(echo, vec![7; 1000]);
    };
    let incoming = async {
        let (mut send, mut recv) = a.accept_stream().await.unwrap();
        let mut data = Vec::new();
        recv.read_to_end(&mut data).await.unwrap();
        send.write_all(&data).await.unwrap();
        send.shutdown().await.unwrap();
    };
    tokio::join!(outgoing, incoming);
    assert_eq!(
        fixture
            .call(
                "POST",
                &format!("/sessions/{}/terminate", plan.session_id),
                None
            )
            .await
            .0,
        StatusCode::NO_CONTENT
    );
    tokio::time::timeout(Duration::from_secs(3), a.closed())
        .await
        .unwrap();
    tokio::time::timeout(Duration::from_secs(3), b.closed())
        .await
        .unwrap();
    tokio::time::timeout(Duration::from_secs(3), async {
        loop {
            if let Event::TerminateSession(message) = controller_events.recv().await.unwrap() {
                assert_eq!(message.session_id, plan.session_id);
                break;
            }
        }
    })
    .await
    .unwrap();
    let (_, history, _) = fixture
        .call("GET", "/sessions?active=false&sort=bytes&order=desc", None)
        .await;
    assert_eq!(history["items"][0]["path"], "relay");
    assert_eq!(history["items"][0]["bytes"], 2000);
    assert_eq!(
        fixture
            .call(
                "GET",
                &format!("/integrations/presence?ids={id},absent"),
                None
            )
            .await
            .1,
        json!({id.clone():true,"absent":false})
    );
    assert_eq!(
        fixture.call("GET", "/stats", None).await.1["sessions_active"],
        0
    );
    let plan = controller.connect_request(&id, vec![]).await.unwrap();
    let _ = self::incoming(&mut events).await;
    assert_eq!(
        fixture
            .call("POST", &format!("/devices/{id}/disconnect"), None)
            .await
            .0,
        StatusCode::NO_CONTENT
    );
    let (_, audit, _) = fixture
        .call(
            "GET",
            &format!("/audit?type=session_end&device_id={id}"),
            None,
        )
        .await;
    assert_eq!(audit["items"].as_array().unwrap().len(), 3, "{audit}");
    assert!(!plan.session_id.is_empty());
    drop(device);
    drop(controller);
    drop(a);
    drop(b);
    fixture.server.shutdown().await.unwrap();
}

#[tokio::test]
async fn audit_filters_export_agent_scopes_and_secrets_are_one_time() {
    let fixture = TestServer::new().await;
    let (device, id, _) = fixture.device("Audited").await;
    let (status,token,_)=fixture.call("POST","/agent-tokens",Some(json!({"name":"Reader","scopes":["devices:read","audit:read"],"device_ids":[id],"expires_at":null}))).await;
    assert_eq!(status, StatusCode::CREATED, "{token}");
    let bearer = token["token"].as_str().unwrap();
    assert_eq!(
        call(&fixture.router, "GET", "/devices", Some(bearer), None)
            .await
            .1["items"]
            .as_array()
            .unwrap()
            .len(),
        1
    );
    assert_eq!(
        call(
            &fixture.router,
            "PATCH",
            &format!("/devices/{id}"),
            Some(bearer),
            Some(json!({"alias":"Denied"}))
        )
        .await
        .0,
        StatusCode::FORBIDDEN
    );
    let list = fixture.call("GET", "/agent-tokens", None).await.1;
    assert!(list["items"][0].get("token").is_none());
    assert!(!list.to_string().contains(bearer));
    assert!(!list["items"][0]["last_used_at"].is_null());
    let (_, audit, _) = fixture
        .call(
            "GET",
            &format!("/audit?type=device_registered&device_id={id}"),
            None,
        )
        .await;
    assert_eq!(audit["items"].as_array().unwrap().len(), 1);
    let at = audit["items"][0]["at"].as_str().unwrap();
    assert!(
        time::OffsetDateTime::parse(at, &time::format_description::well_known::Rfc3339).is_ok()
    );
    let response = raw(
        &fixture.router,
        "GET",
        &format!("/audit/export?format=csv&type=device_registered&device_id={id}"),
        Some(&fixture.admin),
        None,
    )
    .await;
    assert_eq!(response.status(), StatusCode::OK);
    assert_eq!(
        response.headers()["content-type"],
        "text/csv; charset=utf-8"
    );
    let csv = String::from_utf8(
        to_bytes(response.into_body(), 1024 * 1024)
            .await
            .unwrap()
            .to_vec(),
    )
    .unwrap();
    assert!(csv.starts_with('\u{feff}'));
    assert_eq!(csv.lines().count(), 2);
    assert!(csv.contains(&id));
    assert!(!csv.contains("agent_action"));
    assert_eq!(
        fixture.call("GET", "/audit?from=invalid", None).await.0,
        StatusCode::BAD_REQUEST
    );
    let path = format!("/agent-tokens/{}", token["id"].as_str().unwrap());
    assert_eq!(
        fixture.call("DELETE", &path, None).await.0,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        call(&fixture.router, "GET", "/devices", Some(bearer), None)
            .await
            .0,
        StatusCode::UNAUTHORIZED
    );
    drop(device);
    fixture.server.shutdown().await.unwrap();
}

#[tokio::test]
async fn webhook_exact_body_signature_retries_and_filtered_delivery() {
    let fixture = TestServer::new().await;
    let (sender, mut received) = tokio::sync::mpsc::channel(8);
    let attempts = Arc::new(AtomicUsize::new(0));
    let count = attempts.clone();
    let app = Router::new().route(
        "/events",
        axum::routing::post(move |headers: HeaderMap, body: axum::body::Bytes| {
            let sender = sender.clone();
            let count = count.clone();
            async move {
                sender.send((headers, body)).await.unwrap();
                if count.fetch_add(1, Ordering::SeqCst) == 0 {
                    StatusCode::SERVICE_UNAVAILABLE
                } else {
                    StatusCode::NO_CONTENT
                }
            }
        }),
    );
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let address = listener.local_addr().unwrap();
    let sink = tokio::spawn(async move { axum::serve(listener, app).await.unwrap() });
    let (status,hook,_)=fixture.call("POST","/webhooks",Some(json!({"url":format!("http://{address}/events"),"events":["admin_action"],"secret":"webhook-test-secret"}))).await;
    assert_eq!(status, StatusCode::CREATED);
    let mut payloads = Vec::new();
    for _ in 0..2 {
        let (headers, body) = tokio::time::timeout(Duration::from_secs(8), received.recv())
            .await
            .unwrap()
            .unwrap();
        let tag = ring::hmac::sign(
            &ring::hmac::Key::new(ring::hmac::HMAC_SHA256, b"webhook-test-secret"),
            &body,
        );
        let expected = format!(
            "sha256={}",
            tag.as_ref()
                .iter()
                .map(|b| format!("{b:02x}"))
                .collect::<String>()
        );
        assert_eq!(headers["x-kubedesk-signature"], expected);
        payloads.push(body);
    }
    assert_eq!(payloads[0], payloads[1]);
    assert_eq!(attempts.load(Ordering::SeqCst), 2);
    let list = fixture.call("GET", "/webhooks", None).await.1;
    assert!(list["items"][0].get("secret").is_none());
    assert_eq!(
        fixture
            .call(
                "DELETE",
                &format!("/webhooks/{}", hook["id"].as_str().unwrap()),
                None
            )
            .await
            .0,
        StatusCode::NO_CONTENT
    );
    sink.abort();
    fixture.server.shutdown().await.unwrap();
}

fn jwt(key: &signature::Ed25519KeyPair, kid: &str, claims: &Value) -> String {
    let header =
        BASE64_URL_SAFE_NO_PAD.encode(json!({"alg":"EdDSA","kid":kid,"typ":"JWT"}).to_string());
    let payload = BASE64_URL_SAFE_NO_PAD.encode(claims.to_string());
    let body = format!("{header}.{payload}");
    format!(
        "{body}.{}",
        BASE64_URL_SAFE_NO_PAD.encode(key.sign(body.as_bytes()).as_ref())
    )
}
#[tokio::test]
async fn external_jwks_issuer_audience_expiry_scope_and_cache() {
    let fixture = TestServer::new().await;
    let (alice, _) = fixture.user("alice").await;
    let (device, id, _) = fixture.device("External").await;
    fixture
        .call(
            "PATCH",
            &format!("/devices/{id}"),
            Some(json!({"owner_id":alice["id"]})),
        )
        .await;
    let key = signature::Ed25519KeyPair::from_seed_unchecked(&[31; 32]).unwrap();
    let keys = json!({"keys":[{"kid":"issuer-key","kty":"OKP","crv":"Ed25519","alg":"EdDSA","use":"sig","x":BASE64_URL_SAFE_NO_PAD.encode(key.public_key().as_ref())}]});
    let fetched = Arc::new(AtomicUsize::new(0));
    let count = fetched.clone();
    let app = Router::new().route(
        "/jwks",
        axum::routing::get(move || {
            let keys = keys.clone();
            let count = count.clone();
            async move {
                count.fetch_add(1, Ordering::SeqCst);
                axum::Json(keys)
            }
        }),
    );
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let address = listener.local_addr().unwrap();
    let jwks = tokio::spawn(async move { axum::serve(listener, app).await.unwrap() });
    let mut settings = fixture.call("GET", "/settings", None).await.1;
    settings["trusted_issuers"] =
        json!([{"issuer":"https://example.com","jwks_url":format!("http://{address}/jwks")}]);
    assert_eq!(
        fixture.call("PUT", "/settings", Some(settings)).await.0,
        StatusCode::OK
    );
    let claims = json!({"iss":"https://example.com","sub":alice["id"],"aud":"kubedesk-api","exp":time::OffsetDateTime::now_utc().unix_timestamp()+60,"scope":"devices:read","tenant_id":"different-tenant"});
    let token = jwt(&key, "issuer-key", &claims);
    let (status, user, _) = call(&fixture.router, "GET", "/auth/me", Some(&token), None).await;
    assert_eq!(status, StatusCode::OK, "{user}");
    assert_eq!(user["admin_trusted"], false);
    for _ in 0..2 {
        let (status, body, _) = call(&fixture.router, "GET", "/devices", Some(&token), None).await;
        assert_eq!(status, StatusCode::OK, "{body}");
        assert_eq!(body["items"].as_array().unwrap().len(), 1)
    }
    assert_eq!(fetched.load(Ordering::SeqCst), 1);
    assert_eq!(
        call(
            &fixture.router,
            "PATCH",
            &format!("/devices/{id}"),
            Some(&token),
            Some(json!({"alias":"no"}))
        )
        .await
        .0,
        StatusCode::FORBIDDEN
    );
    for (field, value) in [
        ("iss", json!("https://untrusted.example.com")),
        ("aud", json!("wrong")),
        ("exp", json!(1)),
        (
            "nbf",
            json!(time::OffsetDateTime::now_utc().unix_timestamp() + 3600),
        ),
    ] {
        let mut invalid = claims.clone();
        invalid[field] = value;
        assert_eq!(
            call(
                &fixture.router,
                "GET",
                "/devices",
                Some(&jwt(&key, "issuer-key", &invalid)),
                None
            )
            .await
            .0,
            StatusCode::UNAUTHORIZED
        )
    }
    let wrong_key = signature::Ed25519KeyPair::from_seed_unchecked(&[32; 32]).unwrap();
    assert_eq!(
        call(
            &fixture.router,
            "GET",
            "/devices",
            Some(&jwt(&wrong_key, "issuer-key", &claims)),
            None
        )
        .await
        .0,
        StatusCode::UNAUTHORIZED
    );
    assert_eq!(
        call(
            &fixture.router,
            "GET",
            "/devices",
            Some(&jwt(&key, "missing", &claims)),
            None
        )
        .await
        .0,
        StatusCode::UNAUTHORIZED
    );
    assert_eq!(fetched.load(Ordering::SeqCst), 1);
    let (_, logs, _) = fixture.call("GET", "/login-logs", None).await;
    let external: Vec<_> = logs["items"]
        .as_array()
        .unwrap()
        .iter()
        .filter(|event| event["method"] == "external")
        .collect();
    assert_eq!(
        external
            .iter()
            .filter(|event| event["result"] == "success")
            .count(),
        1
    );
    assert_eq!(
        external
            .iter()
            .filter(|event| event["result"] == "failure")
            .count(),
        6
    );
    let (_, mine, _) = call(
        &fixture.router,
        "GET",
        "/auth/login-history",
        Some(&token),
        None,
    )
    .await;
    assert!(
        mine["items"]
            .as_array()
            .unwrap()
            .iter()
            .any(|event| event["method"] == "external" && event["result"] == "success")
    );
    jwks.abort();
    drop(device);
    fixture.server.shutdown().await.unwrap();
}

#[tokio::test]
async fn external_rsa_and_ec_keys_reject_algorithm_confusion() {
    let fixture = TestServer::new().await;
    let rng = ring::rand::SystemRandom::new();
    let rsa = signature::RsaKeyPair::from_pkcs8(include_bytes!("fixtures/rsa-key.der")).unwrap();
    let rsa_parts: signature::RsaPublicKeyComponents<Vec<u8>> = rsa.public().into();
    let ec_der =
        signature::EcdsaKeyPair::generate_pkcs8(&signature::ECDSA_P256_SHA256_FIXED_SIGNING, &rng)
            .unwrap();
    let ec = signature::EcdsaKeyPair::from_pkcs8(
        &signature::ECDSA_P256_SHA256_FIXED_SIGNING,
        ec_der.as_ref(),
        &rng,
    )
    .unwrap();
    let ec_public = ec.public_key().as_ref();
    let keys = json!({"keys":[
        {"kid":"rsa","kty":"RSA","alg":"RS256","key_ops":["verify"],"n":BASE64_URL_SAFE_NO_PAD.encode(&rsa_parts.n),"e":BASE64_URL_SAFE_NO_PAD.encode(&rsa_parts.e)},
        {"kid":"ec","kty":"EC","alg":"ES256","crv":"P-256","x":BASE64_URL_SAFE_NO_PAD.encode(&ec_public[1..33]),"y":BASE64_URL_SAFE_NO_PAD.encode(&ec_public[33..65])}
    ]});
    let app = Router::new().route(
        "/jwks",
        axum::routing::get(move || {
            let keys = keys.clone();
            async move { axum::Json(keys) }
        }),
    );
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let address = listener.local_addr().unwrap();
    let server = tokio::spawn(async move { axum::serve(listener, app).await.unwrap() });
    let mut settings = fixture.call("GET", "/settings", None).await.1;
    settings["trusted_issuers"] = json!([{"issuer":"https://example.com","jwks_url":format!("http://{address}/jwks"),"audience":"host-api"}]);
    assert_eq!(
        fixture.call("PUT", "/settings", Some(settings)).await.0,
        StatusCode::OK
    );
    let claims = json!({"iss":"https://example.com","sub":"host-subject","aud":["host-api","another-api"],"exp":time::OffsetDateTime::now_utc().unix_timestamp()+60,"scope":"devices:read"});
    for (algorithm, kid) in [("RS256", "rsa"), ("ES256", "ec")] {
        let body = format!(
            "{}.{}",
            BASE64_URL_SAFE_NO_PAD.encode(json!({"alg":algorithm,"kid":kid}).to_string()),
            BASE64_URL_SAFE_NO_PAD.encode(claims.to_string())
        );
        let sig = if kid == "rsa" {
            let mut output = vec![0; rsa.public().modulus_len()];
            rsa.sign(
                &signature::RSA_PKCS1_SHA256,
                &rng,
                body.as_bytes(),
                &mut output,
            )
            .unwrap();
            output
        } else {
            ec.sign(&rng, body.as_bytes()).unwrap().as_ref().to_vec()
        };
        let token = format!("{body}.{}", BASE64_URL_SAFE_NO_PAD.encode(sig));
        assert_eq!(
            call(&fixture.router, "GET", "/devices", Some(&token), None)
                .await
                .0,
            StatusCode::OK
        );
    }
    for (algorithm, kid) in [
        ("HS256", "rsa"),
        ("none", "ec"),
        ("EdDSA", "ec"),
        ("RS256", "ec"),
    ] {
        let body = format!(
            "{}.{}",
            BASE64_URL_SAFE_NO_PAD.encode(json!({"alg":algorithm,"kid":kid}).to_string()),
            BASE64_URL_SAFE_NO_PAD.encode(claims.to_string())
        );
        let token = format!(
            "{body}.{}",
            BASE64_URL_SAFE_NO_PAD.encode(rsa_parts.n.as_slice())
        );
        assert_eq!(
            call(&fixture.router, "GET", "/devices", Some(&token), None)
                .await
                .0,
            StatusCode::UNAUTHORIZED
        );
    }
    server.abort();
    fixture.server.shutdown().await.unwrap();
}

#[tokio::test]
async fn expired_codes_and_scoped_admin_tokens_cannot_escape_devices() {
    let fixture = TestServer::new().await;
    let (device, id, _) = fixture.device("Allowed").await;
    let (other, other_id, _) = fixture.device("Outside").await;
    let (_,agent,_)=fixture.call("POST","/agent-tokens",Some(json!({"name":"Bound reader","scopes":["admin"],"device_ids":[id],"expires_at":null}))).await;
    let bearer = agent["token"].as_str().unwrap();
    assert_eq!(
        call(&fixture.router, "GET", "/devices", Some(bearer), None)
            .await
            .1["items"]
            .as_array()
            .unwrap()
            .len(),
        1
    );
    assert_eq!(
        call(
            &fixture.router,
            "GET",
            &format!("/devices/{other_id}"),
            Some(bearer),
            None
        )
        .await
        .0,
        StatusCode::NOT_FOUND
    );
    assert_eq!(
        call(&fixture.router, "GET", "/settings", Some(bearer), None)
            .await
            .0,
        StatusCode::FORBIDDEN
    );
    assert_eq!(
        call(
            &fixture.router,
            "POST",
            "/agent-tokens",
            Some(bearer),
            Some(json!({"name":"Escape","scopes":["admin"],"device_ids":[],"expires_at":null}))
        )
        .await
        .0,
        StatusCode::FORBIDDEN
    );
    assert_eq!(
        call(
            &fixture.router,
            "POST",
            "/integrations/sessions",
            Some(bearer),
            Some(json!({"device_id":other_id,"scopes":["view"],"ttl_seconds":60}))
        )
        .await
        .0,
        StatusCode::NOT_FOUND
    );
    let (status, code, _) = fixture
        .call(
            "POST",
            "/integrations/sessions",
            Some(json!({"device_id":id,"scopes":["view"],"ttl_seconds":1})),
        )
        .await;
    assert_eq!(status, StatusCode::CREATED);
    tokio::time::sleep(Duration::from_millis(1100)).await;
    let expired = code["connect_code"].as_str().unwrap();
    let invalid = guest_page(&fixture.router, expired, "zh").await;
    assert_eq!(invalid.0, StatusCode::NOT_FOUND);
    assert!(invalid.2.contains("链接已失效，请让对方重新生成"));
    assert!(!invalid.2.contains(&id));
    assert!(!invalid.2.contains(expired));
    let missing = guest_page(&fixture.router, "unknown-code", "zh").await;
    assert_eq!(invalid, missing);
    assert!(
        other
            .connect_request_with_code(&id, vec![], expired.into())
            .await
            .is_err()
    );
    drop(device);
    drop(other);
    fixture.server.shutdown().await.unwrap();
}

#[tokio::test]
async fn only_controlled_identity_can_report_and_controller_disconnect_preserves_session() {
    let fixture = TestServer::new().await;
    let (device, id, _) = fixture.device("Controlled").await;
    let (controller, controller_id, _) = fixture.device("Controller").await;
    let (outsider, _, _) = fixture.device("Unrelated").await;
    let plan = controller.connect_request(&id, vec![]).await.unwrap();
    assert!(
        outsider
            .report_session(SessionReport {
                session_id: plan.session_id.clone(),
                ended: true,
                path: "direct".into(),
                bytes: 9000,
                ..Default::default()
            })
            .await
            .is_err()
    );
    let active = fixture.call("GET", "/sessions?active=true", None).await.1;
    assert_eq!(active["items"].as_array().unwrap().len(), 1);
    assert_eq!(active["items"][0]["bytes"], 0);
    device
        .report_session(SessionReport {
            session_id: plan.session_id.clone(),
            ended: false,
            path: "direct".into(),
            bytes: 42,
            ..Default::default()
        })
        .await
        .unwrap();
    drop(controller);
    tokio::time::timeout(Duration::from_secs(3), async {
        loop {
            let (_, device, _) = fixture
                .call("GET", &format!("/devices/{controller_id}"), None)
                .await;
            if device["online"] == false {
                break;
            }
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
    })
    .await
    .unwrap();
    let active = fixture.call("GET", "/sessions?active=true", None).await.1;
    assert_eq!(active["items"][0]["id"], plan.session_id);
    assert_eq!(active["items"][0]["bytes"], 42);
    device
        .report_session(SessionReport {
            session_id: plan.session_id.clone(),
            ended: true,
            path: "direct".into(),
            bytes: 42,
            ..Default::default()
        })
        .await
        .unwrap();
    let ended = fixture.call("GET", "/sessions?active=false", None).await.1;
    assert_eq!(ended["items"][0]["id"], plan.session_id);
    assert_eq!(ended["items"][0]["bytes"], 42);
    drop(device);
    drop(outsider);
    fixture.server.shutdown().await.unwrap();
}

#[tokio::test]
async fn static_spa_fallback_headers_and_api_isolation() {
    let dir = tempfile::tempdir().unwrap();
    let mut config = config(&dir);
    let root = dir.path().join("web");
    std::fs::create_dir_all(root.join("admin/assets")).unwrap();
    std::fs::create_dir_all(root.join("web")).unwrap();
    std::fs::write(
        root.join("admin/index.html"),
        "<!doctype html><title>Admin</title>",
    )
    .unwrap();
    std::fs::write(root.join("admin/assets/app.js"), "console.log('example')").unwrap();
    std::fs::write(
        root.join("web/index.html"),
        "<!doctype html><title>Web</title>",
    )
    .unwrap();
    config.web_root = Some(root);
    let server = kd_server::start(config).await.unwrap();
    let router = server.router();
    for path in ["/admin/", "/admin/devices/one", "/web/session"] {
        let response = router
            .clone()
            .oneshot(Request::builder().uri(path).body(Body::empty()).unwrap())
            .await
            .unwrap();
        assert_eq!(response.status(), StatusCode::OK, "{path}");
        assert!(
            response.headers()["content-security-policy"]
                .to_str()
                .unwrap()
                .contains("script-src 'self'")
        );
        assert_eq!(response.headers()["x-content-type-options"], "nosniff");
        assert!(
            String::from_utf8(to_bytes(response.into_body(), 4096).await.unwrap().to_vec())
                .unwrap()
                .starts_with("<!doctype html>")
        );
    }
    assert_eq!(
        call(&router, "GET", "/missing", None, None).await.0,
        StatusCode::NOT_FOUND
    );
    assert_eq!(
        call(&router, "GET", "/setup/status", None, None).await.1["needs_admin"],
        true
    );
    server.shutdown().await.unwrap();
}

#[tokio::test]
async fn qr_approval_requires_account_and_accepts_one_decision() {
    let fixture = TestServer::new().await;
    let qr = fixture.call("POST", "/auth/qr/start", None).await.1;
    let path = format!("/auth/qr/{}/approve", qr["qr_id"].as_str().unwrap());
    assert_eq!(
        call(
            &fixture.router,
            "POST",
            &path,
            None,
            Some(json!({"approve":true}))
        )
        .await
        .0,
        StatusCode::UNAUTHORIZED
    );
    assert_eq!(
        fixture
            .call("POST", &path, Some(json!({"approve":true})))
            .await
            .0,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        fixture
            .call("POST", &path, Some(json!({"approve":true})))
            .await
            .0,
        StatusCode::GONE
    );
    let qr = fixture.call("POST", "/auth/qr/start", None).await.1;
    let path = format!("/auth/qr/{}/approve", qr["qr_id"].as_str().unwrap());
    assert_eq!(
        fixture
            .call("POST", &path, Some(json!({"approve":false})))
            .await
            .0,
        StatusCode::NO_CONTENT
    );
    assert_eq!(fixture.call("POST", &path, None).await.0, StatusCode::GONE);
    assert_eq!(
        fixture
            .call(
                "GET",
                &format!("/auth/qr/{}", qr["qr_id"].as_str().unwrap()),
                None
            )
            .await
            .1["status"],
        "expired"
    );
    assert_eq!(
        fixture
            .call("POST", "/auth/qr/missing/approve", None)
            .await
            .0,
        StatusCode::GONE
    );
    fixture.server.shutdown().await.unwrap();
}
