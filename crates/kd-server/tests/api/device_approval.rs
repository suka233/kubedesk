use super::*;
use kd_proto::v1::{ConnectErrorCode, RegisterStatus};
use kd_rendezvous::Error;
use sqlx::{Connection, SqliteConnection, sqlite::SqliteConnectOptions};

async fn controller(server: &RunningServer) -> (ControlConnection, String) {
    let controller = connect_control(server, Arc::new(DeviceIdentity::generate().unwrap())).await;
    let id = controller
        .register_controller(None, "Controller", Platform::Linux, vec![])
        .await
        .unwrap();
    (controller, id)
}

async fn set_registration_mode(fixture: &TestServer, mode: &str) {
    let (status, mut settings, _) = fixture.call("GET", "/settings", None).await;
    assert_eq!(status, StatusCode::OK);
    settings["registration_mode"] = json!(mode);
    assert_eq!(
        fixture.call("PUT", "/settings", Some(settings)).await.0,
        StatusCode::OK
    );
}

async fn assert_awaiting_approval(controller: &ControlConnection, target: &str) {
    assert!(matches!(
        controller.connect_request(target, vec![]).await,
        Err(Error::ConnectRejected(ConnectErrorCode::PendingApproval))
    ));
}

#[tokio::test]
async fn a_device_migrated_in_approval_mode_can_still_connect() {
    let dir = tempfile::tempdir().unwrap();
    let config = config(&dir);
    let options = SqliteConnectOptions::new()
        .filename(dir.path().join("devices.sqlite3"))
        .create_if_missing(true)
        .foreign_keys(false);
    let mut db = SqliteConnection::connect_with(&options).await.unwrap();
    sqlx::migrate!("./migrations")
        .run_to(8, &mut db)
        .await
        .unwrap();
    let identity = Arc::new(DeviceIdentity::generate().unwrap());
    let id = "existing-device";
    sqlx::query(
        "INSERT INTO devices (id, pubkey, name, platform, created_at, last_seen_at)
         VALUES (?, ?, 'Existing device', 3, 1, 1)",
    )
    .bind(id)
    .bind(identity.public_identity().as_bytes().as_slice())
    .execute(&mut db)
    .await
    .unwrap();
    sqlx::query(
        "INSERT INTO settings (id, tenant_id, value)
         VALUES ('tenant:default', 'default', ?)",
    )
    .bind(json!({"server_name":"Example","registration_mode":"approval"}).to_string())
    .execute(&mut db)
    .await
    .unwrap();
    db.close().await.unwrap();

    let server = kd_server::start(config).await.unwrap();
    let mut db = SqliteConnection::connect_with(&options).await.unwrap();
    assert!(
        !sqlx::query_scalar::<_, bool>("SELECT pending_approval FROM devices WHERE id = ?")
            .bind(id)
            .fetch_one(&mut db)
            .await
            .unwrap()
    );
    db.close().await.unwrap();
    let host = connect_control(&server, identity).await;
    let mut events = host.events();
    assert_eq!(
        host.register(None, "Existing device", Platform::Linux, vec![])
            .await
            .unwrap(),
        id
    );
    let (controller, _) = controller(&server).await;
    let plan = controller.connect_request(id, vec![]).await.unwrap();
    assert_eq!(incoming(&mut events).await.session_id, plan.session_id);
    server.shutdown().await.unwrap();
}

#[tokio::test]
async fn new_hosts_wait_for_approval_while_controller_registrations_stay_available() {
    let fixture = TestServer::new().await;
    let (existing, existing_id, _) = fixture.device("Existing device").await;
    set_registration_mode(&fixture, "approval").await;
    assert_eq!(
        existing
            .register(None, "Renamed device", Platform::Linux, vec![])
            .await
            .unwrap(),
        existing_id
    );
    let (controller, controller_id) = controller(&fixture.server).await;
    let (status, device, _) = fixture
        .call("GET", &format!("/devices/{controller_id}"), None)
        .await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(device["pending_approval"], false);
    controller
        .connect_request(&existing_id, vec![])
        .await
        .unwrap();
    assert!(matches!(
        controller
            .connect_request_with_code(&existing_id, vec![], "invalid-code".into())
            .await,
        Err(Error::ConnectRejected(ConnectErrorCode::Rejected))
    ));

    let (host, id, _) = fixture.device("New device").await;
    assert_awaiting_approval(&controller, &id).await;
    let renamed = host
        .register(
            Some("renamed-device".into()),
            "New device",
            Platform::Linux,
            vec![],
        )
        .await
        .unwrap();
    assert_awaiting_approval(&controller, &renamed).await;
    let path = format!("/devices/{renamed}");
    let (_, device, _) = fixture.call("GET", &path, None).await;
    assert_eq!(device["pending_approval"], true);
    assert_eq!(device["owner"], Value::Null);

    for (pending, expected_id) in [(true, &renamed), (false, &existing_id)] {
        let (status, page, _) = fixture
            .call("GET", &format!("/devices?pending={pending}"), None)
            .await;
        assert_eq!(status, StatusCode::OK);
        let items = page["items"].as_array().unwrap();
        assert_eq!(items.len(), 1);
        assert_eq!(items[0]["id"], *expected_id);
        assert_eq!(items[0]["pending_approval"], pending);
    }
    assert_eq!(
        fixture.call("GET", "/devices?pending=maybe", None).await.0,
        StatusCode::BAD_REQUEST
    );

    set_registration_mode(&fixture, "open").await;
    controller.connect_request(&renamed, vec![]).await.unwrap();
    assert_eq!(
        fixture.call("GET", &path, None).await.1["pending_approval"],
        true
    );
    set_registration_mode(&fixture, "approval").await;
    assert_awaiting_approval(&controller, &renamed).await;

    set_registration_mode(&fixture, "closed").await;
    controller.connect_request(&renamed, vec![]).await.unwrap();
    let new = connect_control(
        &fixture.server,
        Arc::new(DeviceIdentity::generate().unwrap()),
    )
    .await;
    assert!(matches!(
        new.register_controller(None, "New controller", Platform::Linux, vec![])
            .await,
        Err(Error::RegistrationRejected(RegisterStatus::Rejected))
    ));
    assert_eq!(
        host.register(None, "New device", Platform::Linux, vec![])
            .await
            .unwrap(),
        renamed
    );
    fixture.server.shutdown().await.unwrap();
}

#[tokio::test]
async fn approval_owner_assignment_and_claim_each_enable_connections() {
    let fixture = TestServer::new().await;
    let (user, token) = fixture.user("member").await;
    set_registration_mode(&fixture, "approval").await;
    let (controller, _) = controller(&fixture.server).await;

    let (_host, id, _) = fixture.device("Admin approval").await;
    let path = format!("/devices/{id}");
    let approve = format!("{path}/approve");
    assert_eq!(
        call(&fixture.router, "POST", &approve, Some(&token), None)
            .await
            .0,
        StatusCode::FORBIDDEN
    );
    assert_awaiting_approval(&controller, &id).await;
    let (status, body, _) = fixture.call("POST", &approve, None).await;
    assert_eq!(status, StatusCode::NO_CONTENT);
    assert_eq!(body, Value::Null);
    let (_, device, _) = fixture.call("GET", &path, None).await;
    assert_eq!(device["pending_approval"], false);
    assert_eq!(device["owner"], Value::Null);
    controller.connect_request(&id, vec![]).await.unwrap();
    let (status, audit, _) = fixture
        .call(
            "GET",
            &format!("/audit?type=admin_action&device_id={id}"),
            None,
        )
        .await;
    assert_eq!(status, StatusCode::OK);
    let events = audit["items"].as_array().unwrap();
    assert_eq!(events.len(), 1);
    assert_eq!(events[0]["detail"]["action"], "device_approved");
    assert_eq!(events[0]["actor"]["user_id"], fixture.admin_id);

    let (_assigned_host, assigned_id, _) = fixture.device("Assigned owner").await;
    let path = format!("/devices/{assigned_id}");
    let (status, device, _) = fixture
        .call(
            "PATCH",
            &path,
            Some(json!({"alias":"Desk","owner_id":null})),
        )
        .await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(device["pending_approval"], true);
    assert_awaiting_approval(&controller, &assigned_id).await;
    let (status, device, _) = fixture
        .call("PATCH", &path, Some(json!({"owner_id":user["id"]})))
        .await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(device["owner"]["id"], user["id"]);
    assert_eq!(device["pending_approval"], false);
    controller
        .connect_request(&assigned_id, vec![])
        .await
        .unwrap();

    let (claimed_host, claimed_id, _) = fixture.device("Claimed device").await;
    let path = format!("/devices/{claimed_id}/claim");
    claimed_host
        .publish_claim_code("12345678".into())
        .await
        .unwrap();
    assert_awaiting_approval(&controller, &claimed_id).await;
    let (status, device, _) = call(
        &fixture.router,
        "POST",
        &path,
        Some(&token),
        Some(json!({"code":"12345678"})),
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(device["owner"]["id"], user["id"]);
    assert_eq!(device["pending_approval"], false);
    controller
        .connect_request(&claimed_id, vec![])
        .await
        .unwrap();
    fixture.server.shutdown().await.unwrap();
}
