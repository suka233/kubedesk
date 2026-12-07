use std::{collections::HashMap, sync::Arc, time::Duration};

use argon2::{Algorithm, Argon2, Params, Version};
use axum::{
    Extension, Json,
    extract::{FromRequestParts, Request, State as AxumState},
    http::{HeaderMap, StatusCode, header, request::Parts},
    middleware::Next,
    response::{IntoResponse, Response},
};
use base64::{
    Engine,
    prelude::{BASE64_STANDARD_NO_PAD, BASE64_URL_SAFE_NO_PAD},
};
use ring::{hmac, signature};
use rustls_platform_verifier::BuilderVerifierExt;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use sqlx::{Row, SqliteConnection, sqlite::SqliteRow};
use subtle::ConstantTimeEq;
use tokio::sync::{Mutex, Semaphore};
use zeroize::Zeroizing;

use super::{Error, Result, hash, now, optional_stamp, random, stamp, text};
use crate::{State, client_address::ClientAddress, config::TrustedIssuer, db::DEFAULT_TENANT};

mod captcha;
mod login;
mod login_link;
mod login_log;
mod qr;
pub(crate) use captcha::get_captcha;
pub(crate) use login::{expire_login_state, login, unlock_login};
pub use login_link::create_admin_login_link;
pub(crate) use login_link::login_link;
use login_log::{LoginLog, LoginSource};
pub(crate) use login_log::{login_history, login_logs, login_logs_export};
pub(crate) use qr::{qr_approve, qr_poll, qr_start};

pub(crate) const SCOPES: &[&str] = &[
    "devices:read",
    "devices:write",
    "sessions:create",
    "sessions:read",
    "addressbook:read",
    "addressbook:write",
    "audit:read",
    "admin",
];
const USER_SCOPES: &[&str] = &[
    "devices:read",
    "devices:write",
    "sessions:create",
    "sessions:read",
    "addressbook:read",
    "addressbook:write",
];
const AUDIENCE: &str = "kubedesk-api";
const ACCOUNT_ACCESS_SECONDS: i64 = 900;
const ADMIN_QR_ACCESS_SECONDS: i64 = 1800;
const TOTP_SETUP_UNTRUSTED: &str = "two_step_setup_untrusted";

pub(crate) struct Runtime {
    pub client: reqwest::Client,
    pub passwords: Arc<Semaphore>,
    dummy_hash: String,
    login_locks: login::LoginLocks,
    attempts: Mutex<HashMap<String, (i64, u32)>>,
    jwks: Mutex<HashMap<String, CachedKeys>>,
}
struct CachedKeys {
    until: i64,
    fetched_at: i64,
    keys: Value,
}

impl Runtime {
    pub async fn limit_claim(&self, id: &str) -> Result<()> {
        self.limit(&format!("claim:{id}"), 10).await
    }
    pub async fn new() -> anyhow::Result<Self> {
        let tls = rustls::ClientConfig::builder_with_provider(Arc::new(
            rustls::crypto::ring::default_provider(),
        ))
        .with_safe_default_protocol_versions()?
        .with_platform_verifier()?
        .with_no_client_auth();
        let client = reqwest::Client::builder()
            .use_preconfigured_tls(tls)
            .timeout(Duration::from_secs(5))
            .redirect(reqwest::redirect::Policy::none())
            .build()?;
        let dummy_hash = password_hash(random(32)?).await?;
        Ok(Self {
            client,
            passwords: Arc::new(Semaphore::new(4)),
            dummy_hash,
            login_locks: login::LoginLocks::new(),
            attempts: Mutex::new(HashMap::new()),
            jwks: Mutex::new(HashMap::new()),
        })
    }
    async fn limit(&self, key: &str, maximum: u32) -> Result<()> {
        let mut attempts = self.attempts.lock().await;
        attempts.retain(|_, (since, _)| now() - *since < 60_000);
        if attempts.len() >= 16_384 && !attempts.contains_key(key) {
            return Err(Error::new(
                StatusCode::TOO_MANY_REQUESTS,
                "rate_limited",
                "Try again later",
            ));
        }
        let entry = attempts.entry(key.into()).or_insert((now(), 0));
        if entry.1 >= maximum {
            return Err(Error::new(
                StatusCode::TOO_MANY_REQUESTS,
                "rate_limited",
                "Try again in a minute",
            ));
        }
        entry.1 += 1;
        Ok(())
    }
}

/// Creates an administrator in the local database without starting listeners.
pub async fn create_admin(
    config: &crate::Config,
    username: String,
    password: String,
) -> anyhow::Result<()> {
    crate::create_data_dir(&config.data_dir)?;
    let store = crate::db::Store::open(&config.data_dir).await?;
    let result = insert_user(
        &store.pool,
        DEFAULT_TENANT,
        &username,
        password,
        "admin",
        &username,
    )
    .await;
    store.close().await;
    result?;
    Ok(())
}

/// Grants a default-tenant administrator 30 minutes to start two-step setup.
pub async fn allow_two_step_setup(config: &crate::Config, username: &str) -> anyhow::Result<()> {
    crate::create_data_dir(&config.data_dir)?;
    let store = crate::db::Store::open(&config.data_dir).await?;
    let mut tx = store.pool.begin_with("BEGIN IMMEDIATE").await?;
    let user_id: String = sqlx::query_scalar(
        "UPDATE users SET totp_setup_allowed_until = ?
         WHERE tenant_id = ? AND username = ? AND role = 'admin' RETURNING id",
    )
    .bind(now() + 30 * 60_000)
    .bind(DEFAULT_TENANT)
    .bind(username)
    .fetch_optional(&mut *tx)
    .await?
    .ok_or_else(|| anyhow::anyhow!("No administrator with that username in the default tenant"))?;
    let log = LoginLog {
        tenant_id: DEFAULT_TENANT,
        username: Some(username),
        user_id: Some(&user_id),
        source: LoginSource {
            ip: None,
            user_agent: None,
        },
    };
    log.record(&mut tx, "operator", "two_step_setup_allowed", None)
        .await?;
    tx.commit().await?;
    store.close().await;
    Ok(())
}

pub(crate) async fn bootstrap(store: &crate::db::Store) -> anyhow::Result<()> {
    let Some(value) = std::env::var_os("KD_BOOTSTRAP_ADMIN") else {
        return Ok(());
    };
    if value.is_empty() {
        return Ok(());
    }
    let count: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM users WHERE tenant_id = ?")
        .bind(DEFAULT_TENANT)
        .fetch_one(&store.pool)
        .await?;
    if count != 0 {
        return Ok(());
    }
    let value = Zeroizing::new(
        value
            .into_string()
            .map_err(|_| anyhow::anyhow!("bootstrap value must be UTF-8"))?,
    );
    let (username, password) = value
        .split_once(':')
        .ok_or_else(|| anyhow::anyhow!("bootstrap value must be username:password"))?;
    let password = password_hash(password.to_owned()).await?;
    text(username, 64)?;
    // The conditional insert prevents two processes from bootstrapping separate accounts.
    sqlx::query(
        "INSERT INTO users (id, username, password_hash, display_name, role, created_at, tenant_id)
         SELECT ?1, ?2, ?3, ?2, 'admin', ?4, ?5
         WHERE NOT EXISTS (SELECT 1 FROM users WHERE tenant_id = ?5)",
    )
    .bind(random(16)?)
    .bind(username)
    .bind(password)
    .bind(now())
    .bind(DEFAULT_TENANT)
    .execute(&store.pool)
    .await?;
    Ok(())
}

pub(crate) async fn password_hash(password: String) -> anyhow::Result<String> {
    anyhow::ensure!(
        (8..=1024).contains(&password.len()),
        "password must contain 8 to 1024 bytes"
    );
    tokio::task::spawn_blocking(move || {
        let password = Zeroizing::new(password);
        let mut salt = [0; 16];
        getrandom::getrandom(&mut salt)
            .map_err(|_| anyhow::anyhow!("random source unavailable"))?;
        let output = derive(password.as_bytes(), &salt)?;
        Ok(format!(
            "$argon2id$v=19$m=19456,t=2,p=1${}${}",
            BASE64_STANDARD_NO_PAD.encode(salt),
            BASE64_STANDARD_NO_PAD.encode(output.as_ref())
        ))
    })
    .await?
}

fn derive(password: &[u8], salt: &[u8]) -> anyhow::Result<Zeroizing<[u8; 32]>> {
    let params = Params::new(19456, 2, 1, Some(32))
        .map_err(|_| anyhow::anyhow!("invalid password parameters"))?;
    let mut blocks = Zeroizing::new(vec![argon2::Block::default(); params.block_count()]);
    let mut output = Zeroizing::new([0; 32]);
    Argon2::new(Algorithm::Argon2id, Version::V0x13, params)
        .hash_password_into_with_memory(password, salt, output.as_mut(), &mut blocks)
        .map_err(|_| anyhow::anyhow!("password hashing failed"))?;
    Ok(output)
}

async fn verify_password(
    password: Zeroizing<String>,
    encoded: String,
    passwords: &Arc<Semaphore>,
) -> anyhow::Result<bool> {
    let permit = passwords
        .clone()
        .acquire_owned()
        .await
        .expect("semaphore open");
    tokio::task::spawn_blocking(move || {
        let _permit = permit;
        let Some(rest) = encoded.strip_prefix("$argon2id$v=19$m=19456,t=2,p=1$") else {
            return Ok(false);
        };
        let Some((salt, expected)) = rest.split_once('$') else {
            return Ok(false);
        };
        let (Ok(salt), Ok(expected)) = (
            BASE64_STANDARD_NO_PAD.decode(salt),
            BASE64_STANDARD_NO_PAD.decode(expected),
        ) else {
            return Ok(false);
        };
        if salt.len() != 16 || expected.len() != 32 {
            return Ok(false);
        }
        let actual = derive(password.as_bytes(), &salt)?;
        Ok(bool::from(actual.as_ref().ct_eq(&expected)))
    })
    .await?
}

pub(crate) async fn insert_user(
    pool: &sqlx::SqlitePool,
    tenant_id: &str,
    username: &str,
    password: String,
    role: &str,
    display_name: &str,
) -> Result<Value> {
    text(username, 64)?;
    if username.trim() != username || !matches!(role, "admin" | "user") {
        return Err(Error::bad("Invalid username or role"));
    }
    if display_name.len() > 128 {
        return Err(Error::bad("Display name too long"));
    }
    if !(8..=1024).contains(&password.len()) {
        return Err(Error::bad("Password must contain 8 to 1024 bytes"));
    }
    let password = password_hash(password).await?;
    let id = random(16)?;
    let row = sqlx::query(
        "INSERT INTO users (id, username, password_hash, display_name, role, created_at, tenant_id)
         VALUES (?, ?, ?, ?, ?, ?, ?) RETURNING *",
    )
    .bind(&id)
    .bind(username)
    .bind(password)
    .bind(display_name)
    .bind(role)
    .bind(now())
    .bind(tenant_id)
    .fetch_one(pool)
    .await?;
    Ok(user_value(&row))
}

pub(crate) async fn user_row(
    pool: &sqlx::SqlitePool,
    tenant_id: &str,
    id: &str,
) -> Result<SqliteRow> {
    sqlx::query("SELECT * FROM users WHERE tenant_id = ? AND id = ?")
        .bind(tenant_id)
        .bind(id)
        .fetch_optional(pool)
        .await?
        .ok_or_else(Error::missing)
}
pub(crate) fn user_value(row: &SqliteRow) -> Value {
    json!({"id":row.get::<String,_>("id"),"username":row.get::<String,_>("username"),"display_name":row.get::<String,_>("display_name"),"role":row.get::<String,_>("role"),"disabled":row.get::<i64,_>("disabled")!=0,"totp_enabled":row.get::<Option<String>,_>("totp_secret").is_some(),"created_at":stamp(row.get("created_at")),"last_login_at":optional_stamp(row.get("last_login_at"))})
}

#[derive(Clone)]
pub(crate) struct Principal {
    pub tenant_id: String,
    pub user_id: String,
    pub scopes: Vec<String>,
    pub device_ids: Option<Vec<String>>,
    pub agent_id: Option<String>,
    pub user: Value,
    pub client: ClientAddress,
    session: Option<AccountSession>,
}
impl Principal {
    pub fn is_admin(&self) -> bool {
        self.scopes.iter().any(|s| s == "admin")
    }
    pub fn has_admin_role(&self) -> bool {
        !self
            .session
            .is_some_and(|s| s.kind == SessionKind::UserOnly)
            && (self.user["role"] == "admin" || self.is_admin())
    }
    pub fn require(&self, scope: &str) -> Result<()> {
        if self.is_admin() || self.scopes.iter().any(|s| s == scope) {
            Ok(())
        } else {
            Err(Error::forbidden())
        }
    }
    pub fn admin(&self) -> Result<()> {
        if !self.client.admin_network && !self.session.is_some_and(|s| s.kind.allows_public_admin())
        {
            return Err(Error::route_not_found());
        }
        if self.device_ids.as_ref().is_some_and(|ids| !ids.is_empty()) {
            return Err(Error::forbidden());
        }
        self.require("admin")
    }
    pub fn device(&self, id: &str, owner: Option<&str>) -> Result<()> {
        if self
            .device_ids
            .as_ref()
            .is_some_and(|ids| !ids.is_empty() && !ids.iter().any(|v| v == id))
        {
            return Err(Error::missing());
        }
        if !self.has_admin_role() && owner != Some(&self.user_id) {
            return Err(Error::missing());
        }
        Ok(())
    }
    pub fn actor(&self) -> Value {
        let mut actor = json!({"user_id":self.user_id});
        if let Some(id) = &self.agent_id {
            actor["agent_token_id"] = json!(id);
        }
        actor
    }
    fn account(&self) -> Result<AccountSession> {
        self.session.ok_or_else(Error::forbidden)
    }

    fn qr_approver(&self) -> Result<AccountSession> {
        let session = self.account()?;
        if session.kind == SessionKind::AdminQr {
            return Err(Error::forbidden());
        }
        Ok(session)
    }
}

impl FromRequestParts<Arc<State>> for Principal {
    type Rejection = Error;
    async fn from_request_parts(parts: &mut Parts, state: &Arc<State>) -> Result<Self> {
        if let Some(principal) = parts.extensions.get::<Self>() {
            return Ok(principal.clone());
        }
        let client = parts.extensions.get().copied().unwrap_or_default();
        let principal =
            authenticate(state, bearer(&parts.headers)?, client, &parts.headers).await?;
        if principal.agent_id.is_some() {
            state
                .audit(
                    &principal.tenant_id,
                    "agent_action",
                    principal.actor(),
                    None,
                    json!({"method":parts.method.as_str(),"path":parts.uri.path(),"stage":"requested","ip":client.ip}),
                )
                .await?;
        }
        Ok(principal)
    }
}

pub(crate) fn bearer(headers: &HeaderMap) -> Result<&str> {
    headers
        .get(header::AUTHORIZATION)
        .and_then(|value| value.to_str().ok())
        .and_then(|value| value.strip_prefix("Bearer "))
        .filter(|value| value.len() <= 16_384)
        .ok_or_else(Error::unauthorized)
}

pub(crate) async fn admin_gate(
    AxumState(state): AxumState<Arc<State>>,
    Extension(client): Extension<ClientAddress>,
    request: Request,
    next: Next,
) -> Response {
    gate(&state, client, request, next, false).await
}

pub(crate) async fn login_unlock_gate(
    AxumState(state): AxumState<Arc<State>>,
    Extension(client): Extension<ClientAddress>,
    request: Request,
    next: Next,
) -> Response {
    gate(&state, client, request, next, true).await
}

async fn gate(
    state: &State,
    client: ClientAddress,
    mut request: Request,
    next: Next,
    link_only: bool,
) -> Response {
    if !client.admin_network {
        let principal = match public_admin(state, request.headers(), client, link_only).await {
            Ok(principal) => principal,
            Err(error) => return error.into_response(),
        };
        request.extensions_mut().insert(principal);
    }
    next.run(request).await
}

async fn public_admin(
    state: &State,
    headers: &HeaderMap,
    client: ClientAddress,
    link_only: bool,
) -> Result<Principal> {
    let hidden = |_| Error::route_not_found();
    let jwt = bearer(headers).and_then(Jwt::parse).map_err(hidden)?;
    let kind = jwt.claims.session_kind().map_err(hidden)?;
    if !kind.allows_public_admin() || (link_only && kind != SessionKind::AdminLink) {
        return Err(Error::route_not_found());
    }
    verify_local_jwt(state, &jwt).map_err(hidden)?;
    let result = async {
        jwt.validate()?;
        let principal = local_principal(state, jwt.claims, kind, client).await?;
        principal.admin()?;
        Ok(principal)
    }
    .await;
    // A signed link session reports expiry as 401 so its client can refresh and retry.
    if kind == SessionKind::AdminQr {
        result.map_err(hidden)
    } else {
        result
    }
}

#[derive(Clone, Copy, Default, PartialEq, Eq, Deserialize, Serialize)]
#[serde(rename_all = "snake_case")]
enum SessionKind {
    #[default]
    #[serde(skip)]
    LegacyAccount,
    Account,
    UserOnly,
    AdminQr,
    AdminLink,
}

impl SessionKind {
    fn allows_public_admin(self) -> bool {
        matches!(self, Self::AdminQr | Self::AdminLink)
    }
}

#[derive(Clone, Copy)]
struct AccountSession {
    kind: SessionKind,
    auth_version: i64,
}

impl AccountSession {
    fn admin_trusted(self) -> bool {
        matches!(self.kind, SessionKind::Account | SessionKind::AdminLink)
    }
}

#[derive(Deserialize, Serialize)]
struct Claims {
    iss: String,
    sub: String,
    aud: Value,
    exp: i64,
    #[serde(default)]
    nbf: Option<i64>,
    #[serde(default)]
    scope: String,
    #[serde(default)]
    ver: i64,
    #[serde(default)]
    tenant_id: Option<Value>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    kd_session: Option<Value>,
}

impl Claims {
    fn session_kind(&self) -> Result<SessionKind> {
        self.kd_session
            .as_ref()
            .map(|kind| SessionKind::deserialize(kind).map_err(|_| Error::unauthorized()))
            .transpose()
            .map(Option::unwrap_or_default)
    }
}

struct Jwt<'a> {
    header: Value,
    claims: Claims,
    message: &'a str,
    signature: Vec<u8>,
}

impl<'a> Jwt<'a> {
    fn decode(token: &'a str) -> Result<Self> {
        let jwt = Self::parse(token)?;
        jwt.validate()?;
        Ok(jwt)
    }

    fn parse(token: &'a str) -> Result<Self> {
        let (message, signature) = token.rsplit_once('.').ok_or_else(Error::unauthorized)?;
        let (header, claims) = message.split_once('.').ok_or_else(Error::unauthorized)?;
        let decode = |part: &str| {
            BASE64_URL_SAFE_NO_PAD
                .decode(part)
                .map_err(|_| Error::unauthorized())
        };
        let header: Value =
            serde_json::from_slice(&decode(header)?).map_err(|_| Error::unauthorized())?;
        let claims: Claims =
            serde_json::from_slice(&decode(claims)?).map_err(|_| Error::unauthorized())?;
        Ok(Self {
            header,
            claims,
            message,
            signature: decode(signature)?,
        })
    }

    fn validate(&self) -> Result<()> {
        let seconds = now() / 1000;
        if self.claims.sub.is_empty()
            || self.claims.sub.len() > 512
            || self.claims.exp <= seconds
            || self.claims.nbf.is_some_and(|t| t > seconds)
            || self.header.get("crit").is_some()
        {
            return Err(Error::unauthorized());
        }
        Ok(())
    }
}

fn issuer(state: &State) -> String {
    format!(
        "urn:kubedesk:{}",
        BASE64_URL_SAFE_NO_PAD.encode(state.identity.public_identity().as_bytes())
    )
}
fn account_scopes(role: &str, kind: SessionKind) -> &'static [&'static str] {
    if role == "admin" && kind != SessionKind::UserOnly {
        SCOPES
    } else {
        USER_SCOPES
    }
}

fn sign(state: &State, row: &SqliteRow, kind: SessionKind, expires_at: i64) -> String {
    let header = BASE64_URL_SAFE_NO_PAD.encode(br#"{"alg":"EdDSA","typ":"JWT"}"#);
    let payload = Claims {
        iss: issuer(state),
        sub: row.get("id"),
        aud: json!(AUDIENCE),
        exp: expires_at,
        nbf: None,
        scope: account_scopes(row.get("role"), kind).join(" "),
        ver: row.get("auth_version"),
        tenant_id: Some(json!(row.get::<&str, _>("tenant_id"))),
        kd_session: Some(json!(kind)),
    };
    let body = format!(
        "{header}.{}",
        BASE64_URL_SAFE_NO_PAD.encode(serde_json::to_vec(&payload).expect("JWT fields"))
    );
    let key = signature::Ed25519KeyPair::from_seed_unchecked(state.identity.to_seed().as_ref())
        .expect("valid identity seed");
    format!(
        "{body}.{}",
        BASE64_URL_SAFE_NO_PAD.encode(key.sign(body.as_bytes()).as_ref())
    )
}

async fn authenticate_local(
    state: &State,
    jwt: Jwt<'_>,
    client: ClientAddress,
) -> Result<Principal> {
    verify_local_jwt(state, &jwt)?;
    let kind = jwt.claims.session_kind()?;
    local_principal(state, jwt.claims, kind, client).await
}

fn verify_local_jwt(state: &State, jwt: &Jwt<'_>) -> Result<()> {
    if jwt.claims.iss != issuer(state)
        || jwt.header["alg"] != "EdDSA"
        || !audience(&jwt.claims.aud, AUDIENCE)
    {
        return Err(Error::unauthorized());
    }
    signature::UnparsedPublicKey::new(
        &signature::ED25519,
        state.identity.public_identity().as_bytes(),
    )
    .verify(jwt.message.as_bytes(), &jwt.signature)
    .map_err(|_| Error::unauthorized())
}

async fn local_principal(
    state: &State,
    claims: Claims,
    kind: SessionKind,
    client: ClientAddress,
) -> Result<Principal> {
    let tenant_id = match &claims.tenant_id {
        Some(tenant) => tenant.as_str().ok_or_else(Error::unauthorized)?,
        None => DEFAULT_TENANT,
    };
    let row = user_row(&state.store.pool, tenant_id, &claims.sub)
        .await
        .map_err(|_| Error::unauthorized())?;
    if row.get::<i64, _>("disabled") != 0 || row.get::<i64, _>("auth_version") != claims.ver {
        return Err(Error::unauthorized());
    }
    let role: &str = row.get("role");
    if kind.allows_public_admin() && role != "admin" {
        return Err(Error::unauthorized());
    }
    Ok(Principal {
        tenant_id: tenant_id.into(),
        user_id: claims.sub,
        scopes: account_scopes(role, kind)
            .iter()
            .map(|&s| s.into())
            .collect(),
        device_ids: None,
        agent_id: None,
        user: user_value(&row),
        client,
        session: Some(AccountSession {
            kind,
            auth_version: claims.ver,
        }),
    })
}

async fn authenticate(
    state: &State,
    token: &str,
    client: ClientAddress,
    headers: &HeaderMap,
) -> Result<Principal> {
    if !token.contains('.') {
        let row = sqlx::query(
            "SELECT a.* FROM agent_tokens a
             JOIN users u ON u.id = a.user_id AND u.tenant_id = a.tenant_id
             WHERE a.token_hash = ? AND u.disabled = 0",
        )
        .bind(hash(token))
        .fetch_optional(&state.store.pool)
        .await?
        .ok_or_else(Error::unauthorized)?;
        if row
            .get::<Option<i64>, _>("expires_at")
            .is_some_and(|t| t <= now())
        {
            return Err(Error::unauthorized());
        }
        let id: String = row.get("user_id");
        let tenant_id: String = row.get("tenant_id");
        let user = user_row(&state.store.pool, &tenant_id, &id).await?;
        let mut granted: Vec<String> =
            serde_json::from_str(row.get("scopes")).expect("stored scopes");
        if user.get::<&str, _>("role") != "admin" {
            granted.retain(|s| USER_SCOPES.contains(&s.as_str()));
        }
        sqlx::query("UPDATE agent_tokens SET last_used_at = ? WHERE id = ? AND tenant_id = ?")
            .bind(now())
            .bind(row.get::<&str, _>("id"))
            .bind(&tenant_id)
            .execute(&state.store.pool)
            .await?;
        return Ok(Principal {
            tenant_id,
            user_id: id,
            scopes: granted,
            device_ids: Some(serde_json::from_str(row.get("device_ids")).expect("stored devices")),
            agent_id: Some(row.get("id")),
            user: user_value(&user),
            client,
            session: None,
        });
    }
    let jwt = Jwt::parse(token)?;
    if jwt.claims.iss == issuer(state) {
        jwt.validate()?;
        return authenticate_local(state, jwt, client).await;
    }
    let submitted = jwt.claims.sub.clone();
    let source = LoginSource::new(client, headers);
    let result = authenticate_external(state, jwt, client).await;
    match &result {
        Ok(principal) => {
            let log = LoginLog {
                tenant_id: &principal.tenant_id,
                username: principal.user["username"].as_str(),
                user_id: Some(&principal.user_id),
                source,
            };
            log.external_success(&state.store.pool, &hash(token))
                .await?;
        }
        Err(error) if error.status == StatusCode::UNAUTHORIZED => {
            let log = LoginLog {
                tenant_id: DEFAULT_TENANT,
                username: Some(&submitted),
                user_id: None,
                source,
            };
            log.record(
                &mut *state.store.pool.acquire().await?,
                "external",
                "failure",
                Some("invalid_external_token"),
            )
            .await?;
        }
        Err(_) => {}
    }
    result
}

async fn authenticate_external(
    state: &State,
    jwt: Jwt<'_>,
    client: ClientAddress,
) -> Result<Principal> {
    jwt.validate()?;
    let Jwt {
        header,
        claims,
        message,
        signature,
    } = jwt;
    let trusted = state
        .server_settings
        .read()
        .await
        .trusted_issuers
        .iter()
        .find(|i| i.issuer == claims.iss)
        .cloned()
        .ok_or_else(Error::unauthorized)?;
    if !audience(&claims.aud, &trusted.audience) {
        return Err(Error::unauthorized());
    }
    verify_external(state, &trusted, &header, message.as_bytes(), &signature).await?;
    let tenant_id = tenant_for_issuer(&trusted);
    let granted: Vec<String> = claims
        .scope
        .split_whitespace()
        .filter(|s| SCOPES.contains(s))
        .map(str::to_owned)
        .collect();
    let existing = sqlx::query("SELECT * FROM users WHERE id = ? AND tenant_id = ?")
        .bind(&claims.sub)
        .bind(tenant_id)
        .fetch_optional(&state.store.pool)
        .await?;
    let (id, user) = if let Some(row) = existing {
        if row.get::<i64, _>("disabled") != 0 {
            return Err(Error::unauthorized());
        }
        (claims.sub, user_value(&row))
    } else {
        let id = format!("external:{}:{}", hash(&claims.iss), claims.sub);
        (
            id.clone(),
            json!({"id":id,"username":claims.sub,"display_name":claims.sub,"role":if granted.iter().any(|s|s=="admin"){"admin"}else{"user"},"disabled":false,"totp_enabled":false,"created_at":stamp(now()),"last_login_at":null}),
        )
    };
    Ok(Principal {
        tenant_id: tenant_id.into(),
        user_id: id,
        scopes: granted,
        device_ids: None,
        agent_id: None,
        user,
        client,
        session: None,
    })
}

fn tenant_for_issuer(_issuer: &TrustedIssuer) -> &'static str {
    DEFAULT_TENANT
}

fn audience(value: &Value, expected: &str) -> bool {
    value.as_str() == Some(expected)
        || value
            .as_array()
            .is_some_and(|values| values.iter().any(|v| v.as_str() == Some(expected)))
}

async fn verify_external(
    state: &State,
    trusted: &TrustedIssuer,
    header: &Value,
    message: &[u8],
    sig: &[u8],
) -> Result<()> {
    let algorithm = header["alg"].as_str().ok_or_else(Error::unauthorized)?;
    if !matches!(algorithm, "EdDSA" | "RS256" | "ES256") {
        return Err(Error::unauthorized());
    }
    let kid = header["kid"].as_str().ok_or_else(Error::unauthorized)?;
    let mut cache = state.auth.jwks.lock().await;
    let cache_key = format!("{}\n{}", trusted.issuer, trusted.jwks_url);
    let cached = cache.get(&cache_key);
    let has_key = cached.is_some_and(|c| {
        c.keys["keys"]
            .as_array()
            .is_some_and(|keys| keys.iter().any(|key| key["kid"].as_str() == Some(kid)))
    });
    // Unknown key IDs may trigger one refresh every 30 seconds, preventing fetch storms.
    let fetch =
        cached.is_none_or(|c| c.until <= now() || (!has_key && now() - c.fetched_at >= 30_000));
    if fetch {
        let mut response = state
            .auth
            .client
            .get(&trusted.jwks_url)
            .send()
            .await
            .map_err(|_| Error::unauthorized())?
            .error_for_status()
            .map_err(|_| Error::unauthorized())?;
        let mut body = Vec::new();
        while let Some(chunk) = response.chunk().await.map_err(|_| Error::unauthorized())? {
            if body.len() + chunk.len() > 256 * 1024 {
                return Err(Error::unauthorized());
            }
            body.extend_from_slice(&chunk);
        }
        let keys: Value = serde_json::from_slice(&body).map_err(|_| Error::unauthorized())?;
        if keys["keys"].as_array().is_none_or(|k| k.len() > 128) {
            return Err(Error::unauthorized());
        }
        cache.insert(
            cache_key.clone(),
            CachedKeys {
                until: now() + 300_000,
                fetched_at: now(),
                keys,
            },
        );
    }
    let keys = &cache.get(&cache_key).ok_or_else(Error::unauthorized)?.keys;
    let matching: Vec<_> = keys["keys"]
        .as_array()
        .ok_or_else(Error::unauthorized)?
        .iter()
        .filter(|k| k["kid"].as_str() == Some(kid))
        .collect();
    if matching.len() != 1 {
        return Err(Error::unauthorized());
    }
    let key = matching[0];
    if key.get("use").is_some_and(|v| v != "sig")
        || key.get("alg").is_some_and(|v| v != algorithm)
        || key.get("key_ops").is_some_and(|v| {
            !v.as_array()
                .is_some_and(|v| v.iter().any(|s| s == "verify"))
        })
    {
        return Err(Error::unauthorized());
    }
    let decode = |name: &str| {
        key[name]
            .as_str()
            .and_then(|s| BASE64_URL_SAFE_NO_PAD.decode(s).ok())
            .ok_or_else(Error::unauthorized)
    };
    let verified = match algorithm {
        "EdDSA" if key["kty"] == "OKP" && key["crv"] == "Ed25519" => {
            signature::UnparsedPublicKey::new(&signature::ED25519, decode("x")?)
                .verify(message, sig)
        }
        "RS256" if key["kty"] == "RSA" => signature::RsaPublicKeyComponents {
            n: decode("n")?,
            e: decode("e")?,
        }
        .verify(&signature::RSA_PKCS1_2048_8192_SHA256, message, sig),
        "ES256" if key["kty"] == "EC" && key["crv"] == "P-256" => {
            let x = decode("x")?;
            let y = decode("y")?;
            if x.len() != 32 || y.len() != 32 {
                return Err(Error::unauthorized());
            }
            let mut point = vec![4];
            point.extend(x);
            point.extend(y);
            signature::UnparsedPublicKey::new(&signature::ECDSA_P256_SHA256_FIXED, point)
                .verify(message, sig)
        }
        _ => return Err(Error::unauthorized()),
    };
    verified.map_err(|_| Error::unauthorized())
}

fn requested_tenant(tenant_id: Option<&str>) -> Option<&str> {
    let id = tenant_id.unwrap_or(DEFAULT_TENANT);
    (!id.trim().is_empty() && id.len() <= 128).then_some(id)
}

fn invalid_credentials() -> Error {
    Error::new(
        StatusCode::UNAUTHORIZED,
        "invalid_credentials",
        "Invalid username, password or verification code",
    )
}

async fn issue(
    state: &State,
    conn: &mut SqliteConnection,
    row: &SqliteRow,
    kind: SessionKind,
) -> Result<Value> {
    let refresh = random(32)?;
    let timestamp = now();
    sqlx::query(
        "INSERT INTO refresh_tokens (token_hash, user_id, expires_at, created_at, tenant_id, user_only, admin_link)
         VALUES (?, ?, ?, ?, ?, ?, ?)",
    )
    .bind(hash(&refresh))
    .bind(row.get::<&str, _>("id"))
    .bind(timestamp + 30 * 24 * 3600 * 1000)
    .bind(timestamp)
    .bind(row.get::<&str, _>("tenant_id"))
    .bind(kind == SessionKind::UserOnly)
    .bind(kind == SessionKind::AdminLink)
    .execute(conn)
    .await?;
    let access = sign(state, row, kind, timestamp / 1000 + ACCOUNT_ACCESS_SECONDS);
    Ok(json!({"access_token":access,"refresh_token":refresh,"expires_in":ACCOUNT_ACCESS_SECONDS}))
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct Refresh {
    refresh_token: String,
}
pub(crate) async fn refresh(
    AxumState(state): AxumState<Arc<State>>,
    Extension(client): Extension<ClientAddress>,
    headers: HeaderMap,
    Json(body): Json<Refresh>,
) -> Result<Json<Value>> {
    let token_hash = (body.refresh_token.len() <= 128).then(|| hash(&body.refresh_token));
    let source = LoginSource::new(client, &headers);
    let mut tx = state.store.pool.begin_with("BEGIN IMMEDIATE").await?;
    let row = sqlx::query(
        "SELECT u.*, r.user_only, r.admin_link FROM refresh_tokens r
         JOIN users u ON u.id = r.user_id AND u.tenant_id = r.tenant_id
         WHERE r.token_hash = ? AND r.expires_at > ? AND u.disabled = 0
           AND (r.admin_link = 0 OR u.role = 'admin')",
    )
    .bind(&token_hash)
    .bind(now())
    .fetch_optional(&mut *tx)
    .await?;
    let Some(row) = row else {
        let log = LoginLog {
            tenant_id: DEFAULT_TENANT,
            username: None,
            user_id: None,
            source,
        };
        log.record(&mut tx, "refresh", "failure", Some("invalid_refresh_token"))
            .await?;
        tx.commit().await?;
        return Err(Error::unauthorized());
    };
    sqlx::query("DELETE FROM refresh_tokens WHERE token_hash = ? AND tenant_id = ?")
        .bind(token_hash)
        .bind(row.get::<&str, _>("tenant_id"))
        .execute(&mut *tx)
        .await?;
    let kind = if row.get::<bool, _>("user_only") {
        SessionKind::UserOnly
    } else if row.get::<bool, _>("admin_link") {
        SessionKind::AdminLink
    } else {
        SessionKind::Account
    };
    let response = issue(&state, &mut tx, &row, kind).await?;
    let log = LoginLog {
        tenant_id: row.get("tenant_id"),
        username: Some(row.get("username")),
        user_id: Some(row.get("id")),
        source,
    };
    log.record(&mut tx, "refresh", "success", None).await?;
    tx.commit().await?;
    Ok(Json(response))
}
pub(crate) async fn logout(
    AxumState(state): AxumState<Arc<State>>,
    principal: Principal,
    Json(body): Json<Refresh>,
) -> Result<StatusCode> {
    principal.account()?;
    sqlx::query(
        "DELETE FROM refresh_tokens WHERE token_hash = ? AND user_id = ? AND tenant_id = ?",
    )
    .bind(hash(&body.refresh_token))
    .bind(&principal.user_id)
    .bind(&principal.tenant_id)
    .execute(&state.store.pool)
    .await?;
    Ok(StatusCode::NO_CONTENT)
}
pub(crate) async fn me(mut principal: Principal) -> Json<Value> {
    let admin_trusted = principal.session.is_some_and(AccountSession::admin_trusted);
    principal.user["admin_trusted"] = json!(admin_trusted);
    if principal
        .session
        .is_some_and(|s| s.kind == SessionKind::AdminLink)
    {
        principal.user["admin_login_link"] = json!(true);
    }
    Json(principal.user)
}
pub(crate) async fn admin_login_mode(Extension(client): Extension<ClientAddress>) -> Json<Value> {
    let mode = if client.admin_network {
        "password"
    } else {
        "qr"
    };
    Json(json!({"mode":mode}))
}
pub(crate) async fn setup_status(AxumState(state): AxumState<Arc<State>>) -> Result<Json<Value>> {
    let count: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM users WHERE tenant_id = ?")
        .bind(DEFAULT_TENANT)
        .fetch_one(&state.store.pool)
        .await?;
    Ok(Json(json!({"needs_admin":count==0})))
}

fn base32(bytes: &[u8]) -> String {
    let mut result = String::new();
    let mut buffer = 0u32;
    let mut bits = 0;
    for b in bytes {
        buffer = (buffer << 8) | u32::from(*b);
        bits += 8;
        while bits >= 5 {
            bits -= 5;
            result.push(
                b"ABCDEFGHIJKLMNOPQRSTUVWXYZ234567"[((buffer >> bits) & 31) as usize] as char,
            );
        }
    }
    if bits > 0 {
        result.push(
            b"ABCDEFGHIJKLMNOPQRSTUVWXYZ234567"[((buffer << (5 - bits)) & 31) as usize] as char,
        )
    }
    result
}
fn unbase32(s: &str) -> Option<Vec<u8>> {
    let mut out = Vec::new();
    let mut buffer = 0u32;
    let mut bits = 0;
    for c in s.bytes() {
        let val = b"ABCDEFGHIJKLMNOPQRSTUVWXYZ234567"
            .iter()
            .position(|v| *v == c)?;
        buffer = (buffer << 5) | val as u32;
        bits += 5;
        if bits >= 8 {
            bits -= 8;
            out.push((buffer >> bits) as u8)
        }
    }
    Some(out)
}
fn otp(secret: &[u8], step: i64, digits: u32) -> String {
    let key = hmac::Key::new(hmac::HMAC_SHA1_FOR_LEGACY_USE_ONLY, secret);
    let tag = hmac::sign(&key, &step.to_be_bytes());
    let bytes = tag.as_ref();
    let offset = (bytes[19] & 15) as usize;
    let number =
        u32::from_be_bytes(bytes[offset..offset + 4].try_into().expect("HOTP offset")) & 0x7fffffff;
    format!(
        "{:0width$}",
        number % 10u32.pow(digits),
        width = digits as usize
    )
}
fn totp_step(secret: &str, code: &str) -> Option<i64> {
    if code.len() != 6 || !code.bytes().all(|c| c.is_ascii_digit()) {
        return None;
    }
    let key = Zeroizing::new(unbase32(secret)?);
    let current = now() / 30_000;
    [current - 1, current, current + 1]
        .into_iter()
        .find(|step| bool::from(otp(&key, *step, 6).as_bytes().ct_eq(code.as_bytes())))
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct Code {
    pub code: String,
}
pub(crate) async fn totp_setup(
    AxumState(state): AxumState<Arc<State>>,
    principal: Principal,
    headers: HeaderMap,
) -> Result<Json<Value>> {
    let session = principal.account()?;
    let mut tx = state.store.pool.begin_with("BEGIN IMMEDIATE").await?;
    let (username, role, totp_enabled, allowed_until): (String, String, bool, Option<i64>) =
        sqlx::query_as(
            "SELECT username, role, totp_secret IS NOT NULL, totp_setup_allowed_until
             FROM users WHERE id = ? AND tenant_id = ? AND disabled = 0 AND auth_version = ?",
        )
        .bind(&principal.user_id)
        .bind(&principal.tenant_id)
        .bind(session.auth_version)
        .fetch_optional(&mut *tx)
        .await?
        .ok_or_else(Error::unauthorized)?;
    if totp_enabled {
        return Err(Error::conflict("Two-step verification is already enabled"));
    }
    let timestamp = now();
    if role == "admin"
        && !session.admin_trusted()
        && allowed_until.is_none_or(|until| until <= timestamp)
    {
        let log = LoginLog {
            tenant_id: &principal.tenant_id,
            username: Some(&username),
            user_id: Some(&principal.user_id),
            source: LoginSource::new(principal.client, &headers),
        };
        log.record(
            &mut tx,
            "totp",
            TOTP_SETUP_UNTRUSTED,
            Some("untrusted_session"),
        )
        .await?;
        tx.commit().await?;
        return Err(Error::new(
            StatusCode::FORBIDDEN,
            TOTP_SETUP_UNTRUSTED,
            "Sign in from the internal network to set up two-step verification, or ask the server operator to allow setup once",
        ));
    }
    let mut bytes = [0; 20];
    getrandom::getrandom(&mut bytes).map_err(|_| anyhow::anyhow!("random source unavailable"))?;
    let secret = base32(&bytes);
    sqlx::query(
        "UPDATE users SET totp_pending = ?, totp_pending_until = ?
         WHERE id = ? AND tenant_id = ?",
    )
    .bind(&secret)
    .bind(timestamp + 600_000)
    .bind(&principal.user_id)
    .bind(&principal.tenant_id)
    .execute(&mut *tx)
    .await?;
    tx.commit().await?;
    let account = if principal.tenant_id == DEFAULT_TENANT {
        username
    } else {
        format!("{}/{}", principal.tenant_id, username)
    };
    let label: String = reqwest::Url::parse_with_params(
        "https://example.com",
        [("label", format!("KubeDesk:{account}"))],
    )
    .expect("literal URL")
    .query()
    .expect("label query")
    .trim_start_matches("label=")
    .into();
    Ok(Json(
        json!({"secret":secret,"otpauth_url":format!("otpauth://totp/{label}?secret={secret}&issuer=KubeDesk&algorithm=SHA1&digits=6&period=30")}),
    ))
}
pub(crate) async fn totp_enable(
    AxumState(state): AxumState<Arc<State>>,
    principal: Principal,
    Json(body): Json<Code>,
) -> Result<StatusCode> {
    principal.account()?;
    let code = Zeroizing::new(body.code);
    state
        .auth
        .limit(&format!("totp:{}", principal.user_id), 10)
        .await?;
    let row = user_row(&state.store.pool, &principal.tenant_id, &principal.user_id).await?;
    let secret = row
        .get::<Option<String>, _>("totp_pending")
        .filter(|_| {
            row.get::<Option<i64>, _>("totp_pending_until")
                .is_some_and(|t| t > now())
        })
        .ok_or_else(|| Error::bad("Set up a new secret first"))?;
    let step = totp_step(&secret, &code).ok_or_else(invalid_credentials)?;
    let mut tx = state.store.pool.begin().await?;
    let changed = sqlx::query(
        "UPDATE users SET totp_secret = ?, totp_last_step = ?, totp_pending = NULL,
                          totp_pending_until = NULL, totp_setup_allowed_until = NULL
         WHERE id = ? AND tenant_id = ? AND totp_pending = ?
           AND totp_pending_until > ? AND totp_secret IS NULL",
    )
    .bind(&secret)
    .bind(step)
    .bind(&principal.user_id)
    .bind(&principal.tenant_id)
    .bind(&secret)
    .bind(now())
    .execute(&mut *tx)
    .await?
    .rows_affected();
    if changed != 1 {
        return Err(Error::conflict("Two-step setup changed"));
    }
    record_totp_change(&mut tx, &principal, "totp_enabled").await?;
    tx.commit().await?;
    Ok(StatusCode::NO_CONTENT)
}
pub(crate) async fn totp_disable(
    AxumState(state): AxumState<Arc<State>>,
    principal: Principal,
    Json(body): Json<Code>,
) -> Result<StatusCode> {
    principal.account()?;
    let code = Zeroizing::new(body.code);
    state
        .auth
        .limit(&format!("totp:{}", principal.user_id), 10)
        .await?;
    let row = user_row(&state.store.pool, &principal.tenant_id, &principal.user_id).await?;
    let secret = row
        .get::<Option<String>, _>("totp_secret")
        .ok_or_else(|| Error::bad("Two-step verification is not enabled"))?;
    let step = totp_step(&secret, &code).ok_or_else(invalid_credentials)?;
    let mut tx = state.store.pool.begin().await?;
    let changed = sqlx::query(
        "UPDATE users SET totp_secret = NULL, totp_pending = NULL, totp_pending_until = NULL,
                          totp_last_step = -1
         WHERE id = ? AND tenant_id = ? AND totp_secret = ? AND totp_last_step < ?",
    )
    .bind(&principal.user_id)
    .bind(&principal.tenant_id)
    .bind(&secret)
    .bind(step)
    .execute(&mut *tx)
    .await?
    .rows_affected();
    if changed != 1 {
        return Err(invalid_credentials());
    }
    record_totp_change(&mut tx, &principal, "totp_disabled").await?;
    tx.commit().await?;
    Ok(StatusCode::NO_CONTENT)
}

async fn record_totp_change(
    conn: &mut SqliteConnection,
    principal: &Principal,
    action: &str,
) -> Result<()> {
    crate::events::record_audit(
        conn,
        &principal.tenant_id,
        "admin_action",
        principal.actor(),
        None,
        json!({"action":action,"id":principal.user_id,"ip":principal.client.ip}),
    )
    .await?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn rfc_totp_vectors_and_base32() {
        let key = b"12345678901234567890";
        assert_eq!(unbase32(&base32(key)).unwrap(), key);
        for (seconds, expected) in [
            (59, "94287082"),
            (1111111109, "07081804"),
            (1111111111, "14050471"),
            (1234567890, "89005924"),
            (2000000000, "69279037"),
            (20000000000, "65353130"),
        ] {
            assert_eq!(otp(key, seconds / 30, 8), expected)
        }
    }
    #[tokio::test]
    async fn passwords_have_salted_argon2id_records() {
        let a = password_hash("password-for-test".into()).await.unwrap();
        let b = password_hash("password-for-test".into()).await.unwrap();
        let passwords = Arc::new(Semaphore::new(1));
        assert_ne!(a, b);
        assert!(
            verify_password(
                Zeroizing::new("password-for-test".into()),
                a.clone(),
                &passwords
            )
            .await
            .unwrap()
        );
        assert!(
            !verify_password(Zeroizing::new("different".into()), a, &passwords)
                .await
                .unwrap()
        );
    }
}
