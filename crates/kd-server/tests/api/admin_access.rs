use super::*;
use axum::{
    http::{HeaderName, HeaderValue, header},
    middleware::{self, Next},
};
use std::net::SocketAddr;
use time::OffsetDateTime;

pub(super) fn client_router(
    router: &Router,
    peer: &str,
    headers: &[(&'static str, &str)],
) -> Router {
    let peer: SocketAddr = peer.parse().unwrap();
    let headers: HeaderMap = headers
        .iter()
        .map(|(name, value)| {
            (
                HeaderName::from_static(name),
                HeaderValue::from_str(value).unwrap(),
            )
        })
        .collect();
    router.clone().layer(middleware::from_fn(
        move |mut request: Request<Body>, next: Next| {
            request.extensions_mut().insert(ConnectInfo(peer));
            request.headers_mut().extend(headers.clone());
            next.run(request)
        },
    ))
}

fn through_proxy(router: &Router, forwarded: &str) -> Router {
    client_router(router, "127.0.0.1:12345", &[("x-forwarded-for", forwarded)])
}

async fn login(router: &Router, username: &str, password: &str) -> Value {
    let (status, tokens, _) = call(
        router,
        "POST",
        "/auth/login",
        None,
        Some(json!({"username":username,"password":password})),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{tokens}");
    tokens
}

async fn refresh(router: &Router, tokens: &Value) -> Value {
    let (status, refreshed, _) = call(
        router,
        "POST",
        "/auth/refresh",
        None,
        Some(json!({"refresh_token":tokens["refresh_token"]})),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{refreshed}");
    refreshed
}

async fn admin_trusted(router: &Router, access: &str) -> bool {
    let (status, user, _) = call(router, "GET", "/auth/me", Some(access), None).await;
    assert_eq!(status, StatusCode::OK, "{user}");
    user["admin_trusted"].as_bool().unwrap()
}

fn claims(token: &str) -> Value {
    let payload = token.split('.').nth(1).unwrap();
    serde_json::from_slice(&BASE64_URL_SAFE_NO_PAD.decode(payload).unwrap()).unwrap()
}

#[tokio::test]
async fn public_management_routes_match_the_missing_route_response() {
    let fixture = TestServer::new().await;
    let public = client_router(
        &fixture.router,
        "192.0.2.9:12345",
        &[("x-forwarded-for", "127.0.0.1")],
    );
    let method_paths = [
        ("GET", "/users"),
        ("POST", "/users"),
        ("GET", "/users/item"),
        ("PATCH", "/users/item"),
        ("DELETE", "/users/item"),
        ("DELETE", "/devices/item"),
        ("POST", "/devices/item/approve"),
        ("POST", "/devices/item/disconnect"),
        ("POST", "/groups"),
        ("PATCH", "/groups/item"),
        ("DELETE", "/groups/item"),
        ("GET", "/policies/global"),
        ("PUT", "/policies/global"),
        ("GET", "/policies/groups/item"),
        ("PUT", "/policies/groups/item"),
        ("DELETE", "/policies/groups/item"),
        ("POST", "/sessions/item/terminate"),
        ("GET", "/webhooks"),
        ("POST", "/webhooks"),
        ("DELETE", "/webhooks/item"),
        ("GET", "/agent-tokens"),
        ("POST", "/agent-tokens"),
        ("DELETE", "/agent-tokens/item"),
        ("GET", "/settings"),
        ("PUT", "/settings"),
        ("GET", "/login-logs"),
        ("GET", "/login-logs/export"),
        ("POST", "/auth/login/unlock"),
        ("OPTIONS", "/auth/login/unlock"),
        ("HEAD", "/users"),
        ("OPTIONS", "/users"),
    ];
    for (method, path) in method_paths {
        let (missing, expected, missing_headers) =
            call(&public, method, "/missing", None, None).await;
        assert_eq!(missing, StatusCode::NOT_FOUND);
        for token in [None, Some(fixture.admin.as_str())] {
            let (status, body, headers) = call(&public, method, path, token, None).await;
            assert_eq!(status, missing, "{method} {path}");
            assert_eq!(body, expected, "{method} {path}");
            assert!(!headers.contains_key(header::ALLOW), "{method} {path}");
            if method == "HEAD" {
                assert_eq!(
                    headers.get(header::CONTENT_LENGTH),
                    missing_headers.get(header::CONTENT_LENGTH)
                );
            }
        }
    }
    let (status, body, _) = call(
        &public,
        "PATCH",
        "/devices/item",
        Some(&fixture.admin),
        Some(json!({"owner_id":null})),
    )
    .await;
    assert_eq!(status, StatusCode::NOT_FOUND);
    assert_eq!(body, call(&public, "PATCH", "/missing", None, None).await.1);
    assert_eq!(fixture.call("GET", "/users", None).await.0, StatusCode::OK);
    let (status, _, headers) = fixture.call("OPTIONS", "/users", None).await;
    assert_eq!(status, StatusCode::METHOD_NOT_ALLOWED);
    assert_eq!(headers[header::ALLOW], "GET,HEAD,POST");
    assert_eq!(
        call(&fixture.router, "GET", "/users", None, None).await.0,
        StatusCode::UNAUTHORIZED
    );
    assert_eq!(
        call(&public, "GET", "/auth/admin-login-mode", None, None)
            .await
            .1,
        json!({"mode":"qr"})
    );
    assert_eq!(
        call(&fixture.router, "GET", "/auth/admin-login-mode", None, None)
            .await
            .1,
        json!({"mode":"password"})
    );
    fixture.server.shutdown().await.unwrap();
}

#[tokio::test]
async fn forwarding_headers_from_an_untrusted_local_peer_require_admin_qr() {
    let fixture = TestServer::with_config(|config| {
        config.trusted_proxies = vec!["::1/128".parse().unwrap()];
    })
    .await;
    let forwarded = through_proxy(&fixture.router, "192.0.2.20");

    let (status, mode, _) = call(&forwarded, "GET", "/auth/admin-login-mode", None, None).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(mode, json!({"mode":"qr"}));
    assert_eq!(
        call(&forwarded, "GET", "/users", Some(&fixture.admin), None)
            .await
            .0,
        StatusCode::NOT_FOUND
    );
    fixture.server.shutdown().await.unwrap();
}

#[tokio::test]
async fn public_password_keeps_only_user_permissions() {
    let fixture = TestServer::new().await;
    let public = through_proxy(&fixture.router, "127.0.0.1, 192.0.2.20");
    let tokens = login(&public, "admin", "admin-test-password").await;
    let access = tokens["access_token"].as_str().unwrap();
    assert_eq!(tokens["user"]["role"], "admin");
    assert!(
        !claims(access)["scope"]
            .as_str()
            .unwrap()
            .split_whitespace()
            .any(|scope| scope == "admin")
    );
    assert_eq!(
        call(&public, "GET", "/users", Some(access), None).await.0,
        StatusCode::NOT_FOUND
    );
    assert_eq!(
        call(&fixture.router, "GET", "/users", Some(access), None)
            .await
            .0,
        StatusCode::FORBIDDEN
    );
    let (status, user, _) = call(&public, "GET", "/auth/me", Some(access), None).await;
    assert_eq!(status, StatusCode::OK, "{user}");
    assert_eq!(user["role"], "admin");
    assert_eq!(user["admin_trusted"], false);

    let refreshed = refresh(&public, &tokens).await;
    assert!(!admin_trusted(&public, refreshed["access_token"].as_str().unwrap()).await);
    let rotated = refresh(&fixture.router, &refreshed).await;
    let rotated_access = rotated["access_token"].as_str().unwrap();
    assert!(!admin_trusted(&fixture.router, rotated_access).await);
    assert_eq!(
        call(&fixture.router, "GET", "/users", Some(rotated_access), None)
            .await
            .0,
        StatusCode::FORBIDDEN
    );

    let (owner, _) = fixture.user("member").await;
    let (device, id, _events) = fixture.device("Registered device").await;
    let device_path = format!("/devices/{id}");
    assert_eq!(
        fixture
            .call("PATCH", &device_path, Some(json!({"owner_id":owner["id"]})))
            .await
            .0,
        StatusCode::OK
    );
    assert_eq!(
        call(&public, "GET", &device_path, Some(access), None)
            .await
            .0,
        StatusCode::NOT_FOUND
    );
    let member = login(&public, "member", "user-test-password").await;
    let member_token = member["access_token"].as_str();
    assert_eq!(
        call(&public, "GET", &device_path, member_token, None)
            .await
            .0,
        StatusCode::OK
    );
    for path in [
        "/devices",
        "/groups",
        "/tags",
        "/sessions",
        "/stats",
        "/address-books",
    ] {
        assert_eq!(
            call(&public, "GET", path, member_token, None).await.0,
            StatusCode::OK,
            "{path}"
        );
    }
    assert_eq!(
        call(
            &public,
            "POST",
            "/address-books",
            member_token,
            Some(json!({"name":"Contacts"}))
        )
        .await
        .0,
        StatusCode::CREATED
    );
    assert_eq!(
        call(
            &public,
            "POST",
            "/auth/refresh",
            None,
            Some(json!({"refresh_token":member["refresh_token"]}))
        )
        .await
        .0,
        StatusCode::OK
    );
    assert_eq!(
        call(&public, "GET", "/audit", Some(access), None).await.0,
        StatusCode::FORBIDDEN
    );
    let audit = fixture.call("GET", "/audit?type=login", None).await.1;
    assert!(
        audit["items"]
            .as_array()
            .unwrap()
            .iter()
            .any(|event| event["actor"]["user_id"] == fixture.admin_id
                && event["detail"]["ip"] == "192.0.2.20")
    );
    drop(device);
    fixture.server.shutdown().await.unwrap();
}

#[tokio::test]
async fn ordinary_qr_stays_user_only_across_refresh() {
    let fixture = TestServer::new().await;
    let local = &fixture.router;
    let public = &through_proxy(local, "192.0.2.20");
    let trusted = fixture.admin.as_str();
    let untrusted = login(public, "admin", "admin-test-password").await;
    let untrusted = untrusted["access_token"].as_str().unwrap();
    for (start, approver, poll) in [
        (local, trusted, local),
        (public, trusted, local),
        (local, trusted, public),
        (local, untrusted, local),
    ] {
        let (status, qr, _) = call(start, "POST", "/auth/qr/start", None, None).await;
        assert_eq!(status, StatusCode::OK, "{qr}");
        let path = format!("/auth/qr/{}", qr["qr_id"].as_str().unwrap());
        let (status, body, _) = call(
            public,
            "POST",
            &format!("{path}/approve"),
            Some(approver),
            None,
        )
        .await;
        assert_eq!(status, StatusCode::NO_CONTENT, "{body}");
        let (status, qr, _) = call(poll, "GET", &path, None, None).await;
        assert_eq!(status, StatusCode::OK, "{qr}");
        assert_eq!(qr["status"], "approved");
        let tokens = &qr["tokens"];
        assert!(!admin_trusted(poll, tokens["access_token"].as_str().unwrap()).await);
        let refreshed = refresh(public, tokens).await;
        assert!(!admin_trusted(public, refreshed["access_token"].as_str().unwrap()).await);
        let rotated = refresh(local, &refreshed).await;
        assert!(!admin_trusted(local, rotated["access_token"].as_str().unwrap()).await);
    }
    fixture.server.shutdown().await.unwrap();
}

#[tokio::test]
async fn forwarded_ip_drives_rate_limits_and_is_available_over_the_listener() {
    let fixture = TestServer::new().await;
    for (forwarded, mode) in [("192.0.2.23", "qr"), ("::1", "password"), ("invalid", "qr")] {
        let mut socket = tokio::net::TcpStream::connect(fixture.server.http_addr)
            .await
            .unwrap();
        let request = format!(
            "GET /api/v1/auth/admin-login-mode HTTP/1.1\r\nHost: example.com\r\nConnection: close\r\nX-Forwarded-For: {forwarded}\r\n\r\n"
        );
        socket.write_all(request.as_bytes()).await.unwrap();
        let mut response = String::new();
        socket.read_to_string(&mut response).await.unwrap();
        assert!(response.starts_with("HTTP/1.1 200 OK"), "{response}");
        let (_, body) = response.split_once("\r\n\r\n").unwrap();
        let body: Value = serde_json::from_str(body).unwrap();
        assert_eq!(body, json!({"mode":mode}));
    }
    let limited = through_proxy(&fixture.router, "127.0.0.1, 192.0.2.23");
    for _ in 0..10 {
        assert_eq!(
            call(&limited, "POST", "/auth/qr/start", None, None).await.0,
            StatusCode::OK
        );
    }
    let spoofed = client_router(
        &fixture.router,
        "192.0.2.23:12345",
        &[("x-forwarded-for", "192.0.2.24")],
    );
    assert_eq!(
        call(&spoofed, "POST", "/auth/qr/start", None, None).await.0,
        StatusCode::TOO_MANY_REQUESTS
    );
    let another_client = through_proxy(&fixture.router, "192.0.2.24");
    assert_eq!(
        call(&another_client, "POST", "/auth/qr/start", None, None)
            .await
            .0,
        StatusCode::OK
    );
    fixture.server.shutdown().await.unwrap();
}

#[tokio::test]
async fn management_qr_requires_a_local_admin_and_redeems_once_for_thirty_minutes() {
    let fixture = TestServer::new().await;
    let (_, member) = fixture.user("member").await;
    let public = through_proxy(&fixture.router, "192.0.2.36");
    let phone = login(&fixture.router, "admin", "admin-test-password").await;
    let phone = refresh(&public, &phone).await;
    let phone = phone["access_token"].as_str().unwrap();
    assert!(admin_trusted(&public, phone).await);
    assert_eq!(
        call(&public, "GET", "/users", Some(phone), None).await.0,
        StatusCode::NOT_FOUND
    );
    assert_eq!(
        call(&fixture.router, "GET", "/users", Some(phone), None)
            .await
            .0,
        StatusCode::OK
    );
    let user_only = login(&public, "admin", "admin-test-password").await;
    let browser = client_router(
        &fixture.router,
        "127.0.0.1:12345",
        &[
            ("x-forwarded-for", "127.0.0.1, 192.0.2.41"),
            ("user-agent", "Browser/1.0"),
        ],
    );
    let (status, qr, _) = call(&browser, "POST", "/auth/qr/start?admin=true", None, None).await;
    assert_eq!(status, StatusCode::OK, "{qr}");
    let id = qr["qr_id"].as_str().unwrap();
    let poll_token = qr["poll_token"].as_str().unwrap();
    let payload = reqwest::Url::parse(qr["qr_payload"].as_str().unwrap()).unwrap();
    assert_eq!(payload.scheme(), "kubedesk");
    assert_eq!(payload.host_str(), Some("login"));
    assert_eq!(payload.path(), format!("/{id}"));
    assert!(!payload.as_str().contains(poll_token));
    let qr_parameters: std::collections::HashMap<_, _> =
        payload.query_pairs().into_owned().collect();
    assert_eq!(qr_parameters["v"], "1");
    assert_eq!(qr_parameters["admin"], "true");
    assert_eq!(
        qr_parameters["server"],
        format!("http://{}", fixture.server.http_addr)
    );
    assert_eq!(
        qr_parameters["fp"],
        fixture.server.public_key().fingerprint()
    );

    let path = format!("/auth/qr/{id}");
    let decision = format!("{path}/approve");
    assert_eq!(
        call(&browser, "GET", &path, None, None).await.0,
        StatusCode::UNAUTHORIZED
    );
    assert_eq!(
        call(&public, "GET", &path, Some(&member), None).await.0,
        StatusCode::FORBIDDEN
    );
    let wrong_proof = client_router(&public, "192.0.2.36:12345", &[("x-qr-poll-token", id)]);
    assert_eq!(
        call(&wrong_proof, "GET", &path, None, None).await.0,
        StatusCode::UNAUTHORIZED
    );
    let (status, display, _) = call(&public, "GET", &path, Some(phone), None).await;
    assert_eq!(status, StatusCode::OK, "{display}");
    assert_eq!(
        display,
        json!({"status":"pending","admin":true,"client_ip":"192.0.2.41","user_agent":"Browser/1.0","expires_at":qr["expires_at"]})
    );

    let requester = client_router(
        &browser,
        "127.0.0.1:12345",
        &[("x-qr-poll-token", poll_token)],
    );
    let approval = Some(json!({"approve":true}));
    assert_eq!(
        call(&public, "POST", &decision, Some(&member), approval.clone())
            .await
            .0,
        StatusCode::FORBIDDEN
    );
    let (status, error, _) = call(
        &public,
        "POST",
        &decision,
        user_only["access_token"].as_str(),
        approval.clone(),
    )
    .await;
    assert_eq!(status, StatusCode::FORBIDDEN, "{error}");
    assert_eq!(error["error"]["code"], "qr_approver_untrusted");
    assert_eq!(
        call(&requester, "GET", &path, None, None).await.1,
        json!({"status":"pending"})
    );
    assert_eq!(
        call(&public, "POST", &decision, Some(phone), approval)
            .await
            .0,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        call(&public, "GET", &path, Some(phone), None).await.1,
        json!({"status":"expired"})
    );
    assert_eq!(
        call(&browser, "GET", &path, None, None).await.0,
        StatusCode::UNAUTHORIZED
    );
    let audit = fixture.call("GET", "/audit?type=login", None).await.1;
    let approval = audit["items"]
        .as_array()
        .unwrap()
        .iter()
        .find(|event| event["detail"]["method"] == "qr_admin_approval")
        .unwrap();
    assert_eq!(approval["actor"]["user_id"], fixture.admin_id);
    assert_eq!(
        approval["detail"],
        json!({"method":"qr_admin_approval","approved":true,"client_ip":"192.0.2.41","user_agent":"Browser/1.0"})
    );
    OffsetDateTime::parse(
        approval["at"].as_str().unwrap(),
        &time::format_description::well_known::Rfc3339,
    )
    .unwrap();

    let before = OffsetDateTime::now_utc().unix_timestamp();
    let (first, second) = tokio::join!(
        call(&requester, "GET", &path, None, None),
        call(&requester, "GET", &path, None, None)
    );
    let after = OffsetDateTime::now_utc().unix_timestamp();
    assert_eq!(first.0, StatusCode::OK);
    assert_eq!(second.0, StatusCode::OK);
    let (approved, expired) = if first.1["status"] == "approved" {
        (first.1, second.1)
    } else {
        (second.1, first.1)
    };
    assert_eq!(expired, json!({"status":"expired"}));
    assert_eq!(approved["status"], "approved");
    let tokens = &approved["tokens"];
    assert_eq!(tokens["expires_in"], 1800);
    assert!(tokens.get("refresh_token").is_none());
    let access = tokens["access_token"].as_str().unwrap();
    assert!(!admin_trusted(&public, access).await);
    let mut payload = claims(access);
    let expires = payload["exp"].as_i64().unwrap();
    assert!((before..=after).contains(&(expires - 1800)));
    assert_eq!(
        OffsetDateTime::parse(
            tokens["expires_at"].as_str().unwrap(),
            &time::format_description::well_known::Rfc3339
        )
        .unwrap()
        .unix_timestamp(),
        expires
    );
    assert_eq!(
        call(&public, "GET", "/users", Some(access), None).await.0,
        StatusCode::OK
    );
    assert_eq!(
        call(&public, "GET", "/login-logs", Some(access), None)
            .await
            .0,
        StatusCode::OK
    );
    assert_eq!(
        call(
            &public,
            "POST",
            "/auth/login/unlock",
            Some(access),
            Some(json!({"username":"admin"}))
        )
        .await
        .0,
        StatusCode::NOT_FOUND
    );
    assert_eq!(
        call(
            &public,
            "POST",
            "/auth/refresh",
            None,
            Some(json!({"refresh_token":access}))
        )
        .await
        .0,
        StatusCode::UNAUTHORIZED
    );

    let next_qr = call(&browser, "POST", "/auth/qr/start?admin=true", None, None)
        .await
        .1;
    let next_decision = format!("/auth/qr/{}/approve", next_qr["qr_id"].as_str().unwrap());
    assert_eq!(
        call(&public, "POST", &next_decision, Some(access), None)
            .await
            .0,
        StatusCode::FORBIDDEN
    );

    // Use the local test server's signing key to exercise expiration without a wall-clock wait.
    let identity = kd_server::load_identity(fixture._dir.path()).unwrap().0;
    let key = signature::Ed25519KeyPair::from_seed_unchecked(identity.to_seed().as_ref()).unwrap();
    payload["exp"] = json!(OffsetDateTime::now_utc().unix_timestamp());
    let header = access.split('.').next().unwrap();
    let message = format!(
        "{header}.{}",
        BASE64_URL_SAFE_NO_PAD.encode(serde_json::to_vec(&payload).unwrap())
    );
    let expired = format!(
        "{message}.{}",
        BASE64_URL_SAFE_NO_PAD.encode(key.sign(message.as_bytes()).as_ref())
    );
    assert_eq!(
        call(&public, "GET", "/users", Some(&expired), None).await.0,
        StatusCode::NOT_FOUND
    );
    assert_eq!(
        call(&public, "GET", "/auth/me", Some(&expired), None)
            .await
            .0,
        StatusCode::UNAUTHORIZED
    );
    fixture.server.shutdown().await.unwrap();
}
