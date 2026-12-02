use super::{admin_access::client_router, *};
use axum::http::header;
use base64::prelude::BASE64_STANDARD;
use ring::digest;
use sqlx::{Connection, SqliteConnection, sqlite::SqliteConnectOptions};
use time::{OffsetDateTime, format_description::well_known::Rfc3339};

const ANSWER: &str = "B72KE";

fn from_ip(router: &Router, ip: u8) -> Router {
    client_router(
        router,
        &format!("192.0.2.{ip}:12345"),
        &[("user-agent", "Test client")],
    )
}

async fn submit(router: &Router, body: Value) -> (StatusCode, Value, HeaderMap) {
    call(router, "POST", "/auth/login", None, Some(body)).await
}

fn bad(name: &str) -> Value {
    json!({"username":name,"password":"wrong-password"})
}

fn solved(mut body: Value, id: &str, answer: &str) -> Value {
    body["captcha_id"] = json!(id);
    body["captcha_answer"] = json!(answer);
    body
}

fn code(result: &(StatusCode, Value, HeaderMap), expected: &str) {
    assert_eq!(result.1["error"]["code"], expected, "{:?}", result.1);
}

fn retry_after(result: &(StatusCode, Value, HeaderMap)) -> u32 {
    code(result, "login_locked");
    assert_eq!(result.0, StatusCode::TOO_MANY_REQUESTS);
    let seconds: u32 = result.2[header::RETRY_AFTER]
        .to_str()
        .unwrap()
        .parse()
        .unwrap();
    assert_eq!(result.1["error"]["retry_after"], seconds);
    assert!(seconds > 0);
    seconds
}

fn digest(value: &str) -> String {
    BASE64_URL_SAFE_NO_PAD.encode(digest::digest(&digest::SHA256, value.as_bytes()).as_ref())
}

fn ms() -> i64 {
    (OffsetDateTime::now_utc().unix_timestamp_nanos() / 1_000_000) as i64
}

async fn db(dir: &tempfile::TempDir) -> SqliteConnection {
    SqliteConnection::connect_with(
        &SqliteConnectOptions::new()
            .filename(dir.path().join("devices.sqlite3"))
            .busy_timeout(Duration::from_secs(5)),
    )
    .await
    .unwrap()
}

async fn password_access(router: &Router, username: &str, password: &str) -> String {
    let (status, tokens, _) =
        submit(router, json!({"username":username,"password":password})).await;
    assert_eq!(status, StatusCode::OK, "{tokens}");
    tokens["access_token"].as_str().unwrap().into()
}

async fn setup_totp(router: &Router, access: &str) -> String {
    let (status, setup, _) = call(router, "POST", "/auth/totp/setup", Some(access), None).await;
    assert_eq!(status, StatusCode::OK, "{setup}");
    setup["secret"].as_str().unwrap().into()
}

async fn enable_totp(router: &Router, access: &str, secret: &str) {
    let (status, body, _) = call(
        router,
        "POST",
        "/auth/totp/enable",
        Some(access),
        Some(json!({"code":totp(secret, 0)})),
    )
    .await;
    assert_eq!(status, StatusCode::NO_CONTENT, "{body}");
}

async fn assert_two_step_setup_denied(router: &Router, access: &str) {
    let result = call(router, "POST", "/auth/totp/setup", Some(access), None).await;
    assert_eq!(result.0, StatusCode::FORBIDDEN, "{}", result.1);
    code(&result, "two_step_setup_untrusted");
}

fn allow_two_step_setup_cli(dir: &tempfile::TempDir, username: &str) -> std::process::Output {
    std::process::Command::new(env!("CARGO_BIN_EXE_kubedesk-server"))
        .arg("--data-dir")
        .arg(dir.path())
        .args(["admin", "allow-two-step-setup", "--username", username])
        .output()
        .unwrap()
}

async fn challenge(router: &Router, db: &mut SqliteConnection) -> String {
    let (status, payload, headers) = call(router, "GET", "/auth/captcha", None, None).await;
    assert_eq!(status, StatusCode::OK, "{payload}");
    assert_eq!(headers[header::CACHE_CONTROL], "no-store");
    assert_eq!(payload["content_type"], "image/png");
    let bytes = BASE64_STANDARD
        .decode(payload["image_base64"].as_str().unwrap())
        .unwrap();
    let reader = png::Decoder::new(std::io::Cursor::new(bytes))
        .read_info()
        .unwrap();
    assert_eq!(reader.info().size(), (164, 48));
    let expiry = OffsetDateTime::parse(payload["expires_at"].as_str().unwrap(), &Rfc3339).unwrap();
    assert!((118..=120).contains(&(expiry - OffsetDateTime::now_utc()).whole_seconds()));
    let id = payload["captcha_id"].as_str().unwrap();
    // Pin the test challenge to a known answer while using the real issuance and consume paths.
    sqlx::query("UPDATE login_captchas SET answer_hash = ? WHERE id_hash = ?")
        .bind(digest(&format!("{id}:{ANSWER}")))
        .bind(digest(id))
        .execute(db)
        .await
        .unwrap();
    id.into()
}

#[tokio::test]
async fn captcha_counts_by_account_and_ip_and_expires_and_consumes_answers() {
    let fixture = TestServer::new().await;
    fixture.user("alex").await;
    for ip in 10..13 {
        code(
            &submit(&from_ip(&fixture.router, ip), bad("alex")).await,
            "invalid_credentials",
        );
    }
    let router = from_ip(&fixture.router, 13);
    let outcome = submit(&router, bad("alex")).await;
    code(&outcome, "captcha_required");
    assert_eq!(outcome.1["error"]["captcha_url"], "/api/v1/auth/captcha");

    let mut db = db(&fixture._dir).await;
    let login = json!({"username":"alex","password":"user-test-password"});
    let id = challenge(&router, &mut db).await;
    let wrong_ip = from_ip(&fixture.router, 14);
    code(
        &submit(&wrong_ip, solved(login.clone(), &id, ANSWER)).await,
        "captcha_required",
    );
    let ok = submit(&router, solved(login.clone(), &id, &ANSWER.to_lowercase())).await;
    assert_eq!(ok.0, StatusCode::OK, "{}", ok.1);
    code(
        &submit(&router, solved(login.clone(), &id, ANSWER)).await,
        "captcha_required",
    );

    let expired = challenge(&router, &mut db).await;
    sqlx::query("UPDATE login_captchas SET expires_at = ? WHERE id_hash = ?")
        .bind(ms() - 1)
        .bind(digest(&expired))
        .execute(&mut db)
        .await
        .unwrap();
    code(
        &submit(&router, solved(login.clone(), &expired, ANSWER)).await,
        "captcha_required",
    );

    let invalid = challenge(&router, &mut db).await;
    let wrong = submit(&router, solved(login, &invalid, "WRONG")).await;
    code(&wrong, "captcha_required");
    assert_eq!(wrong.1["error"]["captcha_url"], "/api/v1/auth/captcha");
    assert!(
        wrong.1["error"]["message"]
            .as_str()
            .unwrap()
            .contains("new image")
    );
    let remaining: i64 =
        sqlx::query_scalar("SELECT COUNT(*) FROM login_captchas WHERE id_hash = ?")
            .bind(digest(&invalid))
            .fetch_one(&mut db)
            .await
            .unwrap();
    assert_eq!(remaining, 0);
    code(
        &submit(&router, bad("another-account")).await,
        "captcha_required",
    );

    sqlx::query("UPDATE login_failures SET latest_at = ?1, second_at = ?1, third_at = ?1 WHERE scope IN ('account','ip')")
        .bind(ms() - 15 * 60_000).execute(&mut db).await.unwrap();
    code(&submit(&router, bad("alex")).await, "invalid_credentials");
    fixture.server.shutdown().await.unwrap();
}

#[tokio::test]
async fn cooldown_doubles_caps_and_survives_a_restart() {
    let TestServer {
        server,
        router,
        admin,
        _dir: dir,
        ..
    } = TestServer::new().await;
    let mut db = db(&dir).await;
    let client = from_ip(&router, 20);
    for _ in 0..3 {
        code(&submit(&client, bad("alex")).await, "invalid_credentials");
    }
    code(
        &submit(&client, solved(bad("alex"), "invalid-id", ANSWER)).await,
        "captcha_required",
    );
    let id = challenge(&client, &mut db).await;
    assert_eq!(
        retry_after(&submit(&client, solved(bad("alex"), &id, ANSWER)).await),
        60
    );
    server.shutdown().await.unwrap();
    let restarted = kd_server::start(config(&dir)).await.unwrap();
    let client = from_ip(&restarted.router(), 20);
    assert!(retry_after(&submit(&client, bad("alex")).await) <= 60);
    for seconds in [120, 240, 480, 960, 1800, 1800] {
        sqlx::query("UPDATE login_failures SET locked_until = ? WHERE locked_until > 0")
            .bind(ms() - 1)
            .execute(&mut db)
            .await
            .unwrap();
        for _ in 0..4 {
            code(
                &submit(&client, solved(bad("alex"), "invalid-id", ANSWER)).await,
                "captcha_required",
            );
        }
        let id = challenge(&client, &mut db).await;
        assert_eq!(
            retry_after(&submit(&client, solved(bad("alex"), &id, ANSWER)).await),
            seconds
        );
    }
    let unlock = json!({"username":"alex"});
    assert_eq!(
        call(
            &client,
            "POST",
            "/auth/login/unlock",
            Some(&admin),
            Some(unlock.clone())
        )
        .await
        .0,
        StatusCode::NOT_FOUND
    );
    assert_eq!(
        call(
            &restarted.router(),
            "POST",
            "/auth/login/unlock",
            Some(&admin),
            Some(unlock)
        )
        .await
        .0,
        StatusCode::NO_CONTENT
    );
    // The source address still has recent failures after an account-only unlock.
    code(&submit(&client, bad("alex")).await, "captcha_required");
    let id = challenge(&client, &mut db).await;
    code(
        &submit(&client, solved(bad("alex"), &id, ANSWER)).await,
        "invalid_credentials",
    );
    restarted.shutdown().await.unwrap();
}

#[tokio::test]
async fn ip_cooldown_applies_across_accounts_and_leaves_qr_and_refresh_available() {
    let fixture = TestServer::new().await;
    let client = from_ip(&fixture.router, 30);
    let another = from_ip(&fixture.router, 31);
    let login = json!({"username":"admin","password":"admin-test-password"});
    let tokens = submit(&client, login.clone()).await.1;
    for i in 0..30 {
        let payload = bad(&format!("user-{i}"));
        let (request, error) = if i < 3 {
            (payload, "invalid_credentials")
        } else {
            (solved(payload, "invalid-id", ANSWER), "captcha_required")
        };
        code(&submit(&client, request).await, error);
    }
    assert_eq!(retry_after(&submit(&client, login.clone()).await), 60);
    assert_eq!(submit(&another, login.clone()).await.0, StatusCode::OK);
    let (status, refreshed, _) = call(
        &client,
        "POST",
        "/auth/refresh",
        None,
        Some(json!({"refresh_token":tokens["refresh_token"]})),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{refreshed}");
    let (status, qr, _) = call(&client, "POST", "/auth/qr/start", None, None).await;
    assert_eq!(status, StatusCode::OK, "{qr}");
    let path = format!("/auth/qr/{}", qr["qr_id"].as_str().unwrap());
    assert_eq!(
        call(
            &client,
            "POST",
            &format!("{path}/approve"),
            Some(&fixture.admin),
            None
        )
        .await
        .0,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        call(&client, "GET", &path, None, None).await.1["status"],
        "approved"
    );
    assert!(retry_after(&submit(&client, login.clone()).await) <= 60);
    assert_eq!(
        fixture
            .call(
                "POST",
                "/auth/login/unlock",
                Some(json!({"ip":"::ffff:192.0.2.30"}))
            )
            .await
            .0,
        StatusCode::NO_CONTENT
    );
    assert_eq!(submit(&client, login).await.0, StatusCode::OK);
    fixture.server.shutdown().await.unwrap();
}

#[tokio::test]
async fn unknown_username_and_wrong_password_have_the_same_admission_and_errors() {
    let fixture = TestServer::new().await;
    fixture.user("alex").await;
    let known = from_ip(&fixture.router, 41);
    let unknown = from_ip(&fixture.router, 42);
    let mut db = db(&fixture._dir).await;
    for (attempt, expected) in [
        "invalid_credentials",
        "invalid_credentials",
        "invalid_credentials",
        "captcha_required",
        "invalid_credentials",
        "login_locked",
    ]
    .into_iter()
    .enumerate()
    {
        let mut results = Vec::new();
        for (router, name) in [(&known, "alex"), (&unknown, "absent")] {
            let mut request = bad(name);
            if attempt >= 4 {
                let id = challenge(router, &mut db).await;
                request = solved(request, &id, ANSWER);
            }
            let result = submit(router, request).await;
            code(&result, expected);
            if expected == "login_locked" {
                assert_eq!(retry_after(&result), 60);
            }
            results.push(result);
        }
        assert_eq!(results[0].0, results[1].0);
        assert_eq!(results[0].1, results[1].1);
        assert_eq!(
            results[0].2.get(header::RETRY_AFTER),
            results[1].2.get(header::RETRY_AFTER)
        );
    }
    let actors: i64 =
        sqlx::query_scalar("SELECT COUNT(user_id) FROM login_events WHERE result = 'failure'")
            .fetch_one(&mut db)
            .await
            .unwrap();
    assert_eq!(actors, 0);
    fixture.server.shutdown().await.unwrap();
}

#[tokio::test]
async fn public_password_admin_two_step_setup_is_denied_and_logged() {
    let fixture = TestServer::new().await;
    let public = from_ip(&fixture.router, 52);
    let access = password_access(&public, "admin", "admin-test-password").await;
    assert_two_step_setup_denied(&public, &access).await;

    let (status, logs, _) = fixture
        .call("GET", "/login-logs?result=two_step_setup_untrusted", None)
        .await;
    assert_eq!(status, StatusCode::OK, "{logs}");
    let items = logs["items"].as_array().unwrap();
    assert_eq!(items.len(), 1);
    assert_eq!(items[0]["username"], "admin");
    assert_eq!(items[0]["ip"], "192.0.2.52");
    assert_eq!(items[0]["user_agent"], "Test client");
    assert_eq!(items[0]["method"], "totp");
    assert_eq!(items[0]["result"], "two_step_setup_untrusted");
    let pending: Option<String> = sqlx::query_scalar("SELECT totp_pending FROM users WHERE id = ?")
        .bind(&fixture.admin_id)
        .fetch_one(&mut db(&fixture._dir).await)
        .await
        .unwrap();
    assert_eq!(pending, None);
    fixture.server.shutdown().await.unwrap();
}

#[tokio::test]
async fn trusted_password_admin_can_set_up_and_enable_two_step_verification() {
    let fixture = TestServer::new().await;
    let secret = setup_totp(&fixture.router, &fixture.admin).await;
    enable_totp(&fixture.router, &fixture.admin, &secret).await;
    fixture.server.shutdown().await.unwrap();
}

#[tokio::test]
async fn public_password_user_can_set_up_and_enable_two_step_verification() {
    let fixture = TestServer::new().await;
    fixture.user("alex").await;
    let public = from_ip(&fixture.router, 53);
    let access = password_access(&public, "alex", "user-test-password").await;
    let secret = setup_totp(&public, &access).await;
    enable_totp(&public, &access, &secret).await;
    fixture.server.shutdown().await.unwrap();
}

#[tokio::test]
async fn operator_two_step_setup_grant_is_logged_and_consumed_on_enable() {
    let fixture = TestServer::new().await;
    let public = from_ip(&fixture.router, 54);
    let access = password_access(&public, "admin", "admin-test-password").await;
    let before = ms();
    let output = allow_two_step_setup_cli(&fixture._dir, "admin");
    let after = ms();
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    let mut database = db(&fixture._dir).await;
    let expires_at: i64 =
        sqlx::query_scalar("SELECT totp_setup_allowed_until FROM users WHERE id = ?")
            .bind(&fixture.admin_id)
            .fetch_one(&mut database)
            .await
            .unwrap();
    assert!((before + 30 * 60_000..=after + 30 * 60_000).contains(&expires_at));

    let (status, logs, _) = fixture
        .call("GET", "/login-logs?result=two_step_setup_allowed", None)
        .await;
    assert_eq!(status, StatusCode::OK, "{logs}");
    let items = logs["items"].as_array().unwrap();
    assert_eq!(items.len(), 1);
    assert_eq!(items[0]["username"], "admin");
    assert_eq!(items[0]["method"], "operator");
    assert_eq!(items[0]["ip"], Value::Null);
    assert_eq!(items[0]["user_agent"], Value::Null);

    let secret = setup_totp(&public, &access).await;
    enable_totp(&public, &access, &secret).await;
    let (status, body, _) = call(
        &public,
        "POST",
        "/auth/totp/disable",
        Some(&access),
        Some(json!({"code":totp(&secret, 1)})),
    )
    .await;
    assert_eq!(status, StatusCode::NO_CONTENT, "{body}");
    assert_two_step_setup_denied(&public, &access).await;
    fixture.server.shutdown().await.unwrap();
}

#[tokio::test]
async fn expired_two_step_setup_grant_blocks_new_setup_but_keeps_pending_setup() {
    let fixture = TestServer::new().await;
    let public = from_ip(&fixture.router, 55);
    let access = password_access(&public, "admin", "admin-test-password").await;
    let output = allow_two_step_setup_cli(&fixture._dir, "admin");
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    let secret = setup_totp(&public, &access).await;
    sqlx::query("UPDATE users SET totp_setup_allowed_until = ? WHERE id = ?")
        .bind(ms() - 1)
        .bind(&fixture.admin_id)
        .execute(&mut db(&fixture._dir).await)
        .await
        .unwrap();
    assert_two_step_setup_denied(&public, &access).await;
    enable_totp(&public, &access, &secret).await;
    fixture.server.shutdown().await.unwrap();
}

#[tokio::test]
async fn allow_two_step_setup_cli_rejects_missing_and_regular_accounts() {
    let fixture = TestServer::new().await;
    fixture.user("alex").await;
    for username in ["missing", "alex", "default/admin"] {
        let output = allow_two_step_setup_cli(&fixture._dir, username);
        assert!(!output.status.success(), "{username}");
        let error = String::from_utf8_lossy(&output.stderr);
        assert!(
            error.contains("No administrator with that username in the default tenant"),
            "{username}: {error}"
        );
    }
    fixture.server.shutdown().await.unwrap();
}

#[tokio::test]
async fn two_step_setup_migration_clears_legacy_pending_admin_secrets() {
    let dir = tempfile::tempdir().unwrap();
    let mut database = SqliteConnection::connect_with(
        &SqliteConnectOptions::new()
            .filename(dir.path().join("devices.sqlite3"))
            .create_if_missing(true)
            .foreign_keys(false),
    )
    .await
    .unwrap();
    sqlx::migrate!("./migrations")
        .run_to(7, &mut database)
        .await
        .unwrap();
    let pending_until = ms() + 600_000;
    sqlx::query(
        "INSERT INTO users (id, username, password_hash, display_name, role, tenant_id,
                            created_at, totp_secret, totp_pending, totp_pending_until)
         VALUES ('a', 'pending-admin', 'unused', 'Admin', 'admin', 'default', 1, NULL, 'PENDING', ?1),
                ('b', 'member', 'unused', 'Member', 'user', 'default', 1, NULL, 'PENDING', ?1),
                ('c', 'enabled-admin', 'unused', 'Enabled', 'admin', 'default', 1, 'ENABLED', NULL, NULL)",
    )
    .bind(pending_until)
    .execute(&mut database)
    .await
    .unwrap();
    database.close().await.unwrap();

    let server = kd_server::start(config(&dir)).await.unwrap();
    let mut database = db(&dir).await;
    for (username, secret, pending, until) in [
        ("pending-admin", None, None, None),
        ("member", None, Some("PENDING"), Some(pending_until)),
        ("enabled-admin", Some("ENABLED"), None, None),
    ] {
        let stored: (Option<String>, Option<String>, Option<i64>, Option<i64>) = sqlx::query_as(
            "SELECT totp_secret, totp_pending, totp_pending_until, totp_setup_allowed_until
             FROM users WHERE username = ?",
        )
        .bind(username)
        .fetch_one(&mut database)
        .await
        .unwrap();
        let expected = (
            secret.map(String::from),
            pending.map(String::from),
            until,
            None,
        );
        assert_eq!(stored, expected, "{username}");
    }
    server.shutdown().await.unwrap();
}

#[tokio::test]
async fn public_totp_can_approve_admin_qr_and_login_logs_are_filtered_and_private() {
    let fixture = TestServer::new().await;
    let (_, alex) = fixture.user("alex").await;
    let started = OffsetDateTime::now_utc().format(&Rfc3339).unwrap();
    let setup = fixture.call("POST", "/auth/totp/setup", None).await.1;
    let secret = setup["secret"].as_str().unwrap();
    let confirmation = totp(secret, 0);
    assert_eq!(
        fixture
            .call(
                "POST",
                "/auth/totp/enable",
                Some(json!({"code":confirmation}))
            )
            .await
            .0,
        StatusCode::NO_CONTENT
    );
    let remote = from_ip(&fixture.router, 50);
    code(
        &submit(
            &remote,
            json!({"username":"admin","password":"admin-test-password"}),
        )
        .await,
        "totp_required",
    );
    let invalid_totp = submit(
        &remote,
        json!({"username":"admin","password":"admin-test-password","totp":"12345"}),
    )
    .await;
    assert_eq!(invalid_totp.0, StatusCode::UNAUTHORIZED);
    code(&invalid_totp, "invalid_credentials");
    let mut db = db(&fixture._dir).await;
    let failures: Vec<(String, i64)> =
        sqlx::query_as("SELECT scope, failures FROM login_failures ORDER BY scope")
            .fetch_all(&mut db)
            .await
            .unwrap();
    assert_eq!(
        failures,
        [("account".into(), 1), ("ip".into(), 1), ("pair".into(), 1)]
    );
    let login = submit(
        &remote,
        json!({"username":"admin","password":"admin-test-password","totp":totp(secret, 1)}),
    )
    .await;
    assert_eq!(login.0, StatusCode::OK, "{}", login.1);
    let access = login.1["access_token"].as_str().unwrap();
    let (_, me, _) = call(&remote, "GET", "/auth/me", Some(access), None).await;
    assert_eq!(me["admin_trusted"], true);
    assert_eq!(me["totp_enabled"], true);
    assert_eq!(
        call(&remote, "GET", "/users", Some(access), None).await.0,
        StatusCode::NOT_FOUND
    );
    let stored: i64 =
        sqlx::query_scalar("SELECT user_only FROM refresh_tokens WHERE token_hash = ?")
            .bind(digest(login.1["refresh_token"].as_str().unwrap()))
            .fetch_one(&mut db)
            .await
            .unwrap();
    assert_eq!(stored, 0);
    let (_, refreshed, _) = call(
        &remote,
        "POST",
        "/auth/refresh",
        None,
        Some(json!({"refresh_token":login.1["refresh_token"]})),
    )
    .await;
    let access = refreshed["access_token"].as_str().unwrap();
    assert_eq!(
        call(&remote, "GET", "/auth/me", Some(access), None).await.1["admin_trusted"],
        true
    );
    for approve in [true, false] {
        let (_, qr, _) = call(&remote, "POST", "/auth/qr/start?admin=true", None, None).await;
        assert_eq!(
            call(
                &remote,
                "POST",
                &format!("/auth/qr/{}/approve", qr["qr_id"].as_str().unwrap()),
                Some(access),
                Some(json!({"approve": approve}))
            )
            .await
            .0,
            StatusCode::NO_CONTENT
        );
    }
    let alice_client = client_router(
        &fixture.router,
        "192.0.2.51:12345",
        &[("user-agent", "=1+1")],
    );
    for _ in 0..3 {
        code(
            &submit(&alice_client, bad("alex")).await,
            "invalid_credentials",
        );
    }
    code(
        &submit(&alice_client, bad("alex")).await,
        "captcha_required",
    );
    for _ in 0..2 {
        code(
            &submit(&alice_client, solved(bad("alex"), "invalid-id", ANSWER)).await,
            "captcha_required",
        );
    }
    retry_after(&submit(&alice_client, bad("alex")).await);
    let (_, history, _) = call(
        &alice_client,
        "GET",
        "/auth/login-history?username=admin",
        Some(&alex),
        None,
    )
    .await;
    let mine = history["items"].as_array().unwrap();
    assert_eq!(mine.len(), 8);
    assert!(mine.iter().all(|row| row["username"] == "alex"));
    assert!(mine.iter().any(|row| row["result"] == "login_locked"));
    assert!(mine.iter().any(|row| row["result"] == "captcha_required"));
    assert_eq!(
        call(&fixture.router, "GET", "/login-logs", Some(&alex), None)
            .await
            .0,
        StatusCode::FORBIDDEN
    );
    assert_eq!(
        call(
            &fixture.router,
            "POST",
            "/auth/login/unlock",
            Some(&alex),
            Some(json!({"username":"alex"}))
        )
        .await
        .0,
        StatusCode::FORBIDDEN
    );

    let mut url = reqwest::Url::parse("http://example.com/login-logs").unwrap();
    url.query_pairs_mut()
        .append_pair("from", &started)
        .append_pair("ip", "192.0.2.50")
        .append_pair("username", "admin");
    let filter = url.query().unwrap();
    let (_, all, _) = fixture
        .call("GET", &format!("/login-logs?{filter}"), None)
        .await;
    let events = all["items"].as_array().unwrap();
    let methods: std::collections::BTreeSet<_> = events
        .iter()
        .map(|event| {
            (
                event["method"].as_str().unwrap(),
                event["result"].as_str().unwrap(),
            )
        })
        .collect();
    assert_eq!(
        methods,
        [
            ("totp", "totp_failed"),
            ("totp", "failure"),
            ("totp", "success"),
            ("refresh", "success"),
            ("qr", "qr_approved"),
            ("qr", "qr_denied"),
        ]
        .into_iter()
        .collect()
    );
    assert!(
        events
            .iter()
            .all(|event| event["user_agent"] == "Test client")
    );
    assert!(
        events
            .iter()
            .any(|event| { event["result"] == "totp_failed" && event["reason"] == "invalid_totp" })
    );
    let route = format!("/login-logs?{filter}&result=success&limit=1");
    let (_, first, _) = fixture.call("GET", &route, None).await;
    let cursor = first["next_cursor"].as_str().unwrap();
    let (_, second, _) = fixture
        .call("GET", &format!("{route}&cursor={cursor}"), None)
        .await;
    assert_ne!(first["items"][0]["id"], second["items"][0]["id"]);
    assert!(second["next_cursor"].is_null());
    let response = raw(
        &fixture.router,
        "GET",
        "/login-logs/export?format=csv&username=alex&result=captcha_required",
        Some(&fixture.admin),
        None,
    )
    .await;
    assert_eq!(response.status(), StatusCode::OK);
    assert_eq!(
        response.headers()[header::CONTENT_TYPE],
        "text/csv; charset=utf-8"
    );
    let csv = to_bytes(response.into_body(), 64 * 1024).await.unwrap();
    let csv = std::str::from_utf8(&csv).unwrap();
    assert!(csv.starts_with("\u{feff}id,at,username,ip,user_agent,method,result,reason\r\n"));
    assert_eq!(csv.lines().count(), 4);
    assert!(csv.contains("\"alex\",\"192.0.2.51\",\"'=1+1\",\"password\",\"captcha_required\""));
    fixture.server.shutdown().await.unwrap();
}
