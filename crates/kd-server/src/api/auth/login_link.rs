use std::sync::Arc;

use axum::{
    Extension, Json,
    extract::State as AxumState,
    http::{HeaderMap, StatusCode, header},
    response::IntoResponse,
};
use serde::Deserialize;
use serde_json::json;
use sqlx::{Row, sqlite::SqliteRow};
use zeroize::Zeroizing;

use super::{LoginLog, LoginSource, SessionKind, issue, user_value};
use crate::{
    Config, State,
    api::{Error, Result, hash, now, random},
    client_address::ClientAddress,
    db::{DEFAULT_TENANT, Store},
    events::record_audit,
};

const TOKEN_BYTES: usize = 32;
const ENCODED_TOKEN_LEN: usize = 43;
const VALIDITY_MS: i64 = 15 * 60_000;
const METHOD: &str = "login_link";

/// Creates a one-time sign-in URL for an active administrator in the default tenant.
pub async fn create_admin_login_link(config: &Config, username: &str) -> anyhow::Result<String> {
    crate::create_data_dir(&config.data_dir)?;
    let store = Store::open(&config.data_dir).await?;
    let token = Zeroizing::new(random(TOKEN_BYTES)?);
    let mut tx = store.pool.begin_with("BEGIN IMMEDIATE").await?;
    let inserted = sqlx::query(
        "INSERT INTO admin_login_links (token_hash, user_id, auth_version, expires_at)
         SELECT ?, id, auth_version, ? FROM users
         WHERE tenant_id = ? AND username = ? AND role = 'admin' AND disabled = 0",
    )
    .bind(hash(&token))
    .bind(now() + VALIDITY_MS)
    .bind(DEFAULT_TENANT)
    .bind(username)
    .execute(&mut *tx)
    .await?;
    tx.commit().await?;
    store.close().await;
    anyhow::ensure!(
        inserted.rows_affected() == 1,
        "No active administrator with that username in the default tenant"
    );
    Ok(format!(
        "{}/admin/#login={}",
        config.public_url.trim_end_matches('/'),
        token.as_str()
    ))
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct LoginLink {
    token: String,
}

pub(crate) async fn login_link(
    AxumState(state): AxumState<Arc<State>>,
    Extension(client): Extension<ClientAddress>,
    headers: HeaderMap,
    Json(body): Json<LoginLink>,
) -> Result<impl IntoResponse> {
    let token = Zeroizing::new(body.token);
    let token_hash = (token.len() == ENCODED_TOKEN_LEN).then(|| hash(&token));
    // Serialize redemption with other redeemers and with account changes, including CLI writes.
    let mut tx = state.store.pool.begin_with("BEGIN IMMEDIATE").await?;
    let at = now();
    let row = sqlx::query(
        "SELECT u.*, l.auth_version AS link_auth_version, l.expires_at, l.used_at
         FROM admin_login_links l JOIN users u ON u.id = l.user_id
         WHERE l.token_hash = ?",
    )
    .bind(&token_hash)
    .fetch_optional(&mut *tx)
    .await?;
    let log = LoginLog {
        tenant_id: row
            .as_ref()
            .map_or(DEFAULT_TENANT, |row| row.get("tenant_id")),
        username: row.as_ref().map(|row| row.get("username")),
        user_id: row.as_ref().map(|row| row.get("id")),
        source: LoginSource::new(client, &headers),
    };
    let row = match usable(row.as_ref(), at) {
        Ok(row) => row,
        Err(error) => {
            log.record(&mut tx, METHOD, "failure", Some(error.code))
                .await?;
            tx.commit().await?;
            return Err(error);
        }
    };
    let id: &str = row.get("id");
    sqlx::query("UPDATE admin_login_links SET used_at = ? WHERE token_hash = ?")
        .bind(at)
        .bind(token_hash)
        .execute(&mut *tx)
        .await?;
    let user = sqlx::query("UPDATE users SET last_login_at = ? WHERE id = ? RETURNING *")
        .bind(at)
        .bind(id)
        .fetch_one(&mut *tx)
        .await?;
    let mut response = issue(&state, &mut tx, &user, SessionKind::AdminLink).await?;
    response["user"] = user_value(&user);
    response["user"]["admin_trusted"] = json!(true);
    response["user"]["admin_login_link"] = json!(true);
    log.record(&mut tx, METHOD, "success", None).await?;
    record_audit(
        &mut tx,
        log.tenant_id,
        "login",
        json!({"user_id":id}),
        None,
        json!({"method":METHOD,"ip":client.ip}),
    )
    .await?;
    tx.commit().await?;
    Ok(([(header::CACHE_CONTROL, "no-store")], Json(response)))
}

fn usable(row: Option<&SqliteRow>, at: i64) -> Result<&SqliteRow> {
    let row = row
        .filter(|row| {
            row.get::<&str, _>("role") == "admin"
                && row.get::<i64, _>("disabled") == 0
                && row.get::<i64, _>("auth_version") == row.get::<i64, _>("link_auth_version")
        })
        .ok_or_else(|| {
            Error::new(
                StatusCode::UNAUTHORIZED,
                "login_link_invalid",
                "This sign-in link is invalid",
            )
        })?;
    if row.get::<Option<i64>, _>("used_at").is_some() {
        return Err(Error::new(
            StatusCode::GONE,
            "login_link_used",
            "This sign-in link has already been used",
        ));
    }
    if row.get::<i64, _>("expires_at") <= at {
        return Err(Error::new(
            StatusCode::GONE,
            "login_link_expired",
            "This sign-in link has expired",
        ));
    }
    Ok(row)
}
