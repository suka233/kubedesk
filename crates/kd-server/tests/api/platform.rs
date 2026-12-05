use super::*;
use axum::{
    http::{HeaderValue, header},
    response::Response,
};
use kd_crypto::ServerHandshake;
use kd_proto::v1::{
    ConnectErrorCode, ConnectRequest, RegisterStatus, RendezvousMessage,
    rendezvous_message::Payload,
};
use kd_rendezvous::Error;
use kd_transport::{Connector, Target, websocket::WebSocketConnector};
use prost::Message;
use sqlx::{Connection, SqliteConnection, sqlite::SqliteConnectOptions};

const TOKEN: &str = "test-platform-token";
const LOCAL: &str = "127.0.0.1:12345";

async fn request(
    server: &RunningServer,
    method: &str,
    path: &str,
    token: Option<&str>,
    peer: &str,
    forwarded: Option<&str>,
    body: Option<Value>,
) -> Response {
    let mut request = Request::builder()
        .method(method)
        .uri(format!("/api/platform{path}"));
    if let Some(token) = token {
        request = request.header(header::AUTHORIZATION, format!("Bearer {token}"));
    }
    if let Some(ip) = forwarded {
        request = request.header("X-Forwarded-For", ip);
    }
    if body.is_some() {
        request = request.header(header::CONTENT_TYPE, "application/json");
    }
    let mut request = request
        .body(body.map_or_else(Body::empty, |body| Body::from(body.to_string())))
        .unwrap();
    request
        .extensions_mut()
        .insert(ConnectInfo(peer.parse::<std::net::SocketAddr>().unwrap()));
    server.router().oneshot(request).await.unwrap()
}

async fn call_platform(
    server: &RunningServer,
    method: &str,
    path: &str,
    body: Option<Value>,
) -> (StatusCode, Value) {
    let response = request(server, method, path, Some(TOKEN), LOCAL, None, body).await;
    let status = response.status();
    let bytes = to_bytes(response.into_body(), 2 * 1024 * 1024)
        .await
        .unwrap();
    let body = if bytes.is_empty() {
        Value::Null
    } else {
        serde_json::from_slice(&bytes).unwrap()
    };
    (status, body)
}

async fn get(server: &RunningServer, path: &str) -> Value {
    let (status, body) = call_platform(server, "GET", path, None).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    body
}

fn enabled(dir: &tempfile::TempDir) -> Config {
    let mut config = config(dir);
    let path = dir.path().join("platform-token");
    std::fs::write(&path, format!("  {TOKEN}\n")).unwrap();
    config.platform_token_file = Some(path);
    config
}

async fn db(config: &Config) -> SqliteConnection {
    SqliteConnection::connect_with(
        &SqliteConnectOptions::new()
            .filename(config.data_dir.join("devices.sqlite3"))
            .create_if_missing(true)
            .foreign_keys(false)
            .busy_timeout(Duration::from_secs(5)),
    )
    .await
    .unwrap()
}

async fn peer(
    server: &RunningServer,
    id: &str,
    controller: bool,
) -> (ControlConnection, Arc<DeviceIdentity>) {
    let key = Arc::new(DeviceIdentity::generate().unwrap());
    let control = connect_control(server, key.clone()).await;
    let actual = if controller {
        control
            .register_controller(Some(id.into()), id, Platform::Linux, vec![])
            .await
    } else {
        control
            .register(Some(id.into()), id, Platform::Linux, vec![])
            .await
    }
    .unwrap();
    assert_eq!(actual, id);
    (control, key)
}

fn operation() -> Value {
    json!({"actor": " operator ", "reason": "example reason"})
}

async fn ban(
    server: &RunningServer,
    kind: &str,
    value: &str,
    expires: Option<String>,
) -> (StatusCode, Value) {
    let mut body = operation();
    body["kind"] = json!(kind);
    body["value"] = json!(value);
    body["expires_at"] = json!(expires);
    call_platform(server, "POST", "/bans", Some(body)).await
}

async fn revoke(server: &RunningServer, id: &Value) {
    let path = format!("/bans/{}/revoke", id.as_str().unwrap());
    let (status, body) = call_platform(server, "POST", &path, Some(operation())).await;
    assert_eq!(status, StatusCode::NO_CONTENT, "{body}");
}

async fn terminate(server: &RunningServer, id: &str) {
    let (status, body) = call_platform(
        server,
        "POST",
        &format!("/sessions/{id}/terminate"),
        Some(operation()),
    )
    .await;
    assert_eq!(status, StatusCode::NO_CONTENT, "{body}");
}

async fn verify_rejected(control: &ControlConnection, id: &str, code: ConnectErrorCode) {
    assert!(matches!(
        control.connect_request(id, vec![]).await,
        Err(Error::ConnectRejected(actual)) if actual == code
    ));
}

async fn verify_registration_blocked(control: &ControlConnection, id: Option<String>) {
    assert!(matches!(
        control
            .register(id, "Registration", Platform::Linux, vec![])
            .await,
        Err(Error::RegistrationRejected(RegisterStatus::Blocked))
    ));
}

async fn report(control: &ControlConnection, session: &str, path: &str, ended: bool) {
    control
        .report_session(SessionReport {
            session_id: session.into(),
            path: path.into(),
            ended,
            bytes: 777,
            agent_action: None,
        })
        .await
        .unwrap();
}

async fn wait_event(
    events: &mut tokio::sync::broadcast::Receiver<Event>,
    matches: impl Fn(&Event) -> bool,
) {
    tokio::time::timeout(Duration::from_secs(3), async {
        loop {
            if matches(&events.recv().await.unwrap()) {
                return;
            }
        }
    })
    .await
    .unwrap();
}

#[tokio::test]
async fn platform_authentication_hides_routes_and_unconfigured_servers_write_no_events() {
    let dir = tempfile::tempdir().unwrap();
    let config = config(&dir);
    let server = kd_server::start(config.clone()).await.unwrap();
    for (method, path) in [
        ("GET", "/overview"),
        ("DELETE", "/bans"),
        ("GET", "/unknown"),
    ] {
        let response = request(&server, method, path, Some(TOKEN), LOCAL, None, None).await;
        assert_eq!(response.status(), StatusCode::NOT_FOUND);
        assert!(response.headers().get(header::ALLOW).is_none());
    }
    let (device, _) = peer(&server, "target", false).await;
    let (controller, _) = peer(&server, "controller", true).await;
    let plan = controller.connect_request("target", vec![]).await.unwrap();
    report(&device, &plan.session_id, "direct", true).await;
    let mut conn = db(&config).await;
    let count: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM platform_events")
        .fetch_one(&mut conn)
        .await
        .unwrap();
    assert_eq!(count, 0);
    conn.close().await.unwrap();
    server.shutdown().await.unwrap();

    let server = kd_server::start(enabled(&dir)).await.unwrap();
    for (peer, forwarded) in [
        ("192.0.2.1:12345", None),
        ("192.0.2.1:12345", Some("127.0.0.1")),
        (LOCAL, Some("127.0.0.1, 192.0.2.5")),
        (LOCAL, Some("invalid")),
    ] {
        let response = request(
            &server,
            "DELETE",
            "/overview",
            Some(TOKEN),
            peer,
            forwarded,
            None,
        )
        .await;
        assert_eq!(response.status(), StatusCode::NOT_FOUND);
        assert!(response.headers().get(header::ALLOW).is_none());
    }
    for token in [None, Some("wrong"), Some("test-platform-tokeN")] {
        let response = request(&server, "GET", "/metrics", token, LOCAL, None, None).await;
        assert_eq!(response.status(), StatusCode::UNAUTHORIZED);
    }
    assert_eq!(
        get(&server, "/overview").await["totals"]["registrations"]["ok"],
        0
    );
    assert_eq!(
        call_platform(&server, "GET", "/unknown", None).await.0,
        StatusCode::NOT_FOUND
    );
    server.shutdown().await.unwrap();
}

#[tokio::test]
async fn platform_migrates_existing_data_and_lists_devices_and_sessions_across_tenants() {
    let dir = tempfile::tempdir().unwrap();
    let config = enabled(&dir);
    let mut conn = db(&config).await;
    sqlx::migrate!("./migrations")
        .run_to(9, &mut conn)
        .await
        .unwrap();
    sqlx::raw_sql(
        "INSERT INTO tenants (id) VALUES ('second');
         INSERT INTO devices (id, pubkey, name, platform, created_at, last_seen_at, tenant_id)
         VALUES ('legacy-default', x'0102', 'Default Desk', 3, 1, 7, 'default'),
                ('legacy-second', x'0304', 'Second Desk', 3, 2, 8, 'second');
         INSERT INTO sessions (id, controller_device_id, device_id, device_key, controller_connection,
                               device_connection, path, started_at, ended_at, confirmed, bytes, tenant_id)
         VALUES ('default-session', 'legacy-second', 'legacy-default', x'0102', 1, 2, 'direct', 1, 6, 1, 33, 'default'),
                ('second-session', 'legacy-default', 'legacy-second', x'0304', 2, 1, 'relay', 2, 6, 1, 44, 'second');",
    ).execute(&mut conn).await.unwrap();
    conn.close().await.unwrap();

    let server = kd_server::start(config).await.unwrap();
    let first = get(&server, "/devices?limit=1&online=false").await;
    let item = &first["items"][0];
    assert_eq!(item["id"], "legacy-second");
    assert_eq!(item["tenant_id"], "second");
    assert_eq!(item["created_at"], "1970-01-01T00:00:00.002Z");
    assert_eq!(item["ip"], Value::Null);
    assert_eq!(item["owner"], Value::Null);
    let next = first["next_cursor"].as_str().unwrap();
    let next = get(
        &server,
        &format!("/devices?limit=1&online=false&cursor={next}"),
    )
    .await;
    assert_eq!(next["items"][0]["tenant_id"], "default");
    assert_eq!(next["next_cursor"], Value::Null);
    assert_eq!(
        get(&server, "/devices?q=SECOND%20DESK").await["items"][0]["id"],
        "legacy-second"
    );
    assert_eq!(
        get(&server, "/devices?q=LEGACY-S").await["items"][0]["id"],
        "legacy-second"
    );
    let device = get(&server, "/devices/LEGACY-SECOND").await;
    let history = device["recent_sessions"].as_array().unwrap();
    assert_eq!(history.len(), 2);
    assert_eq!(history[0]["id"], "second-session");
    assert_eq!(history[0]["bytes"], 44);
    assert_eq!(history[0]["device_ip"], Value::Null);
    assert_eq!(history[1]["id"], "default-session");
    assert_eq!(history[1]["bytes"], 0);
    assert_eq!(
        call_platform(&server, "GET", "/devices/absent", None)
            .await
            .0,
        StatusCode::NOT_FOUND
    );
    let sessions = get(&server, "/sessions?active=false").await;
    assert_eq!(sessions["items"][0]["tenant_id"], "second");
    assert_eq!(sessions["items"][1]["tenant_id"], "default");
    let filtered = get(&server, "/sessions?device=LEGACY-SECOND&controller=legacy-default&since=1970-01-01T00%3A00%3A00.002Z").await;
    assert_eq!(filtered["items"].as_array().unwrap().len(), 1);
    assert_eq!(filtered["items"][0]["id"], "second-session");
    terminate(&server, "second-session").await;
    server.shutdown().await.unwrap();
}

async fn raw_connect_error(server: &RunningServer, key: &DeviceIdentity, target: &str) -> i32 {
    async fn send(stream: &mut kd_transport::BoxSendStream, bytes: &[u8]) {
        stream.write_u32(bytes.len() as u32).await.unwrap();
        stream.write_all(bytes).await.unwrap();
        stream.flush().await.unwrap();
    }
    async fn receive(stream: &mut kd_transport::BoxRecvStream) -> Vec<u8> {
        let length = stream.read_u32().await.unwrap();
        let mut bytes = vec![0; length as usize];
        stream.read_exact(&mut bytes).await.unwrap();
        bytes
    }
    let link = WebSocketConnector
        .connect(&Target::WebSocket(format!(
            "ws://{}/kd/ws",
            server.http_addr
        )))
        .await
        .unwrap();
    let (mut writer, mut reader) = link.open_stream().await.unwrap();
    let mut noise = ServerHandshake::initiator(key, server.public_key()).unwrap();
    send(&mut writer, &noise.write_message(&[]).unwrap()).await;
    noise.read_message(&receive(&mut reader).await).unwrap();
    let mut noise = noise.finish().unwrap();
    let request = RendezvousMessage {
        payload: Some(Payload::ConnectRequest(ConnectRequest {
            target_id: target.into(),
            ..Default::default()
        })),
    };
    send(
        &mut writer,
        &noise.write_message(&request.encode_to_vec()).unwrap(),
    )
    .await;
    let reply = noise.read_message(&receive(&mut reader).await).unwrap();
    let Some(Payload::ConnectError(error)) =
        RendezvousMessage::decode(reply.as_slice()).unwrap().payload
    else {
        panic!("expected ConnectError");
    };
    error.code
}

#[tokio::test]
async fn platform_device_ban_evicts_ends_sessions_blocks_both_roles_and_revokes() {
    let dir = tempfile::tempdir().unwrap();
    let server = kd_server::start(enabled(&dir)).await.unwrap();
    let (target, key) = peer(&server, "banned-host", false).await;
    let (controller, _) = peer(&server, "caller", true).await;
    let mut target_events = target.events();
    let mut controller_events = controller.events();
    let plan = controller
        .connect_request("banned-host", vec![])
        .await
        .unwrap();
    report(&target, &plan.session_id, "direct", false).await;

    let (first, second) = tokio::join!(
        ban(&server, "device", "BANNED-HOST", None),
        ban(&server, "device", "banned-host", None)
    );
    let ((created, banned), (conflict, duplicate)) = if first.0 == StatusCode::CREATED {
        (first, second)
    } else {
        (second, first)
    };
    assert_eq!(created, StatusCode::CREATED);
    assert_eq!(conflict, StatusCode::CONFLICT, "{duplicate}");
    assert_eq!(duplicate["error"]["ban_id"], banned["id"]);
    assert_eq!(banned["value"], "banned-host");
    assert_eq!(banned["actor"], " operator ");
    let terminated = |event: &Event| matches!(event, Event::TerminateSession(event) if event.session_id == plan.session_id);
    wait_event(&mut controller_events, terminated).await;
    wait_event(&mut target_events, terminated).await;
    wait_event(&mut target_events, |event| {
        matches!(event, Event::Disconnected)
    })
    .await;
    target.disconnect();
    let device = get(&server, "/devices/banned-host").await;
    assert_eq!(device["online"], false);
    assert_eq!(device["blocked"]["ban_id"], banned["id"]);
    assert!(device["recent_sessions"][0]["ended_at"].is_string());

    let reconnect = connect_control(&server, key.clone()).await;
    verify_registration_blocked(&reconnect, None).await;
    verify_registration_blocked(&reconnect, Some("renamed-host".into())).await;
    verify_rejected(&controller, "banned-host", ConnectErrorCode::Blocked).await;
    assert_eq!(
        tokio::time::timeout(
            Duration::from_secs(3),
            raw_connect_error(&server, &key, "caller")
        )
        .await
        .unwrap(),
        ConnectErrorCode::Blocked as i32
    );
    revoke(&server, &banned["id"]).await;
    revoke(&server, &banned["id"]).await;
    assert_eq!(get(&server, "/bans?active=true").await["items"], json!([]));
    assert_eq!(
        get(&server, "/bans?kind=device").await["items"][0]["revoked_by"],
        " operator "
    );
    assert_eq!(
        reconnect
            .register(None, "Restored", Platform::Linux, vec![])
            .await
            .unwrap(),
        "banned-host"
    );
    assert!(
        controller
            .connect_request("banned-host", vec![])
            .await
            .is_ok()
    );
    let events = get(&server, "/events").await;
    let events = events["items"].as_array().unwrap();
    assert_eq!(
        events
            .iter()
            .filter(|event| event["type"] == "ban.revoke")
            .count(),
        1
    );
    assert!(events.iter().any(|event| event["type"] == "session.end"
        && event["session_id"] == plan.session_id
        && event["terminated_by"] == "platform"));
    server.shutdown().await.unwrap();
}

#[tokio::test]
async fn platform_device_bans_expire_on_the_next_check() {
    let dir = tempfile::tempdir().unwrap();
    let server = kd_server::start(enabled(&dir)).await.unwrap();
    assert_eq!(
        ban(
            &server,
            "device",
            "expired-host",
            Some("2000-01-01T00:00:00Z".into())
        )
        .await
        .0,
        StatusCode::BAD_REQUEST
    );
    let expiry = (time::OffsetDateTime::now_utc() + time::Duration::seconds(2))
        .format(&time::format_description::well_known::Rfc3339)
        .unwrap();
    assert_eq!(
        ban(&server, "device", "expired-host", Some(expiry)).await.0,
        StatusCode::CREATED
    );
    let host = connect_control(&server, Arc::new(DeviceIdentity::generate().unwrap())).await;
    verify_registration_blocked(&host, Some("expired-host".into())).await;
    tokio::time::sleep(Duration::from_secs(2)).await;
    assert_eq!(
        host.register(
            Some("expired-host".into()),
            "Available",
            Platform::Linux,
            vec![]
        )
        .await
        .unwrap(),
        "expired-host"
    );
    assert_eq!(get(&server, "/bans?active=true").await["items"], json!([]));
    assert_eq!(
        ban(&server, "device", "expired-host", None).await.0,
        StatusCode::CREATED
    );
    server.shutdown().await.unwrap();
}

#[tokio::test]
async fn platform_ip_bans_use_trusted_websocket_addresses_and_canonical_networks() {
    let dir = tempfile::tempdir().unwrap();
    let server = kd_server::start(enabled(&dir)).await.unwrap();
    let router = server.router().layer(axum::middleware::map_request(
        |mut request: axum::extract::Request| async move {
            if let Some(ip) = request
                .uri()
                .query()
                .and_then(|query| query.strip_prefix("source="))
            {
                let header = HeaderValue::from_str(ip).unwrap();
                request.headers_mut().insert("x-forwarded-for", header);
            }
            request
        },
    ));
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let proxy_addr = listener.local_addr().unwrap();
    let proxy = tokio::spawn(async move {
        axum::serve(
            listener,
            router.into_make_service_with_connect_info::<std::net::SocketAddr>(),
        )
        .await
        .unwrap();
    });
    let info = discover_with_pin(
        &format!("http://{}", server.http_addr),
        &mut ServerPin::Manual(server.public_key()),
    )
    .await
    .unwrap()
    .0;
    let at = async |ip: &str| {
        let mut info = info.clone();
        info.ws = format!("ws://{proxy_addr}/kd/ws?source={ip}");
        ControlConnection::connect(
            info,
            Arc::new(DeviceIdentity::generate().unwrap()),
            Transports::websocket_only(),
        )
        .await
        .unwrap()
    };
    let target = at("::ffff:192.0.2.10").await;
    let mut events = target.events();
    let id = target
        .register(
            Some("ip-device".into()),
            "IP Device",
            Platform::Linux,
            vec![],
        )
        .await
        .unwrap();
    let (controller, _) = peer(&server, "ip-caller", true).await;
    let plan = controller.connect_request(&id, vec![]).await.unwrap();
    assert_eq!(
        get(&server, "/devices?online=true&q=192.0.2.10").await["items"][0]["ip"],
        "192.0.2.10"
    );
    let sessions = get(&server, "/sessions?ip=192.0.2.10&active=true").await;
    assert_eq!(sessions["items"][0]["id"], plan.session_id);
    assert_eq!(sessions["items"][0]["controller_ip"], "127.0.0.1");

    assert_eq!(
        ban(&server, "ip", "192.0.2.5/33", None).await.0,
        StatusCode::BAD_REQUEST
    );
    let (status, single) = ban(&server, "ip", "192.0.2.10", None).await;
    assert_eq!(status, StatusCode::CREATED, "{single}");
    assert_eq!(single["value"], "192.0.2.10/32");
    wait_event(&mut events, |event| matches!(event, Event::Disconnected)).await;
    target.disconnect();
    verify_registration_blocked(&at("192.0.2.10").await, None).await;
    assert!(get(&server, "/devices/ip-device").await["recent_sessions"][0]["ended_at"].is_string());
    assert_eq!(get(&server, "/devices/ip-device").await["ip"], "192.0.2.10");
    revoke(&server, &single["id"]).await;

    let (status, cidr) = ban(&server, "ip", "192.0.2.129/25", None).await;
    assert_eq!(status, StatusCode::CREATED, "{cidr}");
    assert_eq!(cidr["value"], "192.0.2.128/25");
    assert_eq!(
        ban(&server, "ip", "192.0.2.128/25", None).await.0,
        StatusCode::CONFLICT
    );
    verify_registration_blocked(&at("192.0.2.160").await, None).await;
    assert!(
        at("192.0.2.15")
            .await
            .register(None, "Outside", Platform::Linux, vec![])
            .await
            .is_ok()
    );
    proxy.abort();
    server.shutdown().await.unwrap();
}

fn limits() -> Value {
    json!({
        "connects_per_minute_per_controller": 0,
        "connects_per_minute_per_ip": 0,
        "distinct_targets_per_day_per_controller": 0,
        "registrations_per_hour_per_ip": 0,
        "relay_bytes_per_second_per_session": 0,
    })
}

async fn set_limits(server: &RunningServer, value: Value) {
    let mut body = value.clone();
    body["actor"] = json!("operator");
    let (status, result) = call_platform(server, "PUT", "/limits", Some(body)).await;
    assert_eq!(status, StatusCode::OK, "{result}");
    assert_eq!(result, value);
    assert_eq!(get(server, "/limits").await, value);
}

#[tokio::test]
async fn platform_limits_control_requests_new_registrations_and_confirmed_distinct_targets() {
    let dir = tempfile::tempdir().unwrap();
    let server = kd_server::start(enabled(&dir)).await.unwrap();
    assert_eq!(get(&server, "/limits").await, limits());
    let (a, _) = peer(&server, "caller-a", true).await;
    let (b, _) = peer(&server, "caller-b", true).await;
    let (_first, _) = peer(&server, "first-target", false).await;
    let (second, _) = peer(&server, "second-target", false).await;

    let mut value = limits();
    value["connects_per_minute_per_controller"] = json!(1);
    set_limits(&server, value).await;
    verify_rejected(&a, "missing", ConnectErrorCode::NotFound).await;
    verify_rejected(&a, "missing", ConnectErrorCode::RateLimited).await;
    verify_rejected(&b, "missing", ConnectErrorCode::NotFound).await;

    let mut value = limits();
    value["connects_per_minute_per_ip"] = json!(1);
    set_limits(&server, value).await;
    verify_rejected(&a, "missing", ConnectErrorCode::NotFound).await;
    verify_rejected(&b, "missing", ConnectErrorCode::RateLimited).await;

    let mut value = limits();
    value["distinct_targets_per_day_per_controller"] = json!(1);
    set_limits(&server, value).await;
    let pending = a.connect_request("first-target", vec![]).await.unwrap();
    verify_rejected(&a, "second-target", ConnectErrorCode::RateLimited).await;
    terminate(&server, &pending.session_id).await;
    let selected = a.connect_request("second-target", vec![]).await.unwrap();
    report(&second, &selected.session_id, "direct", true).await;
    verify_rejected(&a, "first-target", ConnectErrorCode::RateLimited).await;
    assert!(a.connect_request("second-target", vec![]).await.is_ok());

    let mut value = limits();
    value["registrations_per_hour_per_ip"] = json!(1);
    set_limits(&server, value).await;
    let (new, _) = peer(&server, "new-host", false).await;
    assert!(
        new.register(None, "Already registered", Platform::Linux, vec![])
            .await
            .is_ok()
    );
    let other = connect_control(&server, Arc::new(DeviceIdentity::generate().unwrap())).await;
    assert!(matches!(
        other
            .register(None, "Another registration", Platform::Linux, vec![])
            .await,
        Err(Error::RegistrationRejected(RegisterStatus::RateLimited))
    ));
    let overview = get(&server, "/overview").await;
    assert_eq!(overview["totals"]["registrations"]["rate_limited"], 1);
    assert_eq!(overview["totals"]["connects"]["rate_limited"], 4);
    assert_eq!(overview["totals"]["sessions"]["unconfirmed"], 1);
    server.shutdown().await.unwrap();
}

#[tokio::test]
async fn platform_same_tenant_authenticated_device_does_not_consume_connection_limits() {
    let fixture = TestServer::with_config(|config| {
        let path = config.data_dir.join("platform-token");
        std::fs::write(&path, TOKEN).unwrap();
        config.platform_token_file = Some(path);
    })
    .await;
    let server = &fixture.server;
    let (managed, _) = peer(server, "managed-caller", true).await;
    let (anonymous, _) = peer(server, "guest-caller", true).await;
    let (first, _) = peer(server, "first-desk", false).await;
    let (second, _) = peer(server, "second-desk", false).await;
    let (_outside, _) = peer(server, "outside-desk", false).await;
    let (user, login) = fixture.user("operator").await;
    managed
        .publish_claim_code("test-claim-code".into())
        .await
        .unwrap();
    let (status, device, _) = call(
        &fixture.router,
        "POST",
        "/devices/managed-caller/claim",
        Some(&login),
        Some(json!({"code": "test-claim-code"})),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{device}");
    assert_eq!(device["owner"]["id"], user["id"]);
    let mut conn = db(&config(&fixture._dir)).await;
    sqlx::raw_sql(
        "INSERT INTO tenants (id) VALUES ('second');
                   UPDATE devices SET tenant_id = 'second' WHERE id = 'outside-desk'",
    )
    .execute(&mut conn)
    .await
    .unwrap();
    conn.close().await.unwrap();

    let mut value = limits();
    for name in [
        "connects_per_minute_per_controller",
        "connects_per_minute_per_ip",
        "distinct_targets_per_day_per_controller",
        "relay_bytes_per_second_per_session",
    ] {
        value[name] = json!(1);
    }
    set_limits(server, value).await;
    let first_plan = managed.connect_request("first-desk", vec![]).await.unwrap();
    report(&first, &first_plan.session_id, "direct", false).await;
    let plan = managed
        .connect_request("second-desk", vec![])
        .await
        .unwrap();
    assert_eq!(
        get(server, "/sessions?controller=managed-caller").await["items"][0]["controller_user"]["id"],
        user["id"]
    );
    let (device_relay, controller_relay) = tokio::join!(
        second.relay_bind(&plan.token, PeerRole::Device),
        managed.relay_bind(&plan.token, PeerRole::Controller)
    );
    let device_relay = device_relay.unwrap();
    let controller_relay = controller_relay.unwrap();
    report(&second, &plan.session_id, "relay", false).await;

    // The per-session limit is one byte per second. This transfer is larger
    // than the burst and can finish promptly only with the managed exemption.
    let sent = vec![42; 4096];
    let (mut writer, mut reverse_reader) = controller_relay.open_stream().await.unwrap();
    tokio::time::timeout(Duration::from_secs(3), async {
        let (_, read) = tokio::join!(
            async {
                writer.write_all(&sent).await.unwrap();
                writer.shutdown().await.unwrap();
            },
            async {
                let (mut reverse_writer, mut reader) = device_relay.accept_stream().await.unwrap();
                reverse_writer.shutdown().await.unwrap();
                let mut data = Vec::new();
                reader.read_to_end(&mut data).await.unwrap();
                data
            }
        );
        assert_eq!(reverse_reader.read(&mut [0; 1]).await.unwrap(), 0);
        assert_eq!(sent, read);
    })
    .await
    .unwrap();
    // Neither managed connection consumed the shared IP budget.
    assert!(
        anonymous
            .connect_request("first-desk", vec![])
            .await
            .is_ok()
    );
    verify_rejected(&managed, "outside-desk", ConnectErrorCode::RateLimited).await;
    assert!(managed.connect_request("first-desk", vec![]).await.is_ok());
    fixture.server.shutdown().await.unwrap();
}

#[tokio::test]
async fn platform_events_and_metrics_record_confirmed_relay_and_explicit_termination() {
    let dir = tempfile::tempdir().unwrap();
    let server = kd_server::start(enabled(&dir)).await.unwrap();
    let (device, _) = peer(&server, "target", false).await;
    let (controller, _) = peer(&server, "caller", true).await;
    let mut device_events = device.events();
    let mut controller_events = controller.events();
    let plan = controller.connect_request("target", vec![]).await.unwrap();
    let (device_relay, controller_relay) = tokio::join!(
        device.relay_bind(&plan.token, PeerRole::Device),
        controller.relay_bind(&plan.token, PeerRole::Controller)
    );
    let device_relay = device_relay.unwrap();
    let controller_relay = controller_relay.unwrap();
    assert_eq!(
        get(&server, "/overview").await["sessions"],
        json!({"direct":0,"relay":0,"pending":1})
    );
    report(&device, &plan.session_id, "relay", false).await;
    report(&device, &plan.session_id, "relay", false).await;

    let payload = vec![7; 256];
    controller_relay
        .send_datagram(payload.clone().into())
        .await
        .unwrap();
    let received = tokio::time::timeout(Duration::from_secs(3), device_relay.recv_datagram())
        .await
        .unwrap()
        .unwrap();
    assert_eq!(received.as_ref(), payload);
    let overview = get(&server, "/overview").await;
    assert_eq!(
        overview["sessions"],
        json!({"direct":0,"relay":1,"pending":0})
    );
    assert_eq!(overview["totals"]["relay_bytes"], payload.len());
    assert_eq!(overview["relay_bytes_per_second"], payload.len() / 10);
    assert_eq!(overview["totals"]["sessions"]["relay"], 1);
    assert_eq!(
        get(&server, "/sessions?active=true").await["items"][0]["bytes"],
        payload.len()
    );

    terminate(&server, &plan.session_id).await;
    terminate(&server, &plan.session_id).await;
    let terminated = |event: &Event| matches!(event, Event::TerminateSession(event) if event.session_id == plan.session_id);
    wait_event(&mut controller_events, terminated).await;
    wait_event(&mut device_events, terminated).await;
    tokio::time::timeout(Duration::from_secs(3), async {
        tokio::join!(device_relay.closed(), controller_relay.closed());
    })
    .await
    .unwrap();
    assert_eq!(
        call_platform(
            &server,
            "POST",
            "/sessions/missing/terminate",
            Some(operation())
        )
        .await
        .0,
        StatusCode::NOT_FOUND
    );

    verify_rejected(&controller, "missing", ConnectErrorCode::NotFound).await;
    let (_, banned) = ban(&server, "device", "unused", None).await;
    revoke(&server, &banned["id"]).await;
    set_limits(&server, limits()).await;

    let first = get(&server, "/events?limit=2").await;
    let next = first["next_after"].as_i64().unwrap();
    let rest = get(&server, &format!("/events?after={next}")).await;
    assert_eq!(first["oldest"], 1);
    assert_eq!(first["gap"], false);
    let all = first["items"]
        .as_array()
        .unwrap()
        .iter()
        .chain(rest["items"].as_array().unwrap())
        .collect::<Vec<_>>();
    assert!(
        all.windows(2)
            .all(|pair| pair[0]["seq"].as_i64() < pair[1]["seq"].as_i64())
    );
    assert_eq!(rest["next_after"], all.last().unwrap()["seq"]);
    for event in &all {
        let kind = event["type"].as_str().unwrap();
        let fields: &[&str] = match kind {
            "register" => &[
                "device_id",
                "tenant_id",
                "ip",
                "platform",
                "app_version",
                "controller_only",
                "new",
                "result",
            ],
            "connect" => &[
                "controller_id",
                "controller_ip",
                "controller_user_id",
                "target_id",
                "result",
            ],
            "session.start" => &[
                "session_id",
                "tenant_id",
                "controller_id",
                "device_id",
                "path",
                "controller_ip",
                "device_ip",
            ],
            "session.end" => &[
                "session_id",
                "bytes",
                "duration_ms",
                "confirmed",
                "terminated_by",
            ],
            "ban.create" => &[
                "id",
                "kind",
                "value",
                "reason",
                "actor",
                "created_at",
                "expires_at",
                "revoked_at",
                "revoked_by",
            ],
            "ban.revoke" => &["ban_id", "actor", "reason"],
            "limits.update" => &[
                "connects_per_minute_per_controller",
                "connects_per_minute_per_ip",
                "distinct_targets_per_day_per_controller",
                "registrations_per_hour_per_ip",
                "relay_bytes_per_second_per_session",
                "actor",
            ],
            _ => panic!("unexpected platform event {kind}"),
        };
        for field in fields {
            assert!(
                event.get(*field).is_some(),
                "{kind} missing {field}: {event}"
            );
        }
        assert_eq!(event["at"].as_str().unwrap().len(), 24);
        if kind == "connect" {
            assert_eq!(event.get("session_id").is_some(), event["result"] == "ok");
        }
    }
    assert_eq!(all.len(), 9);
    let end = all
        .iter()
        .find(|event| event["type"] == "session.end")
        .unwrap();
    assert_eq!(end["terminated_by"], "platform");
    assert_eq!(end["bytes"], payload.len());
    assert_eq!(end["confirmed"], true);
    assert_eq!(end["actor"], " operator ");
    assert_eq!(end["reason"], "example reason");

    let response = request(&server, "GET", "/metrics", Some(TOKEN), LOCAL, None, None).await;
    assert_eq!(response.status(), StatusCode::OK);
    assert_eq!(
        response.headers()[header::CONTENT_TYPE],
        "text/plain; version=0.0.4; charset=utf-8"
    );
    let text = to_bytes(response.into_body(), 64 * 1024).await.unwrap();
    let text = std::str::from_utf8(&text).unwrap();
    assert!(text.ends_with('\n'));
    let mut lines = text.lines();
    for (name, kind, label, values) in [
        ("online_devices", "gauge", "", &[""][..]),
        ("online_controllers", "gauge", "", &[""][..]),
        (
            "active_sessions",
            "gauge",
            "path",
            &["direct", "relay", "pending"][..],
        ),
        ("relay_bytes_total", "counter", "", &[""][..]),
        (
            "registrations_total",
            "counter",
            "result",
            &["ok", "rejected", "blocked", "rate_limited"][..],
        ),
        (
            "connects_total",
            "counter",
            "result",
            &[
                "ok",
                "offline",
                "not_found",
                "rejected",
                "pending_approval",
                "blocked",
                "rate_limited",
            ][..],
        ),
        ("active_bans", "gauge", "kind", &["device", "ip"][..]),
    ] {
        let name = format!("kubedesk_{name}");
        assert_eq!(lines.next().unwrap(), format!("# TYPE {name} {kind}"));
        for value in values {
            let (metric, number) = lines.next().unwrap().split_once(' ').unwrap();
            let expected = if label.is_empty() {
                name.clone()
            } else {
                format!("{name}{{{label}=\"{value}\"}}")
            };
            assert_eq!(metric, expected);
            assert!(number.parse::<u64>().is_ok());
        }
    }
    assert_eq!(lines.next(), None);
    server.shutdown().await.unwrap();
}

#[tokio::test]
async fn platform_retention_keeps_sequence_and_reports_a_gap_after_every_event_is_pruned() {
    let dir = tempfile::tempdir().unwrap();
    let config = enabled(&dir);
    let server = kd_server::start(config.clone()).await.unwrap();
    let mut value = limits();
    value["connects_per_minute_per_ip"] = json!(3);
    set_limits(&server, value.clone()).await;
    let (_, ban) = ban(&server, "device", "persisted-ban", None).await;
    let mut conn = db(&config).await;
    // Force more than one batch without the events expiring before restart.
    sqlx::query(
        "WITH RECURSIVE ids(n) AS (VALUES (1) UNION ALL SELECT n + 1 FROM ids WHERE n < 300)
         INSERT INTO platform_events (at, type, detail)
         SELECT (SELECT MAX(at) FROM platform_events), 'test', '{}' FROM ids",
    )
    .execute(&mut conn)
    .await
    .unwrap();
    conn.close().await.unwrap();
    let cursor = get(&server, "/events").await["next_after"]
        .as_i64()
        .unwrap();
    assert!(cursor > 300);
    server.shutdown().await.unwrap();

    let mut conn = db(&config).await;
    sqlx::query("UPDATE platform_events SET at = 1")
        .execute(&mut conn)
        .await
        .unwrap();
    conn.close().await.unwrap();
    let server = kd_server::start(Config {
        platform_token_file: None,
        ..config.clone()
    })
    .await
    .unwrap();
    let mut conn = db(&config).await;
    tokio::time::timeout(Duration::from_secs(5), async {
        loop {
            let remaining: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM platform_events")
                .fetch_one(&mut conn)
                .await
                .unwrap();
            if remaining == 0 {
                break;
            }
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
    })
    .await
    .unwrap();
    conn.close().await.unwrap();
    server.shutdown().await.unwrap();
    let server = kd_server::start(config).await.unwrap();
    assert_eq!(get(&server, "/limits").await, value);
    let before = get(&server, "/events").await;
    assert_eq!(
        before,
        json!({"items": [], "next_after": 0, "oldest": 0, "gap": true})
    );
    assert_eq!(
        get(&server, &format!("/events?after={cursor}")).await["gap"],
        false
    );
    let target = connect_control(&server, Arc::new(DeviceIdentity::generate().unwrap())).await;
    verify_registration_blocked(&target, Some("persisted-ban".into())).await;
    let values = get(&server, &format!("/events?after={cursor}")).await;
    assert_eq!(values["items"][0]["seq"], cursor + 1);
    assert_eq!(values["oldest"], cursor + 1);
    revoke(&server, &ban["id"]).await;
    server.shutdown().await.unwrap();
}

#[tokio::test]
async fn record_retention_keeps_list_cursors_and_active_statistics_valid() {
    let dir = tempfile::tempdir().unwrap();
    let mut config = enabled(&dir);
    kd_server::create_admin(&config, "admin".into(), "admin-test-password".into())
        .await
        .unwrap();
    let mut conn = db(&config).await;
    sqlx::raw_sql(
        "INSERT INTO devices (id, pubkey, name, platform, created_at, last_seen_at, last_ip)
            VALUES ('device_01', x'01', 'Device', 1, 1, 1, '192.0.2.1');
         INSERT INTO sessions (id, controller_device_id, device_id, device_key,
             controller_connection, device_connection, path, started_at, ended_at, confirmed) VALUES
            ('active', 'controller', 'device_01', x'01', 1, 2, 'direct', 1, NULL, 1),
            ('expired', 'controller', 'device_01', x'01', 1, 2, 'direct', 2, 3, 1),
            ('recent', 'controller', 'device_01', x'01', 1, 2, 'direct', unixepoch() * 1000, unixepoch() * 1000, 1);
         INSERT INTO audit_events (id, at, type, actor, detail) VALUES
            ('expired', 1, 'session_end', '{}', '{}'),
            ('recent', unixepoch() * 1000, 'session_end', '{}', '{}');
         INSERT INTO platform_events (at, type, detail) VALUES
            ((unixepoch() - 2 * 86400) * 1000, 'test', '{}');",
    )
    .execute(&mut conn)
    .await
    .unwrap();
    let server = kd_server::start(config.clone()).await.unwrap();
    let router = server.router();
    let (status, login, _) = call(
        &router,
        "POST",
        "/auth/login",
        None,
        Some(json!({"username":"admin","password":"admin-test-password"})),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{login}");
    let admin = login["access_token"].as_str().unwrap();
    let lists = [
        ("/sessions?order=asc&limit=2", 1),
        ("/audit?type=session_end&order=asc&limit=1", 0),
    ];
    let mut admin_cursors = Vec::new();
    for (path, index) in lists {
        let (status, page, _) = call(&router, "GET", path, Some(admin), None).await;
        assert_eq!(status, StatusCode::OK, "{page}");
        assert_eq!(page["items"][index]["id"], "expired");
        admin_cursors.push(page["next_cursor"].as_str().unwrap().to_owned());
    }
    let platform_page = get(&server, "/sessions?limit=2").await;
    assert_eq!(platform_page["items"][1]["id"], "expired");
    let platform_cursor = platform_page["next_cursor"].as_str().unwrap();
    server.shutdown().await.unwrap();

    config.retention_days = std::num::NonZeroU32::new(1);
    let server = kd_server::start(config).await.unwrap();
    tokio::time::timeout(Duration::from_secs(5), async {
        loop {
            let remaining: i64 = sqlx::query_scalar(
                "SELECT (SELECT COUNT(*) FROM audit_events WHERE id = 'expired') +
                        (SELECT COUNT(last_ip) FROM devices)",
            )
            .fetch_one(&mut conn)
            .await
            .unwrap();
            if remaining == 0 {
                break;
            }
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
    })
    .await
    .unwrap();
    for ((path, _), cursor) in lists.into_iter().zip(admin_cursors) {
        let (status, page, _) = call(
            &server.router(),
            "GET",
            &format!("{path}&cursor={cursor}"),
            Some(admin),
            None,
        )
        .await;
        assert_eq!(status, StatusCode::OK, "{page}");
        assert_eq!(page["items"].as_array().unwrap().len(), 1);
        assert_eq!(page["items"][0]["id"], "recent");
        assert!(page["next_cursor"].is_null());
    }
    let page = get(
        &server,
        &format!("/sessions?limit=2&cursor={platform_cursor}"),
    )
    .await;
    assert_eq!(page["items"].as_array().unwrap().len(), 1);
    assert_eq!(page["items"][0]["id"], "active");
    assert!(page["next_cursor"].is_null());
    let (_, stats, _) = call(&server.router(), "GET", "/stats", Some(admin), None).await;
    assert_eq!(stats["devices_total"], 1);
    assert_eq!(stats["sessions_active"], 1);
    let overview = get(&server, "/overview").await;
    assert_eq!(overview["sessions"]["direct"], 1);
    let device = get(&server, "/devices/device_01").await;
    assert!(device["ip"].is_null());
    assert_eq!(device["recent_sessions"].as_array().unwrap().len(), 2);
    let events = get(&server, "/events").await;
    assert_eq!(events["items"][0]["type"], "test");
    assert_eq!(events["oldest"], 1);
    assert_eq!(events["gap"], false);
    conn.close().await.unwrap();
    server.shutdown().await.unwrap();
}

#[tokio::test]
async fn platform_records_the_quic_address_and_keeps_direct_sessions_at_shutdown() {
    let dir = tempfile::tempdir().unwrap();
    let config = enabled(&dir);
    let server = kd_server::start(config.clone()).await.unwrap();
    let (target, _) = peer(&server, "target", false).await;
    let info = discover_with_pin(
        &format!("http://{}", server.http_addr),
        &mut ServerPin::Manual(server.public_key()),
    )
    .await
    .unwrap()
    .0;
    let key = Arc::new(DeviceIdentity::generate().unwrap());
    let quic = kd_transport::quic::QuicEndpoint::bind(
        "127.0.0.1:0".parse().unwrap(),
        *key.to_seed(),
        kd_transport::quic::QuicOptions::default(),
    )
    .unwrap();
    let control = ControlConnection::connect(
        info,
        key,
        Transports {
            quic: Some(quic),
            websocket: false,
            quic_timeout: Duration::from_secs(3),
            websocket_timeout: Duration::from_secs(3),
        },
    )
    .await
    .unwrap();
    control
        .register_controller(
            Some("caller".into()),
            "QUIC caller",
            Platform::Linux,
            vec![],
        )
        .await
        .unwrap();
    let plan = control.connect_request("target", vec![]).await.unwrap();
    report(&target, &plan.session_id, "direct", false).await;
    let sessions = get(&server, "/sessions?controller=caller").await;
    assert_eq!(sessions["items"][0]["controller_ip"], "127.0.0.1");
    server.shutdown().await.unwrap();
    let mut conn = db(&config).await;
    let ended_at: Option<i64> = sqlx::query_scalar("SELECT ended_at FROM sessions WHERE id = ?")
        .bind(&plan.session_id)
        .fetch_one(&mut conn)
        .await
        .unwrap();
    assert!(ended_at.is_none());
    let end_events: i64 =
        sqlx::query_scalar("SELECT COUNT(*) FROM platform_events WHERE type = 'session.end'")
            .fetch_one(&mut conn)
            .await
            .unwrap();
    assert_eq!(end_events, 0);
    conn.close().await.unwrap();
}

#[tokio::test]
#[ignore = "local connection throughput measurement"]
async fn platform_connect_throughput() {
    const REQUESTS: usize = 1500;
    for platform_enabled in [false, true] {
        let dir = tempfile::tempdir().unwrap();
        let config = if platform_enabled {
            enabled(&dir)
        } else {
            config(&dir)
        };
        let server = kd_server::start(config.clone()).await.unwrap();
        let (_target, _) = peer(&server, "target", false).await;
        let (controller, _) = peer(&server, "caller", true).await;
        for _ in 0..50 {
            controller.connect_request("target", vec![]).await.unwrap();
        }
        let start = std::time::Instant::now();
        for _ in 0..REQUESTS {
            controller.connect_request("target", vec![]).await.unwrap();
        }
        let seconds = start.elapsed().as_secs_f64();
        eprintln!(
            "platform={platform_enabled}: {REQUESTS} successful plans in {seconds:.3} s ({:.0} requests/s)",
            REQUESTS as f64 / seconds
        );
        let mut conn = db(&config).await;
        let count: i64 =
            sqlx::query_scalar("SELECT COUNT(*) FROM platform_events WHERE type = 'connect'")
                .fetch_one(&mut conn)
                .await
                .unwrap();
        assert_eq!(
            count,
            if platform_enabled {
                REQUESTS as i64 + 50
            } else {
                0
            }
        );
        conn.close().await.unwrap();
        server.shutdown().await.unwrap();
    }
}
