use std::{
    hash::{BuildHasher, RandomState},
    net::IpAddr,
    sync::Arc,
};

use axum::{
    Extension, Json,
    extract::{Request, State as AxumState},
    http::{HeaderMap, StatusCode},
    middleware::Next,
    response::{IntoResponse, Response},
};
use serde::Deserialize;
use serde_json::{Value, json};
use sqlx::{Row, SqliteConnection, SqlitePool};
use tokio::sync::{Mutex, MutexGuard};
use zeroize::Zeroizing;

use super::{
    Principal, captcha, invalid_credentials, issue,
    login_log::{LoginLog, LoginSource},
    requested_tenant, totp_step, user_value, verify_password,
};
use crate::{
    State,
    api::{Error, Result, now, text},
    client_address::ClientAddress,
    events::record_audit,
};

const CAPTCHA_WINDOW: i64 = 15 * 60_000;
const PAIR_THRESHOLD: i64 = 5;
const IP_THRESHOLD: i64 = 30;
const LOCK_STRIPES: usize = 256;

// Serialize attempts sharing either an account or an IP without holding a SQLite
// connection while Argon2 runs. Distinct stripes can verify passwords concurrently.
pub(super) struct LoginLocks {
    hasher: RandomState,
    stripes: [Mutex<()>; LOCK_STRIPES],
}

impl LoginLocks {
    pub fn new() -> Self {
        Self {
            hasher: RandomState::new(),
            stripes: std::array::from_fn(|_| Mutex::new(())),
        }
    }

    fn account(&self, tenant_id: &str, username: &str) -> usize {
        self.hasher.hash_one((tenant_id, username)) as usize % LOCK_STRIPES
    }

    fn ip(&self, ip: &str) -> usize {
        self.hasher.hash_one(ip) as usize % LOCK_STRIPES
    }

    async fn attempt(
        &self,
        attempt: &Attempt<'_>,
    ) -> (MutexGuard<'_, ()>, Option<MutexGuard<'_, ()>>) {
        let account = self.account(attempt.log.tenant_id, attempt.username());
        let ip = self.ip(&attempt.ip);
        let first = self.stripes[account.min(ip)].lock().await;
        let second = if account != ip {
            Some(self.stripes[account.max(ip)].lock().await)
        } else {
            None
        };
        (first, second)
    }
}

struct Attempt<'a> {
    log: LoginLog<'a>,
    ip: String,
}

impl Attempt<'_> {
    fn username(&self) -> &str {
        let name = self.log.username.expect("submitted username");
        &name[..name.floor_char_boundary(128)]
    }

    async fn admit(&self, pool: &SqlitePool, id: Option<&str>, answer: Option<&str>) -> Result<()> {
        let mut tx = pool.begin_with("BEGIN IMMEDIATE").await?;
        let at = now();
        let (locked_until, captcha_at): (i64, i64) = sqlx::query_as(
            "SELECT COALESCE(MAX(locked_until), 0),
                    COALESCE(MAX(CASE WHEN scope <> 'pair' THEN third_at END), 0)
             FROM login_failures
             WHERE (scope = 'account' AND tenant_id = ?1 AND username = ?2 AND ip = '')
                OR (scope = 'pair' AND tenant_id = ?1 AND username = ?2 AND ip = ?3)
                OR (scope = 'ip' AND tenant_id = '' AND username = '' AND ip = ?3)",
        )
        .bind(self.log.tenant_id)
        .bind(self.username())
        .bind(&self.ip)
        .fetch_one(&mut *tx)
        .await?;
        let decision = if locked_until > at {
            self.log
                .record(&mut tx, "password", "login_locked", Some("cooldown"))
                .await?;
            Err(locked(locked_until - at))
        } else if let Some((id, answer)) = id.zip(answer) {
            if captcha::consume(&mut tx, &self.ip, id, answer, at).await? {
                Ok(())
            } else {
                Err(self.fail(&mut tx, Failure::Captcha).await?)
            }
        } else if captcha_at > at - CAPTCHA_WINDOW {
            self.log
                .record(
                    &mut tx,
                    "password",
                    "captcha_required",
                    Some("captcha_missing"),
                )
                .await?;
            Err(captcha_required(false))
        } else {
            Ok(())
        };
        tx.commit().await?;
        decision
    }

    async fn count_failure(&self, conn: &mut SqliteConnection) -> Result<i64> {
        let at = now();
        let rows: Vec<(String, i64)> = sqlx::query_as(
            "INSERT INTO login_failures (scope, tenant_id, username, ip, failures, latest_at)
             VALUES ('account', ?1, ?2, '', 1, ?4), ('pair', ?1, ?2, ?3, 1, ?4), ('ip', '', '', ?3, 1, ?4)
             ON CONFLICT(scope, tenant_id, username, ip) DO UPDATE SET
                 failures = CASE WHEN scope = 'ip' AND MAX(latest_at, locked_until) <= ?5
                                 THEN 1 ELSE failures + 1 END,
                 third_at = second_at, second_at = latest_at, latest_at = excluded.latest_at
             RETURNING scope, failures",
        )
        .bind(self.log.tenant_id)
        .bind(self.username())
        .bind(&self.ip)
        .bind(at)
        .bind(at - CAPTCHA_WINDOW)
        .fetch_all(&mut *conn)
        .await?;
        let mut longest = 0;
        for (scope, count) in rows {
            let (threshold, tenant_id, username) = match scope.as_str() {
                "pair" => (PAIR_THRESHOLD, self.log.tenant_id, self.username()),
                "ip" => (IP_THRESHOLD, "", ""),
                _ => continue,
            };
            if count % threshold == 0 {
                let duration = (60_000 * (1_i64 << (count / threshold - 1).min(5))).min(1_800_000);
                sqlx::query(
                    "UPDATE login_failures SET locked_until = ? WHERE scope = ? AND tenant_id = ? AND username = ? AND ip = ?",
                )
                .bind(at + duration)
                .bind(scope)
                .bind(tenant_id)
                .bind(username)
                .bind(&self.ip)
                .execute(&mut *conn)
                .await?;
                longest = longest.max(duration);
            }
        }
        Ok(longest)
    }

    async fn fail(&self, conn: &mut SqliteConnection, failure: Failure<'_>) -> Result<Error> {
        let duration = self.count_failure(conn).await?;
        let (method, result, reason) = match failure {
            Failure::Password => ("password", "failure", "invalid_credentials"),
            Failure::Totp(_) => ("totp", "totp_failed", "invalid_totp"),
            Failure::Captcha => ("password", "captcha_required", "captcha_invalid"),
        };
        self.log.record(conn, method, result, Some(reason)).await?;
        if matches!(failure, Failure::Captcha) {
            return Ok(captcha_required(true));
        }
        let tenant_exists: bool =
            sqlx::query_scalar("SELECT EXISTS (SELECT 1 FROM tenants WHERE id = ?)")
                .bind(self.log.tenant_id)
                .fetch_one(&mut *conn)
                .await?;
        if tenant_exists {
            let (actor, detail) = match failure {
                Failure::Totp(id) => (
                    json!({"user_id":id}),
                    json!({"reason":"totp","ip":self.log.source.ip}),
                ),
                _ => (
                    json!({}),
                    json!({"username":self.username(),"ip":self.log.source.ip}),
                ),
            };
            record_audit(
                conn,
                self.log.tenant_id,
                "login_failed",
                actor,
                None,
                detail,
            )
            .await?;
        }
        Ok(if duration > 0 {
            locked(duration)
        } else {
            invalid_credentials()
        })
    }

    async fn reject(&self, pool: &SqlitePool, failure: Failure<'_>) -> Result<Json<Value>> {
        let mut tx = pool.begin_with("BEGIN IMMEDIATE").await?;
        let error = self.fail(&mut tx, failure).await?;
        tx.commit().await?;
        Err(error)
    }
}

enum Failure<'a> {
    Password,
    Totp(&'a str),
    Captcha,
}

fn captcha_required(invalid: bool) -> Error {
    let message = if invalid {
        "The verification answer was incorrect or expired. Request a new image and try again."
    } else {
        "Request a verification image and submit its answer to continue."
    };
    Error {
        captcha_url: Some("/api/v1/auth/captcha"),
        ..Error::new(StatusCode::FORBIDDEN, "captcha_required", message)
    }
}

fn locked(remaining_ms: i64) -> Error {
    Error {
        retry_after: Some(((remaining_ms + 999) / 1000) as u32),
        ..Error::new(
            StatusCode::TOO_MANY_REQUESTS,
            "login_locked",
            "Too many failed sign-in attempts",
        )
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct Login {
    username: String,
    password: String,
    totp: Option<String>,
    tenant_id: Option<String>,
    captcha_id: Option<String>,
    captcha_answer: Option<String>,
}

pub(crate) async fn login(
    AxumState(state): AxumState<Arc<State>>,
    Extension(client): Extension<ClientAddress>,
    headers: HeaderMap,
    Json(body): Json<Login>,
) -> Result<Json<Value>> {
    let password = Zeroizing::new(body.password);
    let tenant_id = requested_tenant(body.tenant_id.as_deref()).unwrap_or("");
    let attempt = Attempt {
        log: LoginLog {
            tenant_id,
            username: Some(&body.username),
            user_id: None,
            source: LoginSource::new(client, &headers),
        },
        ip: client.ip.map(|ip| ip.to_string()).unwrap_or_default(),
    };
    let _locks = state.auth.login_locks.attempt(&attempt).await;
    let pool = &state.store.pool;
    attempt
        .admit(
            pool,
            body.captcha_id.as_deref(),
            body.captcha_answer.as_deref(),
        )
        .await?;
    if body.username.len() > 64 || password.len() > 1024 || tenant_id.is_empty() {
        return attempt.reject(pool, Failure::Password).await;
    }
    let row = sqlx::query("SELECT * FROM users WHERE tenant_id = ? AND username = ?")
        .bind(tenant_id)
        .bind(&body.username)
        .fetch_optional(pool)
        .await?;
    let encoded = row.as_ref().map_or_else(
        || state.auth.dummy_hash.clone(),
        |row| row.get("password_hash"),
    );
    let valid = verify_password(password, encoded, &state.auth.passwords).await?;
    let Some(row) = row.filter(|r| valid && r.get::<i64, _>("disabled") == 0) else {
        return attempt.reject(pool, Failure::Password).await;
    };
    let id: &str = row.get("id");
    let secret: Option<&str> = row.get("totp_secret");
    let step = if let Some(secret) = secret {
        let Some(code) = body.totp else {
            attempt
                .log
                .record(
                    &mut *pool.acquire().await?,
                    "totp",
                    "failure",
                    Some("totp_required"),
                )
                .await?;
            return Err(Error::new(
                StatusCode::UNAUTHORIZED,
                "totp_required",
                "Two-step verification is required",
            ));
        };
        let Some(step) =
            totp_step(secret, &code).filter(|step| *step > row.get::<i64, _>("totp_last_step"))
        else {
            return attempt.reject(pool, Failure::Totp(id)).await;
        };
        Some(step)
    } else {
        None
    };

    let mut tx = pool.begin_with("BEGIN IMMEDIATE").await?;
    let updated = sqlx::query(
        "UPDATE users SET last_login_at = ?1, totp_last_step = COALESCE(?2, totp_last_step)
         WHERE tenant_id = ?3 AND id = ?4 AND disabled = 0 AND auth_version = ?5
         AND totp_secret IS ?6 AND (?2 IS NULL OR totp_last_step < ?2) RETURNING *",
    )
    .bind(now())
    .bind(step)
    .bind(tenant_id)
    .bind(id)
    .bind(row.get::<i64, _>("auth_version"))
    .bind(secret)
    .fetch_optional(&mut *tx)
    .await?;
    let Some(updated) = updated else {
        let failure = if step.is_some() {
            Failure::Totp(id)
        } else {
            Failure::Password
        };
        let error = attempt.fail(&mut tx, failure).await?;
        tx.commit().await?;
        return Err(error);
    };
    let mut response = issue(
        &state,
        &mut tx,
        &updated,
        !client.admin_network && step.is_none(),
    )
    .await?;
    response["user"] = user_value(&updated);
    sqlx::query("DELETE FROM login_failures WHERE scope = 'pair' AND tenant_id = ? AND username = ? AND ip = ?")
        .bind(tenant_id)
        .bind(&body.username)
        .bind(&attempt.ip)
        .execute(&mut *tx)
        .await?;
    let log = LoginLog {
        user_id: Some(id),
        ..attempt.log
    };
    let method = if step.is_some() { "totp" } else { "password" };
    log.record(&mut tx, method, "success", None).await?;
    record_audit(
        &mut tx,
        tenant_id,
        "login",
        json!({"user_id":id}),
        None,
        json!({"ip":client.ip}),
    )
    .await?;
    tx.commit().await?;
    Ok(Json(response))
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct Unlock {
    username: Option<String>,
    ip: Option<IpAddr>,
}

pub(crate) async fn local_admin_gate(
    Extension(client): Extension<ClientAddress>,
    request: Request,
    next: Next,
) -> Response {
    if client.admin_network {
        next.run(request).await
    } else {
        Error::route_not_found().into_response()
    }
}

pub(crate) async fn unlock_login(
    AxumState(state): AxumState<Arc<State>>,
    principal: Principal,
    Json(body): Json<Unlock>,
) -> Result<StatusCode> {
    principal.admin()?;
    let tenant_id = &principal.tenant_id;
    let (target, action, stripe) = match (body.username, body.ip) {
        (Some(username), None) => {
            text(&username, 64)?;
            let stripe = state.auth.login_locks.account(tenant_id, &username);
            (username, "login_unlock_account", stripe)
        }
        (None, Some(ip)) => {
            let ip = ip.to_canonical().to_string();
            let stripe = state.auth.login_locks.ip(&ip);
            (ip, "login_unlock_ip", stripe)
        }
        _ => return Err(Error::bad("Provide either username or ip")),
    };
    let _lock = state.auth.login_locks.stripes[stripe].lock().await;
    let mut tx = state.store.pool.begin_with("BEGIN IMMEDIATE").await?;
    let sql = if action == "login_unlock_account" {
        "DELETE FROM login_failures WHERE tenant_id = ?1 AND username = ?2 AND scope IN ('account', 'pair')"
    } else {
        "DELETE FROM login_failures WHERE (scope = 'ip' AND tenant_id = '' AND username = '' AND ip = ?2)
         OR (scope = 'pair' AND tenant_id = ?1 AND ip = ?2)"
    };
    sqlx::query(sql)
        .bind(tenant_id)
        .bind(&target)
        .execute(&mut *tx)
        .await?;
    record_audit(
        &mut tx,
        tenant_id,
        "admin_action",
        principal.actor(),
        None,
        json!({"action":action,"id":target,"ip":principal.client.ip}),
    )
    .await?;
    tx.commit().await?;
    Ok(StatusCode::NO_CONTENT)
}

pub(crate) async fn expire_login_state(pool: &SqlitePool) -> anyhow::Result<()> {
    let at = now();
    sqlx::query("DELETE FROM login_captchas WHERE expires_at <= ?")
        .bind(at)
        .execute(pool)
        .await?;
    sqlx::query(
        "DELETE FROM login_failures WHERE scope <> 'pair' AND latest_at <= ? AND locked_until <= ?",
    )
    .bind(at - CAPTCHA_WINDOW)
    .bind(at - CAPTCHA_WINDOW)
    .execute(pool)
    .await?;
    Ok(())
}
