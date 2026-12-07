use super::{admin_access::client_router, *};
use axum::http::header;
use sqlx::{
    SqlitePool,
    sqlite::{SqliteConnectOptions, SqlitePoolOptions},
};

fn token(url: &str) -> &str {
    url.split_once("/admin/#login=").unwrap().1
}

fn token_hash(token: &str) -> String {
    BASE64_URL_SAFE_NO_PAD
        .encode(ring::digest::digest(&ring::digest::SHA256, token.as_bytes()).as_ref())
}

#[tokio::test]
async fn create_admin_with_generated_password_prints_usable_credentials_once() {
    let fixture = TestServer::new().await;
    let run_create = |flags: &[&str]| {
        std::process::Command::new(env!("CARGO_BIN_EXE_kubedesk-server"))
            .arg("--data-dir")
            .arg(fixture._dir.path())
            .args([
                "--public-url",
                "https://192.0.2.10",
                "admin",
                "create",
                "--username",
                "admin@example.com",
                "--generate-password",
            ])
            .args(flags)
            .output()
            .unwrap()
    };
    assert!(
        !run_create(&["--password", "explicit-password"])
            .status
            .success()
    );
    let output = run_create(&[]);
    assert!(output.status.success());
    let stdout = String::from_utf8(output.stdout).unwrap();
    let mut lines = stdout.lines();
    assert_eq!(
        lines.next(),
        Some("Administrator created: admin@example.com")
    );
    let password = lines.next().unwrap().strip_prefix("Password: ").unwrap();
    assert_eq!(BASE64_URL_SAFE_NO_PAD.decode(password).unwrap().len(), 32);
    let link = lines
        .next()
        .unwrap()
        .strip_prefix("Sign-in link: https://192.0.2.10/admin/#login=")
        .unwrap();
    assert!(lines.next().is_none());
    assert_eq!(stdout.matches(password).count(), 1);

    let (status, response, _) = redeem(&fixture.router, link).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(response["user"]["username"], "admin@example.com");
    assert_eq!(response["user"]["admin_trusted"], true);
    let (status, _, _) = call(
        &fixture.router,
        "POST",
        "/auth/login",
        None,
        Some(json!({"username":"admin@example.com", "password":password})),
    )
    .await;
    assert_eq!(status, StatusCode::OK);

    let duplicate = run_create(&[]);
    assert!(!duplicate.status.success());
    assert!(duplicate.stdout.is_empty());
}

async fn pool(fixture: &TestServer) -> SqlitePool {
    SqlitePoolOptions::new()
        .max_connections(1)
        .connect_with(
            SqliteConnectOptions::new().filename(fixture._dir.path().join("devices.sqlite3")),
        )
        .await
        .unwrap()
}

async fn redeem(router: &Router, token: &str) -> (StatusCode, Value, HeaderMap) {
    call(
        router,
        "POST",
        "/auth/login-link",
        None,
        Some(json!({"token":token})),
    )
    .await
}

async fn rejected(router: &Router, token: &str, status: StatusCode, code: &str) {
    let (actual, response, _) = redeem(router, token).await;
    assert_eq!(actual, status, "{response}");
    assert_eq!(response["error"]["code"], code);
    assert!(response.get("access_token").is_none());
}

#[tokio::test]
async fn cli_link_is_one_time_and_creates_a_refreshable_trusted_public_session() {
    let fixture = TestServer::with_config(|config| {
        config.public_url = "https://example.com:8443/".into();
    })
    .await;
    let config_file = fixture._dir.path().join("server.toml");
    std::fs::write(&config_file, "public_url = 'https://example.com:8443/'\n").unwrap();
    let before = time::OffsetDateTime::now_utc().unix_timestamp_nanos() / 1_000_000;
    let data_dir = fixture._dir.path().to_owned();
    let output = tokio::task::spawn_blocking(move || {
        std::process::Command::new(env!("CARGO_BIN_EXE_kubedesk-server"))
            .arg("--config")
            .arg(config_file)
            .arg("--data-dir")
            .arg(data_dir)
            .args(["admin", "login-link", "--username", "admin"])
            .output()
            .unwrap()
    })
    .await
    .unwrap();
    let after = time::OffsetDateTime::now_utc().unix_timestamp_nanos() / 1_000_000;
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    let output = String::from_utf8(output.stdout).unwrap();
    let url = output.trim();
    assert!(url.starts_with("https://example.com:8443/admin/#login="));
    let link = token(url);
    assert_eq!(BASE64_URL_SAFE_NO_PAD.decode(link).unwrap().len(), 32);
    let db = pool(&fixture).await;
    let (hash, user_id, expires_at): (String, String, i64) =
        sqlx::query_as("SELECT token_hash, user_id, expires_at FROM admin_login_links")
            .fetch_one(&db)
            .await
            .unwrap();
    assert_eq!(hash, token_hash(link));
    assert_eq!(user_id, fixture.admin_id);
    assert!((before + 900_000..=after + 900_000).contains(&i128::from(expires_at)));
    db.close().await;

    let public = client_router(
        &fixture.router,
        "192.0.2.1:12345",
        &[("user-agent", "Test browser")],
    );
    assert_eq!(
        call(&public, "GET", "/auth/admin-login-mode", None, None)
            .await
            .1["mode"],
        "qr"
    );
    let (first, second) = tokio::join!(redeem(&public, link), redeem(&public, link));
    let (success, failure) = if first.0 == StatusCode::OK {
        (first, second)
    } else {
        (second, first)
    };
    assert_eq!(success.0, StatusCode::OK);
    assert_eq!(success.2[header::CACHE_CONTROL], "no-store");
    assert_eq!(failure.0, StatusCode::GONE);
    assert_eq!(failure.1["error"]["code"], "login_link_used");
    let tokens = success.1;
    assert_eq!(tokens["user"]["admin_trusted"], true);
    assert_eq!(tokens["user"]["admin_login_link"], true);
    assert_eq!(tokens["user"]["id"], fixture.admin_id);
    let access = tokens["access_token"].as_str().unwrap();
    assert_eq!(
        call(&public, "GET", "/users", Some(access), None).await.0,
        StatusCode::OK
    );

    let identity = DeviceIdentity::read_file(fixture._dir.path().join("identity.key")).unwrap();
    let key = signature::Ed25519KeyPair::from_seed_unchecked(identity.to_seed().as_ref()).unwrap();
    let mut claims: Value = serde_json::from_slice(
        &BASE64_URL_SAFE_NO_PAD
            .decode(access.split('.').nth(1).unwrap())
            .unwrap(),
    )
    .unwrap();
    claims["exp"] = json!(0);
    let expired = jwt(&key, "link", &claims);
    assert_eq!(
        call(&public, "GET", "/users", Some(&expired), None).await.0,
        StatusCode::UNAUTHORIZED
    );

    let (status, rotated, _) = call(
        &public,
        "POST",
        "/auth/refresh",
        None,
        Some(json!({"refresh_token": tokens["refresh_token"]})),
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    let access = rotated["access_token"].as_str().unwrap();
    let (_, user, _) = call(&public, "GET", "/auth/me", Some(access), None).await;
    assert_eq!(user["admin_trusted"], true);
    assert_eq!(user["admin_login_link"], true);
    assert_eq!(
        call(&public, "GET", "/users", Some(access), None).await.0,
        StatusCode::OK
    );

    let (status, setup, _) = call(&public, "POST", "/auth/totp/setup", Some(access), None).await;
    assert_eq!(status, StatusCode::OK, "{setup}");
    let code = totp(setup["secret"].as_str().unwrap(), 0);
    assert_eq!(
        call(
            &public,
            "POST",
            "/auth/totp/enable",
            Some(access),
            Some(json!({"code":code}))
        )
        .await
        .0,
        StatusCode::NO_CONTENT
    );
    let (status, qr, _) = call(&public, "POST", "/auth/qr/start?admin=true", None, None).await;
    assert_eq!(status, StatusCode::OK, "{qr}");
    let decision = format!("/auth/qr/{}/approve", qr["qr_id"].as_str().unwrap());
    assert_eq!(
        call(
            &public,
            "POST",
            &decision,
            Some(access),
            Some(json!({"approve":true}))
        )
        .await
        .0,
        StatusCode::NO_CONTENT
    );

    let (status, logs, _) = call(&public, "GET", "/login-logs", Some(access), None).await;
    assert_eq!(status, StatusCode::OK, "{logs}");
    let entries: Vec<_> = logs["items"]
        .as_array()
        .unwrap()
        .iter()
        .filter(|e| e["method"] == "login_link")
        .collect();
    assert_eq!(entries.len(), 2);
    assert!(entries.iter().all(|entry| entry["username"] == "admin"
        && entry["ip"] == "192.0.2.1"
        && entry["user_agent"] == "Test browser"));
    assert!(
        entries
            .iter()
            .any(|entry| entry["result"] == "success" && entry["reason"].is_null())
    );
    assert!(
        entries
            .iter()
            .any(|entry| entry["result"] == "failure" && entry["reason"] == "login_link_used")
    );
    assert!(!logs.to_string().contains(link));
    fixture.server.shutdown().await.unwrap();
}

#[tokio::test]
async fn links_reject_expiry_user_role_disablement_and_account_revision_changes() {
    let fixture = TestServer::new().await;
    let config = config(&fixture._dir);
    let public = client_router(&fixture.router, "192.0.2.1:12345", &[]);
    let db = pool(&fixture).await;
    let expired = kd_server::create_admin_login_link(&config, "admin")
        .await
        .unwrap();
    sqlx::query("UPDATE admin_login_links SET expires_at = 0 WHERE token_hash = ?")
        .bind(token_hash(token(&expired)))
        .execute(&db)
        .await
        .unwrap();
    rejected(
        &public,
        token(&expired),
        StatusCode::GONE,
        "login_link_expired",
    )
    .await;
    rejected(
        &public,
        "invalid",
        StatusCode::UNAUTHORIZED,
        "login_link_invalid",
    )
    .await;
    for (set, restore) in [
        (
            "UPDATE users SET role = 'user' WHERE id = ?",
            Some("UPDATE users SET role = 'admin' WHERE id = ?"),
        ),
        (
            "UPDATE users SET disabled = 1 WHERE id = ?",
            Some("UPDATE users SET disabled = 0 WHERE id = ?"),
        ),
        (
            "UPDATE users SET auth_version = auth_version + 1 WHERE id = ?",
            None,
        ),
    ] {
        let url = kd_server::create_admin_login_link(&config, "admin")
            .await
            .unwrap();
        sqlx::query(set)
            .bind(&fixture.admin_id)
            .execute(&db)
            .await
            .unwrap();
        rejected(
            &public,
            token(&url),
            StatusCode::UNAUTHORIZED,
            "login_link_invalid",
        )
        .await;
        if let Some(restore) = restore {
            assert!(
                kd_server::create_admin_login_link(&config, "admin")
                    .await
                    .is_err()
            );
            sqlx::query(restore)
                .bind(&fixture.admin_id)
                .execute(&db)
                .await
                .unwrap();
        }
    }
    let failures: Vec<(String, Option<String>)> = sqlx::query_as(
        "SELECT reason, username FROM login_events WHERE method = 'login_link' AND result = 'failure'",
    ).fetch_all(&db).await.unwrap();
    assert_eq!(failures.len(), 5);
    assert!(failures.contains(&("login_link_expired".into(), Some("admin".into()))));
    assert!(failures.contains(&("login_link_invalid".into(), None)));
    assert_eq!(
        failures
            .iter()
            .filter(
                |(reason, name)| reason == "login_link_invalid" && name.as_deref() == Some("admin")
            )
            .count(),
        3
    );
    let issued_sessions: i64 =
        sqlx::query_scalar("SELECT COUNT(*) FROM refresh_tokens WHERE admin_link = 1")
            .fetch_one(&db)
            .await
            .unwrap();
    assert_eq!(issued_sessions, 0);
    db.close().await;
    fixture.server.shutdown().await.unwrap();
}
