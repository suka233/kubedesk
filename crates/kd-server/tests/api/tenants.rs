use super::*;
use sqlx::{SqlitePool, sqlite::SqliteConnectOptions};

async fn database(config: &Config) -> SqlitePool {
    SqlitePool::connect_with(
        SqliteConnectOptions::new()
            .filename(config.data_dir.join("devices.sqlite3"))
            .create_if_missing(true)
            .foreign_keys(true),
    )
    .await
    .unwrap()
}

fn digest(value: &str) -> String {
    BASE64_URL_SAFE_NO_PAD.encode(ring::digest::digest(
        &ring::digest::SHA256,
        value.as_bytes(),
    ))
}

fn access_claims(token: &Value) -> Value {
    let payload = token.as_str().unwrap().split('.').nth(1).unwrap();
    serde_json::from_slice(&BASE64_URL_SAFE_NO_PAD.decode(payload).unwrap()).unwrap()
}

async fn login(router: &Router, tenant_id: Option<&str>) -> Value {
    let mut body = json!({"username":"admin","password":"admin-test-password"});
    if let Some(tenant_id) = tenant_id {
        body["tenant_id"] = json!(tenant_id);
    }
    let (status, result, _) = call(router, "POST", "/auth/login", None, Some(body)).await;
    assert_eq!(status, StatusCode::OK, "{result}");
    result
}

async fn refresh(router: &Router, refresh_token: &Value, tenant_id: &str) -> Value {
    let (status, body, _) = call(
        router,
        "POST",
        "/auth/refresh",
        None,
        Some(json!({"refresh_token":refresh_token})),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(access_claims(&body["access_token"])["tenant_id"], tenant_id);
    body
}

fn policy(recording: &str) -> Value {
    json!({
        "allow_password_auth": true,
        "require_approval": false,
        "allow_unattended": true,
        "permissions": {
            "view": true, "input": true, "clipboard": true, "file": true, "audio": true, "voice": false, "camera": false,
            "terminal": false, "tunnel": false, "restart": true, "agent": false
        },
        "idle_disconnect_minutes": 0,
        "recording": recording
    })
}

#[tokio::test]
async fn upgrades_populated_database_and_preserves_default_tenant_api() {
    let credentials_dir = tempfile::tempdir().unwrap();
    let credentials_config = config(&credentials_dir);
    kd_server::create_admin(
        &credentials_config,
        "admin".into(),
        "admin-test-password".into(),
    )
    .await
    .unwrap();
    let credentials = database(&credentials_config).await;
    let password_hash: String = sqlx::query_scalar("SELECT password_hash FROM users")
        .fetch_one(&credentials)
        .await
        .unwrap();
    credentials.close().await;

    let dir = tempfile::tempdir().unwrap();
    let config = config(&dir);
    let legacy = database(&config).await;
    sqlx::migrate!("./migrations")
        .run_to(4, &legacy)
        .await
        .unwrap();
    let settings = json!({
        "server_name":"Legacy organization","registration_mode":"closed",
        "public_url":"https://example.com","relay_bandwidth_kbps":160,"trusted_issuers":[]
    });
    sqlx::query(
        "INSERT INTO users (id,username,password_hash,display_name,role,auth_version,created_at)
         VALUES ('admin-id','admin',?1,'Legacy admin','admin',7,1),
                ('member-id','member',?1,'Legacy member','user',0,1)",
    )
    .bind(password_hash)
    .execute(&legacy)
    .await
    .unwrap();
    sqlx::raw_sql(
        "INSERT INTO groups (id,name,description) VALUES ('group','Legacy group','Preserve');
         INSERT INTO devices (id,pubkey,name,platform,created_at,last_seen_at,owner_id,group_id,alias)
         VALUES ('legacy_device',x'0102','Legacy device',3,4,5,'admin-id','group','Alias');
         INSERT INTO device_tags (device_id,tag) VALUES ('legacy_device','legacy-tag');
         INSERT INTO address_books (id,owner_id,name) VALUES ('book','admin-id','Legacy book');
         INSERT INTO address_book_shares (book_id,user_id) VALUES ('book','member-id');
         INSERT INTO address_book_entries (id,book_id,device_id,alias,tags,note)
         VALUES ('entry','book','legacy_device','Saved device','[]','Note');
         INSERT INTO sessions (id,controller_device_id,controller_user_id,device_id,device_key,
             controller_connection,device_connection,path,started_at,ended_at,bytes,confirmed,agent_token_id)
         VALUES ('session','controller','member-id','legacy_device',x'0102',1,2,'relay',1,2,99,1,'agent');
         INSERT INTO audit_events (id,at,type,actor,device_id,detail)
         VALUES ('audit',3,'file_transfer','{}','legacy_device','{}');
         INSERT INTO agent_tokens (id,user_id,token_hash,name,scopes,device_ids,created_at)
         VALUES ('agent','admin-id','agent-hash','Legacy agent','[\"devices:read\",\"sessions:create\"]','[]',1);
         INSERT INTO webhooks (id,url,events,secret)
         VALUES ('hook','https://example.com/hook','[\"file_transfer\"]','legacy-secret');
         INSERT INTO webhook_deliveries (id,webhook_id,payload,attempts,next_attempt_at)
         VALUES ('delivery','hook','{}',2,4000000000000);",
    )
    .execute(&legacy)
    .await
    .unwrap();
    let legacy_qr = "legacy-qr-token";
    sqlx::query(
        "INSERT INTO qr_logins (id,expires_at,approved_user_id)
         VALUES (?,4000000000000,'admin-id')",
    )
    .bind(digest(legacy_qr))
    .execute(&legacy)
    .await
    .unwrap();
    sqlx::query(
        "INSERT INTO policies (id,group_id,value) VALUES ('global',NULL,?), ('group:group','group',?)",
    )
    .bind(policy("ask").to_string())
    .bind(policy("always").to_string())
    .execute(&legacy)
    .await
    .unwrap();
    sqlx::query("INSERT INTO settings (id,value) VALUES ('server', ?)")
        .bind(settings.to_string())
        .execute(&legacy)
        .await
        .unwrap();
    let legacy_refresh = json!("legacy-refresh-token");
    sqlx::query(
        "INSERT INTO refresh_tokens (token_hash,user_id,expires_at,created_at)
         VALUES (?,'admin-id',4000000000000,1)",
    )
    .bind(digest(legacy_refresh.as_str().unwrap()))
    .execute(&legacy)
    .await
    .unwrap();
    let legacy_code = "legacy-connection-code";
    sqlx::query(
        "INSERT INTO connection_codes (code_hash,device_id,user_id,agent_token_id,scopes,expires_at)
         VALUES (?,'legacy_device','admin-id','agent','[\"view\"]',4000000000000)",
    )
    .bind(digest(legacy_code))
    .execute(&legacy)
    .await
    .unwrap();
    legacy.close().await;

    let identity = kd_server::load_identity(&config.data_dir).unwrap().0;
    let signing_key =
        signature::Ed25519KeyPair::from_seed_unchecked(identity.to_seed().as_ref()).unwrap();
    let legacy_access = jwt(
        &signing_key,
        "",
        &json!({
            "iss":format!("urn:kubedesk:{}", BASE64_URL_SAFE_NO_PAD.encode(identity.public_identity().as_bytes())),
            "sub":"admin-id","aud":"kubedesk-api","ver":7,
            "exp":time::OffsetDateTime::now_utc().unix_timestamp()+60
        }),
    );

    let server = kd_server::start(config.clone()).await.unwrap();
    let db = database(&config).await;
    let violations: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM pragma_foreign_key_check")
        .fetch_one(&db)
        .await
        .unwrap();
    assert_eq!(violations, 0);
    let totals: Vec<(String, i64, i64)> = sqlx::query_as(
        "SELECT 'users', COUNT(*), COUNT(CASE WHEN tenant_id = 'default' THEN 1 END) FROM users
         UNION ALL SELECT 'groups', COUNT(*), COUNT(CASE WHEN tenant_id = 'default' THEN 1 END) FROM groups
         UNION ALL SELECT 'devices', COUNT(*), COUNT(CASE WHEN tenant_id = 'default' THEN 1 END) FROM devices
         UNION ALL SELECT 'device_tags', COUNT(*), COUNT(CASE WHEN tenant_id = 'default' THEN 1 END) FROM device_tags
         UNION ALL SELECT 'address_books', COUNT(*), COUNT(CASE WHEN tenant_id = 'default' THEN 1 END) FROM address_books
         UNION ALL SELECT 'policies', COUNT(*), COUNT(CASE WHEN tenant_id = 'default' THEN 1 END) FROM policies
         UNION ALL SELECT 'sessions', COUNT(*), COUNT(CASE WHEN tenant_id = 'default' THEN 1 END) FROM sessions
         UNION ALL SELECT 'audit_events', COUNT(*), COUNT(CASE WHEN tenant_id = 'default' THEN 1 END) FROM audit_events
         UNION ALL SELECT 'webhooks', COUNT(*), COUNT(CASE WHEN tenant_id = 'default' THEN 1 END) FROM webhooks
         UNION ALL SELECT 'agent_tokens', COUNT(*), COUNT(CASE WHEN tenant_id = 'default' THEN 1 END) FROM agent_tokens
         UNION ALL SELECT 'refresh_tokens', COUNT(*), COUNT(CASE WHEN tenant_id = 'default' THEN 1 END) FROM refresh_tokens
         UNION ALL SELECT 'connection_codes', COUNT(*), COUNT(CASE WHEN tenant_id = 'default' THEN 1 END) FROM connection_codes
         UNION ALL SELECT 'qr_logins', COUNT(*), COUNT(CASE WHEN tenant_id = 'default' THEN 1 END) FROM qr_logins",
    )
    .fetch_all(&db)
    .await
    .unwrap();
    for (table, count, in_default) in totals {
        assert_eq!(
            count,
            if matches!(table.as_str(), "users" | "policies") {
                2
            } else {
                1
            },
            "{table}"
        );
        assert_eq!(count, in_default, "{table}");
    }
    let delivery: (String, i64) =
        sqlx::query_as("SELECT webhook_id, attempts FROM webhook_deliveries")
            .fetch_one(&db)
            .await
            .unwrap();
    assert_eq!(delivery, ("hook".into(), 2));

    let router = server.router();
    let (status, user, _) = call(&router, "GET", "/auth/me", Some(&legacy_access), None).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(user["id"], "admin-id");
    assert_eq!(user["admin_trusted"], false);
    let refreshed = refresh(&router, &legacy_refresh, "default").await;
    assert_eq!(
        access_claims(&refreshed["access_token"])["kd_session"],
        "user_only"
    );
    let (_, qr, _) = call(&router, "GET", &format!("/auth/qr/{legacy_qr}"), None, None).await;
    assert_eq!(qr["status"], "approved");
    assert_eq!(qr["tokens"]["user"]["id"], "admin-id");
    let claims = access_claims(&qr["tokens"]["access_token"]);
    assert_eq!(claims["tenant_id"], "default");
    assert_eq!(claims["kd_session"], "user_only");
    let tokens = login(&router, None).await;
    assert_eq!(tokens["user"]["id"], "admin-id");
    assert_eq!(
        access_claims(&tokens["access_token"])["tenant_id"],
        "default"
    );
    let token = tokens["access_token"].as_str();
    let (status, device, _) = call(&router, "GET", "/devices/legacy_device", token, None).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(device["alias"], "Alias");
    assert_eq!(device["owner"]["id"], "admin-id");
    assert_eq!(device["group_id"], "group");
    assert_eq!(device["tags"], json!(["legacy-tag"]));
    for (path, field, expected) in [
        (
            "/address-books",
            "/items/0/shared_with",
            json!(["member-id"]),
        ),
        (
            "/address-books/book/entries",
            "/items/0/note",
            json!("Note"),
        ),
        (
            "/sessions",
            "/items/0/controller/user/id",
            json!("member-id"),
        ),
        ("/audit?type=file_transfer", "/items/0/id", json!("audit")),
        ("/agent-tokens", "/items/0/id", json!("agent")),
        ("/webhooks", "/items/0/id", json!("hook")),
    ] {
        let (status, value, _) = call(&router, "GET", path, token, None).await;
        assert_eq!(status, StatusCode::OK, "{path}: {value}");
        assert_eq!(value.pointer(field), Some(&expected), "{path}: {value}");
    }
    for (path, recording) in [
        ("/policies/global", "ask"),
        ("/policies/groups/group", "always"),
    ] {
        let (status, value, _) = call(&router, "GET", path, token, None).await;
        assert_eq!(status, StatusCode::OK, "{path}: {value}");
        assert_eq!(value["recording"], recording);
        for key in NEARBY_PERMISSIONS {
            assert_eq!(value["permissions"][key], true, "{path}: {key}");
        }
    }
    assert_eq!(
        call(&router, "GET", "/settings", token, None).await.1,
        settings
    );
    assert_eq!(
        call(
            &router,
            "GET",
            &format!("/integrations/sessions/{legacy_code}"),
            None,
            None
        )
        .await
        .1,
        json!({"device_id":"legacy_device"})
    );

    db.close().await;
    server.shutdown().await.unwrap();
}

struct TenantAdmin {
    tenant: &'static str,
    tokens: Value,
    identity: Arc<DeviceIdentity>,
}

impl TenantAdmin {
    fn id(&self, resource: &str) -> String {
        format!("{}_{resource}", self.tenant)
    }

    fn user_id(&self) -> &str {
        self.tokens["user"]["id"].as_str().unwrap()
    }

    fn bearer(&self) -> &str {
        self.tokens["access_token"].as_str().unwrap()
    }

    async fn call(
        &self,
        router: &Router,
        method: &str,
        path: &str,
        input: Option<Value>,
    ) -> (StatusCode, Value) {
        let (status, value, _) = call(router, method, path, Some(self.bearer()), input).await;
        (status, value)
    }
}

async fn two_tenants() -> (TestServer, SqlitePool, [TenantAdmin; 2]) {
    let fixture = TestServer::new().await;
    let db = database(&config(&fixture._dir)).await;
    sqlx::raw_sql(
        "INSERT INTO tenants (id) VALUES ('second');
         INSERT INTO users (id,username,password_hash,display_name,role,created_at,tenant_id)
         SELECT 'second_admin',username,password_hash,'Second admin',role,created_at,'second'
         FROM users WHERE tenant_id = 'default' AND username = 'admin';
         INSERT INTO groups (id,name,description,tenant_id)
         SELECT id || '_group','Support','',id FROM tenants;",
    )
    .execute(&db)
    .await
    .unwrap();
    let tenants = [
        TenantAdmin {
            tenant: "default",
            tokens: login(&fixture.router, None).await,
            identity: Arc::new(DeviceIdentity::from_seed([41; 32])),
        },
        TenantAdmin {
            tenant: "second",
            tokens: login(&fixture.router, Some("second")).await,
            identity: Arc::new(DeviceIdentity::from_seed([42; 32])),
        },
    ];
    for (admin, recording) in tenants.iter().zip(["off", "ask"]) {
        sqlx::query(
            "INSERT INTO devices (id,pubkey,name,platform,created_at,last_seen_at,owner_id,group_id,tenant_id)
             VALUES (?, ?, ?, 3, 1, 1, ?, ?, ?)",
        )
        .bind(admin.id("device"))
        .bind(admin.identity.public_identity().as_bytes().as_slice())
        .bind(admin.id("device_name"))
        .bind(admin.user_id())
        .bind(admin.id("group"))
        .bind(admin.tenant)
        .execute(&db)
        .await
        .unwrap();
        sqlx::query("INSERT INTO policies (id,value,tenant_id) VALUES ('global', ?, ?)")
            .bind(policy(recording).to_string())
            .bind(admin.tenant)
            .execute(&db)
            .await
            .unwrap();
    }
    (fixture, db, tenants)
}

async fn seed_catalog(db: &SqlitePool, admins: &[TenantAdmin; 2]) {
    sqlx::raw_sql(
        "INSERT INTO device_tags (device_id,tag,tenant_id)
         SELECT id,tenant_id || '_tag',tenant_id FROM devices;
         INSERT INTO address_books (id,owner_id,name,tenant_id)
         SELECT tenant_id || '_book',owner_id,tenant_id || '_contacts',tenant_id FROM devices;
         INSERT INTO address_book_entries (id,book_id,device_id,alias,tags,note)
         SELECT tenant_id || '_entry',id,tenant_id || '_device','Saved device','[]','' FROM address_books;
         INSERT INTO policies (id,group_id,value,tenant_id)
         SELECT 'group:' || g.id,g.id,p.value,g.tenant_id FROM groups g
         JOIN policies p ON p.tenant_id = g.tenant_id AND p.id = 'global';
         INSERT INTO sessions (id,controller_device_id,controller_user_id,device_id,device_key,
             controller_connection,device_connection,path,started_at,confirmed,tenant_id)
         SELECT tenant_id || '_session','controller',owner_id,id,pubkey,90,91,'direct',1,1,tenant_id FROM devices;
         INSERT INTO audit_events (id,at,type,actor,device_id,detail,tenant_id)
         SELECT tenant_id || '_audit',1,'file_transfer','{}',id,'{}',tenant_id FROM devices;
         INSERT INTO webhooks (id,url,events,secret,tenant_id)
         SELECT id || '_webhook','https://example.com/events','[\"file_transfer\"]','test-secret',id FROM tenants;",
    )
    .execute(db)
    .await
    .unwrap();
    for admin in admins {
        sqlx::query(
            "INSERT INTO agent_tokens (id,user_id,token_hash,name,scopes,device_ids,created_at,tenant_id)
             VALUES (?, ?, ?, 'Test agent', '[\"admin\"]', '[]', 1, ?)",
        )
        .bind(admin.id("agent"))
        .bind(admin.user_id())
        .bind(digest(&admin.id("bearer")))
        .bind(admin.tenant)
        .execute(db)
        .await
        .unwrap();
    }
}

async fn verify_catalog_boundary(router: &Router, admin: &TenantAdmin, other: &TenantAdmin) {
    for (path, id) in [
        ("/users", admin.user_id().to_owned()),
        ("/devices", admin.id("device")),
        ("/groups", admin.id("group")),
        ("/address-books", admin.id("book")),
        ("/sessions", admin.id("session")),
        ("/audit?type=file_transfer", admin.id("audit")),
        ("/webhooks", admin.id("webhook")),
        ("/agent-tokens", admin.id("agent")),
    ] {
        let (status, value) = admin.call(router, "GET", path, None).await;
        assert_eq!(status, StatusCode::OK, "{path}: {value}");
        let items = value["items"].as_array().unwrap();
        assert_eq!(items.len(), 1, "{path}: {items:?}");
        assert_eq!(items[0]["id"], id, "{path}");
    }
    let (_, tags) = admin.call(router, "GET", "/tags", None).await;
    assert_eq!(tags, json!([{"tag":admin.id("tag"),"count":1}]));
    let (_, stats) = admin.call(router, "GET", "/stats", None).await;
    assert_eq!(
        stats,
        json!({"devices_total":1,"devices_online":0,"sessions_active":1,"users_total":1})
    );

    let other_user = format!("/users/{}", other.user_id());
    let other_device = format!("/devices/{}", other.id("device"));
    let other_group = format!("/groups/{}", other.id("group"));
    let other_policy = format!("/policies/groups/{}", other.id("group"));
    let other_book = format!("/address-books/{}", other.id("book"));
    let other_entries = format!("{other_book}/entries");
    let other_entry = format!("{other_entries}/{}", other.id("entry"));
    let admin_policy = admin.call(router, "GET", "/policies/global", None).await.1;
    let own_group_policy = format!("/policies/groups/{}", admin.id("group"));
    assert_eq!(
        admin.call(router, "GET", &own_group_policy, None).await,
        (StatusCode::OK, admin_policy)
    );
    for (method, path, body) in [
        ("GET", other_user.clone(), None),
        (
            "PATCH",
            other_user.clone(),
            Some(json!({"display_name":"foreign"})),
        ),
        ("DELETE", other_user, None),
        ("GET", other_device.clone(), None),
        (
            "PATCH",
            other_device.clone(),
            Some(json!({"alias":"foreign"})),
        ),
        ("DELETE", other_device.clone(), None),
        (
            "POST",
            format!("{other_device}/claim"),
            Some(json!({"code":"claim-code"})),
        ),
        ("POST", format!("{other_device}/disconnect"), None),
        (
            "PATCH",
            other_group.clone(),
            Some(json!({"name":"foreign"})),
        ),
        ("DELETE", other_group, None),
        ("GET", other_entries.clone(), None),
        (
            "POST",
            other_entries,
            Some(json!({"device_id":admin.id("device")})),
        ),
        (
            "PATCH",
            other_entry.clone(),
            Some(json!({"alias":"foreign"})),
        ),
        ("DELETE", other_entry, None),
        ("PATCH", other_book.clone(), Some(json!({"name":"foreign"}))),
        ("DELETE", other_book, None),
        ("GET", other_policy.clone(), None),
        ("PUT", other_policy.clone(), Some(policy("always"))),
        ("DELETE", other_policy, None),
        (
            "POST",
            format!("/sessions/{}/terminate", other.id("session")),
            None,
        ),
        (
            "DELETE",
            format!("/agent-tokens/{}", other.id("agent")),
            None,
        ),
        ("DELETE", format!("/webhooks/{}", other.id("webhook")), None),
        (
            "POST",
            "/integrations/sessions".into(),
            Some(json!({
                "device_id":other.id("device"),"scopes":["view"],"ttl_seconds":60
            })),
        ),
        (
            "POST",
            "/agent-tokens".into(),
            Some(json!({
                "name":"foreign","scopes":["devices:read"],"device_ids":[other.id("device")]
            })),
        ),
    ] {
        let (status, value) = admin.call(router, method, &path, body).await;
        assert_eq!(status, StatusCode::NOT_FOUND, "{method} {path}: {value}");
    }

    for (path, input) in [
        (
            format!("/devices/{}", admin.id("device")),
            json!({"owner_id":other.user_id()}),
        ),
        (
            format!("/devices/{}", admin.id("device")),
            json!({"group_id":other.id("group")}),
        ),
        (
            format!("/address-books/{}", admin.id("book")),
            json!({"shared_with":[other.user_id()]}),
        ),
    ] {
        let (status, value) = admin.call(router, "PATCH", &path, Some(input)).await;
        assert_eq!(status, StatusCode::BAD_REQUEST, "{path}: {value}");
    }
    let entries = format!("/address-books/{}/entries", admin.id("book"));
    let (status, entry) = admin
        .call(
            router,
            "POST",
            &entries,
            Some(json!({"device_id":other.id("device")})),
        )
        .await;
    assert_eq!(status, StatusCode::CREATED, "{entry}");
    assert_eq!(entry["device_id"], other.id("device"));
    for field in ["device_name", "platform", "online"] {
        assert!(entry[field].is_null(), "{entry}");
    }
    let csv = raw(
        router,
        "GET",
        "/audit/export?type=file_transfer",
        Some(admin.bearer()),
        None,
    )
    .await;
    assert_eq!(csv.status(), StatusCode::OK);
    let bytes = to_bytes(csv.into_body(), 8192).await.unwrap();
    let csv = std::str::from_utf8(&bytes).unwrap();
    assert!(csv.contains(&admin.id("audit")), "{csv}");
    assert!(!csv.contains(&other.id("audit")), "{csv}");

    let token = admin.id("bearer");
    let (status, devices, _) = call(router, "GET", "/devices", Some(&token), None).await;
    assert_eq!(status, StatusCode::OK, "{devices}");
    assert_eq!(devices["items"].as_array().unwrap().len(), 1);
    assert_eq!(devices["items"][0]["id"], admin.id("device"));
    assert_eq!(
        call(
            router,
            "GET",
            &format!("/devices/{}", other.id("device")),
            Some(&token),
            None
        )
        .await
        .0,
        StatusCode::NOT_FOUND
    );
    let (_, audit) = admin
        .call(router, "GET", "/audit?type=agent_action", None)
        .await;
    for event in audit["items"]
        .as_array()
        .filter(|events| !events.is_empty())
        .unwrap()
    {
        assert_eq!(event["actor"]["agent_token_id"], admin.id("agent"));
    }
}

#[tokio::test]
async fn tenant_administrators_and_agents_only_access_their_own_data() {
    let (fixture, db, admins) = two_tenants().await;
    seed_catalog(&db, &admins).await;
    let [default, second] = &admins;
    assert_eq!(default.user_id(), fixture.admin_id);
    assert_eq!(second.user_id(), "second_admin");
    assert_ne!(default.user_id(), second.user_id());
    for (admin, other) in [(default, second), (second, default)] {
        assert_eq!(
            access_claims(&admin.tokens["access_token"])["tenant_id"],
            admin.tenant
        );
        verify_catalog_boundary(&fixture.router, admin, other).await;
    }
    let user = json!({"username":"support","display_name":"Support","password":"support-pass","role":"user"});
    for admin in &admins {
        let (status, _) = admin
            .call(&fixture.router, "POST", "/users", Some(user.clone()))
            .await;
        assert_eq!(status, StatusCode::CREATED);
        let (status, _) = admin
            .call(&fixture.router, "POST", "/users", Some(user.clone()))
            .await;
        assert_eq!(status, StatusCode::CONFLICT);
    }

    db.close().await;
    fixture.server.shutdown().await.unwrap();
}

#[tokio::test]
async fn tenant_refresh_qr_approval_and_settings_stay_bound_to_the_tenant() {
    let (fixture, db, admins) = two_tenants().await;
    let [default, second] = &admins;
    let router = &fixture.router;
    for (admin, other) in [(default, second), (second, default)] {
        assert_eq!(
            admin
                .call(
                    router,
                    "POST",
                    "/auth/logout",
                    Some(json!({
                        "refresh_token":other.tokens["refresh_token"]
                    }))
                )
                .await
                .0,
            StatusCode::NO_CONTENT
        );
    }
    for admin in &admins {
        let rotated = refresh(router, &admin.tokens["refresh_token"], admin.tenant).await;
        let (_, me, _) = call(
            router,
            "GET",
            "/auth/me",
            rotated["access_token"].as_str(),
            None,
        )
        .await;
        assert_eq!(me["id"], admin.user_id());
        let stored_tenant: String =
            sqlx::query_scalar("SELECT tenant_id FROM refresh_tokens WHERE token_hash = ?")
                .bind(digest(rotated["refresh_token"].as_str().unwrap()))
                .fetch_one(&db)
                .await
                .unwrap();
        assert_eq!(stored_tenant, admin.tenant);
    }
    assert_eq!(
        call(
            router,
            "POST",
            "/auth/login",
            None,
            Some(json!({
                "username":"admin","password":"admin-test-password","tenant_id":"unknown"
            }))
        )
        .await
        .0,
        StatusCode::UNAUTHORIZED
    );

    let (status, qr, _) = call(
        router,
        "POST",
        "/auth/qr/start?tenant_id=second",
        None,
        None,
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{qr}");
    let poll = format!("/auth/qr/{}", qr["qr_id"].as_str().unwrap());
    let approve = format!("{poll}/approve");
    assert_eq!(
        default.call(router, "POST", &approve, None).await.0,
        StatusCode::GONE
    );
    assert_eq!(
        default
            .call(router, "POST", &approve, Some(json!({"approve":false})))
            .await
            .0,
        StatusCode::GONE
    );
    assert_eq!(
        call(router, "GET", &poll, None, None).await.1["status"],
        "pending"
    );
    assert_eq!(
        second.call(router, "POST", &approve, None).await.0,
        StatusCode::NO_CONTENT
    );
    let (_, approved, _) = call(router, "GET", &poll, None, None).await;
    assert_eq!(approved["status"], "approved");
    assert_eq!(approved["tokens"]["user"]["id"], second.user_id());
    assert_eq!(
        access_claims(&approved["tokens"]["access_token"])["tenant_id"],
        "second"
    );
    let _ = refresh(router, &approved["tokens"]["refresh_token"], "second").await;
    assert_eq!(
        call(router, "GET", &poll, None, None).await.1["status"],
        "expired"
    );

    let (_, mut shared) = default.call(router, "GET", "/settings", None).await;
    shared["server_name"] = json!("Default organization");
    shared["relay_bandwidth_kbps"] = json!(64);
    shared["trusted_issuers"] = json!([{
        "issuer":"https://example.com","jwks_url":"https://example.com/jwks",
        "audience":"kubedesk-api"
    }]);
    assert_eq!(
        default
            .call(router, "PUT", "/settings", Some(shared.clone()))
            .await
            .0,
        StatusCode::OK
    );
    let (_, mut org) = second.call(router, "GET", "/settings", None).await;
    assert_eq!(org["server_name"], "KubeDesk");
    assert_eq!(org["relay_bandwidth_kbps"], 64);
    assert_eq!(org["trusted_issuers"], json!([]));
    org["server_name"] = json!("Second organization");
    org["registration_mode"] = json!("approval");
    let mut changed = org.clone();
    changed["relay_bandwidth_kbps"] = json!(65);
    assert_eq!(
        second
            .call(router, "PUT", "/settings", Some(changed))
            .await
            .0,
        StatusCode::FORBIDDEN
    );
    assert_eq!(
        second
            .call(router, "PUT", "/settings", Some(org.clone()))
            .await
            .0,
        StatusCode::OK
    );
    assert_eq!(
        default.call(router, "GET", "/settings", None).await.1,
        shared
    );

    db.close().await;
    fixture.server.shutdown().await.unwrap();
    let restarted = kd_server::start(config(&fixture._dir)).await.unwrap();
    let router = restarted.router();
    assert_eq!(
        default.call(&router, "GET", "/settings", None).await.1,
        shared
    );
    assert_eq!(second.call(&router, "GET", "/settings", None).await.1, org);
    restarted.shutdown().await.unwrap();
}

async fn register_device(
    server: &RunningServer,
    admin: &TenantAdmin,
) -> (ControlConnection, tokio::sync::broadcast::Receiver<Event>) {
    let info = discover_with_pin(
        &format!("http://{}", server.http_addr),
        &mut ServerPin::Manual(server.public_key()),
    )
    .await
    .unwrap()
    .0;
    let device =
        ControlConnection::connect(info, admin.identity.clone(), Transports::websocket_only())
            .await
            .unwrap();
    let events = device.events();
    let id = admin.id("device");
    assert_eq!(
        device
            .register(Some(id.clone()), "Test device", Platform::Linux, vec![])
            .await
            .unwrap(),
        id
    );
    (device, events)
}

async fn report_ended(device: &ControlConnection, id: &str) {
    device
        .report_session(SessionReport {
            session_id: id.into(),
            path: "direct".into(),
            ended: true,
            bytes: 24,
            agent_action: None,
        })
        .await
        .unwrap();
}

#[tokio::test]
async fn policy_changes_roll_back_when_audit_cannot_be_written() {
    let (fixture, db, [admin, _]) = two_tenants().await;
    let router = &fixture.router;
    let group_path = format!("/policies/groups/{}", admin.id("group"));
    let (status, global) = admin.call(router, "GET", "/policies/global", None).await;
    assert_eq!(status, StatusCode::OK);
    let mut restricted = global.clone();
    restricted["permissions"]["kvm"] = json!(false);
    assert_eq!(
        admin
            .call(router, "PUT", &group_path, Some(restricted.clone()))
            .await,
        (StatusCode::OK, restricted.clone())
    );
    sqlx::query(
        "CREATE TRIGGER reject_policy_audit BEFORE INSERT ON audit_events
         WHEN NEW.type = 'policy_changed' BEGIN SELECT RAISE(ABORT, 'audit unavailable'); END",
    )
    .execute(&db)
    .await
    .unwrap();

    for (method, path, body, saved) in [
        ("PUT", "/policies/global", Some(restricted.clone()), global),
        ("DELETE", group_path.as_str(), None, restricted),
    ] {
        assert_eq!(
            admin.call(router, method, path, body).await.0,
            StatusCode::INTERNAL_SERVER_ERROR
        );
        assert_eq!(
            admin.call(router, "GET", path, None).await,
            (StatusCode::OK, saved)
        );
    }
    fixture.server.shutdown().await.unwrap();
}

#[tokio::test]
async fn live_policy_and_webhooks_follow_the_controlled_device_tenant() {
    let (fixture, db, admins) = two_tenants().await;
    let [default, second] = &admins;
    let router = &fixture.router;
    let complete_policy = |recording, fraud_warnings| {
        let mut policy = policy(recording);
        policy["fraud_warnings"] = json!(fraud_warnings);
        for key in NEARBY_PERMISSIONS {
            policy["permissions"][key] = json!(true);
        }
        policy
    };
    let (first_device, mut first_events) = register_device(&fixture.server, default).await;
    let (second_device, mut second_events) = register_device(&fixture.server, second).await;
    assert_eq!(
        policy_event(&mut first_events).await,
        complete_policy("off", true)
    );
    assert_eq!(
        policy_event(&mut second_events).await,
        complete_policy("ask", true)
    );

    let mut global = complete_policy("always", false);
    global["permissions"]["cast_send"] = json!(false);
    global["permissions"]["second_screen"] = json!(false);
    assert_eq!(
        default
            .call(router, "PUT", "/policies/global", Some(global.clone()))
            .await
            .0,
        StatusCode::OK
    );
    assert_eq!(policy_event(&mut first_events).await, global);
    let path = format!("/policies/groups/{}", second.id("group"));
    let mut group = complete_policy("off", false);
    group["permissions"]["cast_receive"] = json!(false);
    group["permissions"]["kvm"] = json!(false);
    assert_eq!(
        second
            .call(router, "PUT", &path, Some(group.clone()))
            .await
            .0,
        StatusCode::OK
    );
    assert_eq!(policy_event(&mut second_events).await, group);
    assert_eq!(
        second.call(router, "DELETE", &path, None).await.0,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        policy_event(&mut second_events).await,
        complete_policy("ask", true)
    );
    assert!(matches!(
        first_events.try_recv(),
        Err(tokio::sync::broadcast::error::TryRecvError::Empty)
    ));

    let first_id = default.id("device");
    let second_id = second.id("device");
    let presence = format!("/integrations/presence?ids={first_id},{second_id}");
    for (admin, own, other) in [
        (default, &first_id, &second_id),
        (second, &second_id, &first_id),
    ] {
        let (_, online) = admin.call(router, "GET", &presence, None).await;
        assert_eq!(online[own], true);
        assert_eq!(online[other], false);
    }

    let (_, mut org) = second.call(router, "GET", "/settings", None).await;
    org["registration_mode"] = json!("approval");
    assert_eq!(
        second.call(router, "PUT", "/settings", Some(org)).await.0,
        StatusCode::OK
    );
    let device_path = format!("/devices/{second_id}");
    assert_eq!(
        second
            .call(
                router,
                "PATCH",
                &device_path,
                Some(json!({"owner_id":null}))
            )
            .await
            .0,
        StatusCode::OK
    );
    sqlx::query("UPDATE devices SET pending_approval = 1 WHERE tenant_id = ? AND id = ?")
        .bind(second.tenant)
        .bind(&second_id)
        .execute(&db)
        .await
        .unwrap();
    assert!(matches!(
        first_device.connect_request(&second_id, vec![]).await,
        Err(kd_rendezvous::Error::ConnectRejected(
            kd_proto::v1::ConnectErrorCode::PendingApproval
        ))
    ));
    let approve_path = format!("{device_path}/approve");
    assert_eq!(
        default.call(router, "POST", &approve_path, None).await.0,
        StatusCode::NOT_FOUND
    );
    assert_eq!(
        second.call(router, "POST", &approve_path, None).await.0,
        StatusCode::NO_CONTENT
    );

    let (sender, mut delivery) = tokio::sync::mpsc::channel(16);
    let app = Router::new().route(
        "/{tenant}",
        axum::routing::post(
            move |axum::extract::Path(tenant): axum::extract::Path<String>,
                  axum::Json(body): axum::Json<Value>| {
                let sender = sender.clone();
                async move {
                    sender.send((tenant, body)).await.unwrap();
                    StatusCode::NO_CONTENT
                }
            },
        ),
    );
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let address = listener.local_addr().unwrap();
    let sink = tokio::spawn(async move { axum::serve(listener, app).await.unwrap() });
    for admin in &admins {
        assert_eq!(
            admin
                .call(
                    router,
                    "POST",
                    "/webhooks",
                    Some(json!({
                        "url":format!("http://{address}/{}",admin.tenant),
                        "events":["session_start","session_end"]
                    }))
                )
                .await
                .0,
            StatusCode::CREATED
        );
    }

    let to_second = first_device
        .connect_request(&second_id, vec![])
        .await
        .unwrap();
    let notice = incoming(&mut second_events).await;
    assert_eq!(notice.session_id, to_second.session_id);
    assert_eq!(notice.controller_id, first_id);
    assert!(!notice.server_authorized);
    assert_eq!(
        default
            .call(
                router,
                "POST",
                &format!("/sessions/{}/terminate", to_second.session_id),
                None
            )
            .await
            .0,
        StatusCode::NOT_FOUND
    );
    assert_eq!(
        default
            .call(
                router,
                "POST",
                &format!("/devices/{first_id}/disconnect"),
                None
            )
            .await
            .0,
        StatusCode::NO_CONTENT
    );
    let (_, active) = second
        .call(router, "GET", "/sessions?active=true", None)
        .await;
    assert_eq!(active["items"][0]["id"], to_second.session_id);
    assert_eq!(
        active["items"][0]["controller"],
        json!({"device_id":first_id})
    );
    report_ended(&second_device, &to_second.session_id).await;

    let (status, code) = default
        .call(
            router,
            "POST",
            "/integrations/sessions",
            Some(json!({
                "device_id":first_id,"scopes":["view"],"ttl_seconds":60
            })),
        )
        .await;
    assert_eq!(status, StatusCode::CREATED, "{code}");
    let code = code["connect_code"].as_str().unwrap();
    let path = format!("/integrations/sessions/{code}");
    assert_eq!(
        call(router, "GET", &path, None, None).await.1,
        json!({"device_id":first_id})
    );
    let to_default = second_device
        .connect_request_with_code(&first_id, vec![], code.into())
        .await
        .unwrap();
    let next = tokio::time::timeout(Duration::from_secs(3), first_events.recv())
        .await
        .unwrap()
        .unwrap();
    let Event::IncomingConnection(notice) = next else {
        panic!("Unexpected event in the default tenant: {next:?}");
    };
    assert_eq!(notice.session_id, to_default.session_id);
    assert_eq!(notice.controller_id, second_id);
    assert!(notice.server_authorized);
    assert_eq!(
        call(router, "GET", &path, None, None).await.0,
        StatusCode::NOT_FOUND
    );
    report_ended(&first_device, &to_default.session_id).await;

    for (admin, session, other) in [
        (default, &to_default, &to_second),
        (second, &to_second, &to_default),
    ] {
        let (_, sessions) = admin.call(router, "GET", "/sessions", None).await;
        assert_eq!(sessions["items"].as_array().unwrap().len(), 1);
        assert_eq!(sessions["items"][0]["id"], session.session_id);
        assert_eq!(sessions["items"][0]["bytes"], 24);
        for kind in ["session_start", "session_end"] {
            let (_, audit) = admin
                .call(router, "GET", &format!("/audit?type={kind}"), None)
                .await;
            assert_eq!(audit["items"].as_array().unwrap().len(), 1);
            assert_eq!(
                audit["items"][0]["detail"]["session_id"],
                session.session_id
            );
            assert_ne!(audit["items"][0]["detail"]["session_id"], other.session_id);
        }
    }
    let mut received = std::collections::BTreeSet::new();
    for _ in 0..4 {
        let (tenant, event) = tokio::time::timeout(Duration::from_secs(8), delivery.recv())
            .await
            .unwrap()
            .unwrap();
        let expected = match tenant.as_str() {
            "default" => &to_default.session_id,
            "second" => &to_second.session_id,
            other => panic!("Unexpected webhook recipient {other}"),
        };
        assert_eq!(event["detail"]["session_id"], *expected);
        assert!(received.insert((tenant, event["type"].as_str().unwrap().to_owned())));
    }
    assert!(
        tokio::time::timeout(Duration::from_millis(500), delivery.recv())
            .await
            .is_err()
    );

    assert!(matches!(
        second_device
            .register(Some(first_id), "Test device", Platform::Linux, vec![])
            .await,
        Err(kd_rendezvous::Error::RegistrationRejected(
            kd_proto::v1::RegisterStatus::IdTaken
        ))
    ));
    sink.abort();
    db.close().await;
    fixture.server.shutdown().await.unwrap();
}
