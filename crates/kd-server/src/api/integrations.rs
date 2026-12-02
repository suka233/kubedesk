use super::{
    Error, ListQuery, Result, admin_action,
    auth::{Principal, SCOPES},
    decode_json, hash, now, optional_stamp, page, parse_stamp, random, stamp, text,
};
use crate::{
    Config, State,
    config::{TrustedIssuer, validate_http_url, validate_issuer},
    db::{DEFAULT_TENANT, Store},
};
use axum::{
    Json,
    extract::{Path, Query, State as AxumState},
    http::StatusCode,
};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use sqlx::{Row, SqliteConnection, sqlite::SqliteRow};
use std::{collections::BTreeSet, sync::Arc};

#[derive(Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct Settings {
    pub server_name: String,
    pub public_url: String,
    pub relay_bandwidth_kbps: u64,
    pub registration_mode: String,
    pub trusted_issuers: Vec<TrustedIssuer>,
}

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct TenantSettings {
    server_name: String,
    pub registration_mode: String,
}

impl TenantSettings {
    pub async fn load<'e>(
        executor: impl sqlx::SqliteExecutor<'e>,
        tenant_id: &str,
    ) -> anyhow::Result<Self> {
        let value: Option<String> =
            sqlx::query_scalar("SELECT value FROM settings WHERE id = ? AND tenant_id = ?")
                .bind(format!("tenant:{tenant_id}"))
                .bind(tenant_id)
                .fetch_optional(executor)
                .await?;
        Ok(value
            .map(|v| serde_json::from_str(&v))
            .transpose()?
            .unwrap_or_else(|| Self {
                server_name: "KubeDesk".into(),
                registration_mode: "open".into(),
            }))
    }
}

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct ServerSettings {
    pub public_url: String,
    relay_bandwidth_kbps: u64,
    pub trusted_issuers: Vec<TrustedIssuer>,
}

impl ServerSettings {
    pub async fn load(store: &Store, config: &Config) -> anyhow::Result<(Self, u64)> {
        let value: Option<String> = sqlx::query_scalar(
            "SELECT value FROM settings WHERE id = 'server' AND tenant_id IS NULL",
        )
        .fetch_optional(&store.pool)
        .await?;
        let persisted = value.is_some();
        let mut settings = value
            .map(|v| serde_json::from_str(&v))
            .transpose()?
            .unwrap_or_else(|| Self {
                public_url: config.public_url.clone(),
                relay_bandwidth_kbps: config
                    .relay_bytes_per_second
                    .saturating_mul(8)
                    .div_ceil(1000),
                trusted_issuers: Vec::new(),
            });
        if !config.trusted_issuers.is_empty() {
            settings.trusted_issuers = config.trusted_issuers.clone();
        }
        let rate = if persisted {
            settings.relay_bandwidth_kbps.saturating_mul(1000) / 8
        } else {
            config.relay_bytes_per_second
        };
        Ok((settings, rate))
    }
}
pub(crate) async fn get_settings(
    AxumState(state): AxumState<Arc<State>>,
    principal: Principal,
) -> Result<Json<Settings>> {
    principal.admin()?;
    let server = state.server_settings.read().await;
    let tenant = TenantSettings::load(&state.store.pool, &principal.tenant_id).await?;
    Ok(Json(Settings {
        server_name: tenant.server_name,
        public_url: server.public_url.clone(),
        relay_bandwidth_kbps: server.relay_bandwidth_kbps,
        registration_mode: tenant.registration_mode,
        trusted_issuers: if principal.tenant_id == DEFAULT_TENANT {
            server.trusted_issuers.clone()
        } else {
            Vec::new()
        },
    }))
}
pub(crate) async fn put_settings(
    AxumState(state): AxumState<Arc<State>>,
    principal: Principal,
    Json(body): Json<Settings>,
) -> Result<Json<Settings>> {
    principal.admin()?;
    text(&body.server_name, 128)?;
    if !matches!(
        body.registration_mode.as_str(),
        "open" | "approval" | "closed"
    ) || body.trusted_issuers.len() > 32
        || body.relay_bandwidth_kbps > 8_000_000_000
    {
        return Err(Error::bad(
            "Invalid registration mode, issuer count or bandwidth",
        ));
    }
    Config {
        public_url: body.public_url.clone(),
        ..Config::default()
    }
    .validate()
    .map_err(|_| Error::bad("public_url must be an HTTP(S) origin"))?;
    let mut unique = BTreeSet::new();
    for issuer in &body.trusted_issuers {
        validate_issuer(issuer)
            .map_err(|_| Error::bad("Invalid trusted issuer, audience or JWKS URL"))?;
        if !unique.insert(&issuer.issuer) {
            return Err(Error::bad("Duplicate issuer"));
        }
    }
    let tenant = TenantSettings {
        server_name: body.server_name.clone(),
        registration_mode: body.registration_mode.clone(),
    };
    let mut server = state.server_settings.write().await;
    let shared_update = if principal.tenant_id == DEFAULT_TENANT {
        Some(ServerSettings {
            public_url: body.public_url.clone(),
            relay_bandwidth_kbps: body.relay_bandwidth_kbps,
            trusted_issuers: body.trusted_issuers.clone(),
        })
    } else {
        if body.public_url != server.public_url
            || body.relay_bandwidth_kbps != server.relay_bandwidth_kbps
            || !body.trusted_issuers.is_empty()
        {
            return Err(Error::forbidden());
        }
        None
    };
    let mut tx = state.store.pool.begin().await?;
    sqlx::query(
        "INSERT INTO settings (id,tenant_id,value) VALUES (?, ?, ?)
         ON CONFLICT (id) DO UPDATE SET value = excluded.value WHERE tenant_id = excluded.tenant_id",
    )
    .bind(format!("tenant:{}", principal.tenant_id))
    .bind(&principal.tenant_id)
    .bind(serde_json::to_string(&tenant).expect("tenant settings JSON"))
    .execute(&mut *tx)
    .await?;
    if let Some(shared) = &shared_update {
        sqlx::query(
            "INSERT INTO settings (id,tenant_id,value) VALUES ('server', NULL, ?)
             ON CONFLICT (id) DO UPDATE SET value = excluded.value WHERE tenant_id IS NULL",
        )
        .bind(serde_json::to_string(shared).expect("server settings JSON"))
        .execute(&mut *tx)
        .await?;
    }
    tx.commit().await?;
    if let Some(shared) = shared_update {
        let rate = shared.relay_bandwidth_kbps.saturating_mul(1000) / 8;
        state
            .relay_rate
            .store(rate, std::sync::atomic::Ordering::Relaxed);
        if let Some(runtime) = &state.platform {
            runtime.aggregate_limit.set_rate(rate);
        }
        *server = shared;
    }
    drop(server);
    admin_action(&state, &principal, "settings_updated", "server").await?;
    Ok(Json(body))
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct ConnectCodeInput {
    device_id: String,
    scopes: Vec<String>,
    ttl_seconds: u64,
}
pub(crate) async fn create_code(
    AxumState(state): AxumState<Arc<State>>,
    principal: Principal,
    Json(body): Json<ConnectCodeInput>,
) -> Result<(StatusCode, Json<Value>)> {
    principal.require("sessions:create")?;
    let device = super::devices::row(&state, &principal.tenant_id, &body.device_id).await?;
    principal.device(&body.device_id, device.get("owner_id"))?;
    if !(1..=3600).contains(&body.ttl_seconds)
        || body.scopes.is_empty()
        || body.scopes.len() > 16
        || body
            .scopes
            .iter()
            .any(|s| !SESSION_SCOPES.contains(&s.as_str()))
    {
        return Err(Error::bad(
            "Invalid session scopes or TTL (1 to 3600 seconds)",
        ));
    }
    let code = random(32)?;
    let link = format!("{}/g/{code}", state.public_origin().await?);
    let expires = now() + body.ttl_seconds as i64 * 1000;
    let changed = sqlx::query(
        "INSERT INTO connection_codes (code_hash,device_id,user_id,agent_token_id,scopes,expires_at,tenant_id)
         SELECT ?, d.id, (SELECT id FROM users WHERE id = ? AND tenant_id = d.tenant_id),
             ?, ?, ?, d.tenant_id
         FROM devices d WHERE d.tenant_id = ? AND d.id = ? AND d.pubkey = ?",
    )
    .bind(hash(&code))
    .bind(&principal.user_id)
    .bind(&principal.agent_id)
    .bind(json!(body.scopes).to_string())
    .bind(expires)
    .bind(&principal.tenant_id)
    .bind(&body.device_id)
    .bind(device.get::<&[u8], _>("pubkey"))
    .execute(&state.store.pool)
    .await?
    .rows_affected();
    if changed == 0 {
        return Err(Error::missing());
    }
    admin_action(
        &state,
        &principal,
        "connection_code_created",
        &body.device_id,
    )
    .await?;
    Ok((
        StatusCode::CREATED,
        Json(
            json!({"device_id":body.device_id,"connect_code":code,"expires_at":stamp(expires),"scopes":body.scopes,"guest_link":link}),
        ),
    ))
}
pub(crate) const SESSION_SCOPES: &[&str] = &[
    "view",
    "input",
    "annotation",
    "chat",
    "privacy",
    "clipboard",
    "file",
    "audio",
    "voice",
    "camera",
    "terminal",
    "tunnel",
    "restart",
    "agent",
];

struct ConnectionCode {
    tenant_id: String,
    device_id: String,
    scopes: Vec<String>,
    user: Option<String>,
    agent: Option<kd_proto::v1::AgentAuthorization>,
}

fn code_hash(code: &str) -> Option<String> {
    (!code.is_empty()
        && code.len() <= 128
        && code
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_')))
    .then(|| hash(code))
}

async fn lookup_code(conn: &mut SqliteConnection, hash: &str) -> Result<Option<ConnectionCode>> {
    let Some(row) = sqlx::query(
        "SELECT c.tenant_id, c.device_id, c.scopes, c.user_id, a.id AS agent_id,
                a.scopes AS agent_scopes, a.device_ids, a.expires_at AS agent_expiry
         FROM connection_codes c
         JOIN devices d ON d.id = c.device_id AND d.tenant_id = c.tenant_id
         LEFT JOIN users u ON u.id = c.user_id AND u.tenant_id = c.tenant_id
         LEFT JOIN agent_tokens a ON a.id = c.agent_token_id AND a.tenant_id = c.tenant_id
             AND a.user_id = c.user_id
         WHERE c.code_hash = ?1 AND c.expires_at > ?2
           AND (c.user_id IS NULL OR u.disabled = 0)
           AND (c.agent_token_id IS NULL OR (a.id IS NOT NULL
             AND (a.expires_at IS NULL OR a.expires_at > ?2)))",
    )
    .bind(hash)
    .bind(now())
    .fetch_optional(conn)
    .await?
    else {
        return Ok(None);
    };
    let device_id: String = row.get("device_id");
    let agent = if let Some(id) = row.get::<Option<String>, _>("agent_id") {
        let scopes: Vec<String> =
            serde_json::from_str(row.get("agent_scopes")).map_err(|_| Error::forbidden())?;
        let device_ids: Vec<String> =
            serde_json::from_str(row.get("device_ids")).map_err(|_| Error::forbidden())?;
        if !scopes
            .iter()
            .any(|s| s == "sessions:create" || s == "admin")
            || (!device_ids.is_empty() && !device_ids.contains(&device_id))
        {
            return Ok(None);
        }
        Some(kd_proto::v1::AgentAuthorization {
            token_id: id,
            scopes,
            device_ids,
            expires_at_ms: row.get::<Option<i64>, _>("agent_expiry").unwrap_or(0),
        })
    } else {
        None
    };
    Ok(Some(ConnectionCode {
        tenant_id: row.get("tenant_id"),
        device_id,
        scopes: serde_json::from_str(row.get("scopes")).expect("stored scopes"),
        user: row.get("user_id"),
        agent,
    }))
}

pub(crate) async fn guest_device(state: &State, code: &str) -> Result<Option<String>> {
    let Some(hash) = code_hash(code) else {
        return Ok(None);
    };
    let mut conn = state.store.pool.acquire().await?;
    Ok(lookup_code(&mut conn, &hash)
        .await?
        .map(|code| code.device_id))
}

pub(crate) async fn resolve_guest(
    AxumState(state): AxumState<Arc<State>>,
    Path(code): Path<String>,
) -> Result<Json<Value>> {
    let id = guest_device(&state, &code)
        .await?
        .ok_or_else(Error::missing)?;
    Ok(Json(json!({"device_id": id})))
}

pub(crate) async fn consume_code(
    state: &State,
    code: &str,
    tenant_id: &str,
    device_id: &str,
) -> Result<(
    Vec<String>,
    Option<String>,
    Option<kd_proto::v1::AgentAuthorization>,
)> {
    let hash = code_hash(code).ok_or_else(Error::forbidden)?;
    let mut tx = state.store.pool.begin().await?;
    let code = lookup_code(&mut tx, &hash)
        .await?
        .filter(|code| code.tenant_id == tenant_id && code.device_id == device_id)
        .ok_or_else(Error::forbidden)?;
    let changed = sqlx::query(
        "DELETE FROM connection_codes WHERE code_hash = ? AND tenant_id = ? AND expires_at > ?",
    )
    .bind(hash)
    .bind(tenant_id)
    .bind(now())
    .execute(&mut *tx)
    .await?
    .rows_affected();
    if changed != 1 {
        return Err(Error::forbidden());
    }
    tx.commit().await?;
    Ok((code.scopes, code.user, code.agent))
}
pub(crate) async fn presence(
    AxumState(state): AxumState<Arc<State>>,
    principal: Principal,
    Query(query): Query<ListQuery>,
) -> Result<Json<Value>> {
    principal.require("devices:read")?;
    let ids = query
        .filter("ids")
        .unwrap_or_default()
        .split(',')
        .filter(|s| !s.is_empty())
        .collect::<Vec<_>>();
    if ids.len() > 200 {
        return Err(Error::bad("Too many device IDs"));
    }
    let mut result = json!({});
    for id in ids {
        let row = super::devices::row(&state, &principal.tenant_id, id).await;
        let online = if let Ok(row) = row
            && principal.device(id, row.get("owner_id")).is_ok()
        {
            state.device_online(id, row.get("pubkey")).await
        } else {
            false
        };
        result[id] = json!(online);
    }
    Ok(Json(result))
}

fn agent_value(row: &SqliteRow) -> Value {
    json!({"id":row.get::<String,_>("id"),"name":row.get::<String,_>("name"),"scopes":decode_json(row.get("scopes")),"device_ids":decode_json(row.get("device_ids")),"expires_at":optional_stamp(row.get("expires_at")),"created_at":stamp(row.get("created_at")),"last_used_at":optional_stamp(row.get("last_used_at"))})
}
pub(crate) async fn agents(
    AxumState(state): AxumState<Arc<State>>,
    principal: Principal,
    Query(query): Query<ListQuery>,
) -> Result<Json<Value>> {
    principal.admin()?;
    let rows = sqlx::query("SELECT * FROM agent_tokens WHERE tenant_id = ?")
        .bind(&principal.tenant_id)
        .fetch_all(&state.store.pool)
        .await?;
    page(
        rows.iter().map(agent_value).collect(),
        &query,
        &["id", "name", "created_at", "expires_at", "last_used_at"],
        "created_at",
    )
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct AgentInput {
    name: String,
    scopes: Vec<String>,
    #[serde(default)]
    device_ids: Vec<String>,
    expires_at: Option<String>,
}
pub(crate) async fn create_agent(
    AxumState(state): AxumState<Arc<State>>,
    principal: Principal,
    Json(body): Json<AgentInput>,
) -> Result<(StatusCode, Json<Value>)> {
    principal.admin()?;
    text(&body.name, 128)?;
    if principal.agent_id.is_some() {
        return Err(Error::forbidden());
    }
    if body.scopes.is_empty()
        || body.scopes.len() > SCOPES.len()
        || body.scopes.iter().any(|s| !SCOPES.contains(&s.as_str()))
        || body.device_ids.len() > 1000
    {
        return Err(Error::bad("Invalid scopes or device list"));
    }
    let expires = body.expires_at.as_deref().map(parse_stamp).transpose()?;
    if expires.is_some_and(|t| t <= now()) {
        return Err(Error::bad("Expiration must be in the future"));
    }
    for id in &body.device_ids {
        super::devices::row(&state, &principal.tenant_id, id).await?;
    }
    let id = random(16)?;
    let token = random(32)?;
    let row = sqlx::query(
        "INSERT INTO agent_tokens (id,user_id,token_hash,name,scopes,device_ids,expires_at,created_at,tenant_id)
         SELECT ?, id, ?, ?, ?, ?, ?, ?, tenant_id FROM users WHERE id = ? AND tenant_id = ?
         RETURNING *",
    )
    .bind(&id)
    .bind(hash(&token))
    .bind(body.name)
    .bind(json!(body.scopes).to_string())
    .bind(json!(body.device_ids).to_string())
    .bind(expires)
    .bind(now())
    .bind(&principal.user_id)
    .bind(&principal.tenant_id)
    .fetch_optional(&state.store.pool)
    .await?
    .ok_or_else(|| Error::bad("Referenced resource does not exist"))?;
    let mut value = agent_value(&row);
    value["token"] = json!(token);
    admin_action(&state, &principal, "agent_token_created", &id).await?;
    Ok((StatusCode::CREATED, Json(value)))
}
pub(crate) async fn remove_agent(
    AxumState(state): AxumState<Arc<State>>,
    principal: Principal,
    Path(id): Path<String>,
) -> Result<StatusCode> {
    principal.admin()?;
    if sqlx::query("DELETE FROM agent_tokens WHERE id = ? AND tenant_id = ?")
        .bind(&id)
        .bind(&principal.tenant_id)
        .execute(&state.store.pool)
        .await?
        .rows_affected()
        == 0
    {
        return Err(Error::missing());
    }
    let sessions: Vec<String> = sqlx::query_scalar(
        "SELECT id FROM sessions WHERE tenant_id = ? AND agent_token_id = ? AND ended_at IS NULL",
    )
    .bind(&principal.tenant_id)
    .bind(&id)
    .fetch_all(&state.store.pool)
    .await?;
    for session in sessions {
        super::activity::terminate_one(&state, &principal.tenant_id, &session).await?;
    }
    admin_action(&state, &principal, "agent_token_deleted", &id).await?;
    Ok(StatusCode::NO_CONTENT)
}

pub(crate) const AUDIT_TYPES: &[&str] = &[
    "login",
    "login_failed",
    "session_start",
    "session_end",
    "file_transfer",
    "device_registered",
    "id_conflict",
    "policy_changed",
    "agent_action",
    "admin_action",
];
fn webhook_value(row: &SqliteRow) -> Value {
    json!({"id":row.get::<String,_>("id"),"url":row.get::<String,_>("url"),"events":decode_json(row.get("events"))})
}
pub(crate) async fn webhooks(
    AxumState(state): AxumState<Arc<State>>,
    principal: Principal,
    Query(query): Query<ListQuery>,
) -> Result<Json<Value>> {
    principal.admin()?;
    let rows = sqlx::query("SELECT id,url,events FROM webhooks WHERE tenant_id = ?")
        .bind(&principal.tenant_id)
        .fetch_all(&state.store.pool)
        .await?;
    page(
        rows.iter().map(webhook_value).collect(),
        &query,
        &["id", "url"],
        "id",
    )
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct WebhookInput {
    url: String,
    events: Vec<String>,
    secret: Option<String>,
}
pub(crate) async fn create_webhook(
    AxumState(state): AxumState<Arc<State>>,
    principal: Principal,
    Json(body): Json<WebhookInput>,
) -> Result<(StatusCode, Json<Value>)> {
    principal.admin()?;
    validate_http_url(&body.url)
        .map_err(|_| Error::bad("Webhook URL requires HTTPS, or loopback HTTP"))?;
    if body.events.is_empty()
        || body.events.len() > AUDIT_TYPES.len()
        || body
            .events
            .iter()
            .any(|v| !AUDIT_TYPES.contains(&v.as_str()))
    {
        return Err(Error::bad("Invalid webhook events"));
    }
    let secret = body.secret.unwrap_or(random(32)?);
    text(&secret, 256)?;
    let id = random(16)?;
    sqlx::query("INSERT INTO webhooks (id,url,events,secret,tenant_id) VALUES (?, ?, ?, ?, ?)")
        .bind(&id)
        .bind(&body.url)
        .bind(json!(body.events).to_string())
        .bind(&secret)
        .bind(&principal.tenant_id)
        .execute(&state.store.pool)
        .await?;
    admin_action(&state, &principal, "webhook_created", &id).await?;
    Ok((
        StatusCode::CREATED,
        Json(json!({"id":id,"url":body.url,"events":body.events,"secret":secret})),
    ))
}
pub(crate) async fn remove_webhook(
    AxumState(state): AxumState<Arc<State>>,
    principal: Principal,
    Path(id): Path<String>,
) -> Result<StatusCode> {
    principal.admin()?;
    if sqlx::query("DELETE FROM webhooks WHERE id = ? AND tenant_id = ?")
        .bind(&id)
        .bind(&principal.tenant_id)
        .execute(&state.store.pool)
        .await?
        .rows_affected()
        == 0
    {
        return Err(Error::missing());
    }
    admin_action(&state, &principal, "webhook_deleted", &id).await?;
    Ok(StatusCode::NO_CONTENT)
}
