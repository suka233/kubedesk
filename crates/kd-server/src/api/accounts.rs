use super::{
    Error, ListQuery, Result, admin_action,
    auth::{self, Principal},
    page,
};
use crate::State;
use axum::{
    Json,
    extract::{Path, Query, State as AxumState},
    http::StatusCode,
};
use serde::Deserialize;
use serde_json::{Value, json};
use sqlx::Row;
use std::sync::Arc;

pub(crate) async fn list(
    AxumState(state): AxumState<Arc<State>>,
    principal: Principal,
    Query(query): Query<ListQuery>,
) -> Result<Json<Value>> {
    principal.admin()?;
    let rows = sqlx::query("SELECT * FROM users WHERE tenant_id = ?")
        .bind(&principal.tenant_id)
        .fetch_all(&state.store.pool)
        .await?;
    page(
        rows.iter().map(auth::user_value).collect(),
        &query,
        &[
            "id",
            "username",
            "display_name",
            "role",
            "disabled",
            "totp_enabled",
            "created_at",
            "last_login_at",
        ],
        "username",
    )
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct Create {
    username: String,
    password: String,
    role: String,
    display_name: String,
}
pub(crate) async fn create(
    AxumState(state): AxumState<Arc<State>>,
    principal: Principal,
    Json(body): Json<Create>,
) -> Result<(StatusCode, Json<Value>)> {
    principal.admin()?;
    let _permit = state
        .auth
        .passwords
        .acquire()
        .await
        .expect("semaphore open");
    let user = auth::insert_user(
        &state.store.pool,
        &principal.tenant_id,
        &body.username,
        body.password,
        &body.role,
        &body.display_name,
    )
    .await?;
    admin_action(
        &state,
        &principal,
        "user_created",
        user["id"].as_str().expect("user ID"),
    )
    .await?;
    Ok((StatusCode::CREATED, Json(user)))
}
pub(crate) async fn get(
    AxumState(state): AxumState<Arc<State>>,
    principal: Principal,
    Path(id): Path<String>,
) -> Result<Json<Value>> {
    principal.admin()?;
    Ok(Json(auth::user_value(
        &auth::user_row(&state.store.pool, &principal.tenant_id, &id).await?,
    )))
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct Update {
    role: Option<String>,
    display_name: Option<String>,
    disabled: Option<bool>,
    password: Option<String>,
}
pub(crate) async fn update(
    AxumState(state): AxumState<Arc<State>>,
    principal: Principal,
    Path(id): Path<String>,
    Json(body): Json<Update>,
) -> Result<Json<Value>> {
    principal.admin()?;
    let row = auth::user_row(&state.store.pool, &principal.tenant_id, &id).await?;
    let role = body.role.as_deref().unwrap_or_else(|| row.get("role"));
    if !matches!(role, "admin" | "user") {
        return Err(Error::bad("Invalid role"));
    }
    let disabled = body.disabled.unwrap_or(row.get::<i64, _>("disabled") != 0);
    if id == principal.user_id && (role != "admin" || disabled) {
        return Err(Error::conflict(
            "Cannot disable or demote the current administrator",
        ));
    }
    let name = body
        .display_name
        .as_deref()
        .unwrap_or_else(|| row.get("display_name"));
    if name.len() > 128 {
        return Err(Error::bad("Display name too long"));
    }
    let reset = body.password.is_some();
    let password = if let Some(password) = body.password {
        if !(8..=1024).contains(&password.len()) {
            return Err(Error::bad("Password must contain 8 to 1024 bytes"));
        }
        let _permit = state
            .auth
            .passwords
            .acquire()
            .await
            .expect("semaphore open");
        auth::password_hash(password).await?
    } else {
        row.get("password_hash")
    };
    let revoke = reset || body.role.is_some() || body.disabled.is_some();
    let mut tx = state.store.pool.begin().await?;
    let row = sqlx::query(
        "UPDATE users SET role = ?, display_name = ?, disabled = ?, password_hash = ?,
             auth_version = auth_version + ?
         WHERE tenant_id = ? AND id = ? RETURNING *",
    )
    .bind(role)
    .bind(name)
    .bind(i64::from(disabled))
    .bind(password)
    .bind(i64::from(revoke))
    .bind(&principal.tenant_id)
    .bind(&id)
    .fetch_optional(&mut *tx)
    .await?
    .ok_or_else(Error::missing)?;
    if revoke {
        sqlx::query("DELETE FROM refresh_tokens WHERE user_id = ? AND tenant_id = ?")
            .bind(&id)
            .bind(&principal.tenant_id)
            .execute(&mut *tx)
            .await?;
    }
    tx.commit().await?;
    admin_action(&state, &principal, "user_updated", &id).await?;
    Ok(Json(auth::user_value(&row)))
}
pub(crate) async fn remove(
    AxumState(state): AxumState<Arc<State>>,
    principal: Principal,
    Path(id): Path<String>,
) -> Result<StatusCode> {
    principal.admin()?;
    if id == principal.user_id {
        return Err(Error::conflict("Cannot delete the current administrator"));
    }
    let changed = sqlx::query("DELETE FROM users WHERE tenant_id = ? AND id = ?")
        .bind(&principal.tenant_id)
        .bind(&id)
        .execute(&state.store.pool)
        .await?
        .rows_affected();
    if changed == 0 {
        return Err(Error::missing());
    }
    admin_action(&state, &principal, "user_deleted", &id).await?;
    Ok(StatusCode::NO_CONTENT)
}
pub(crate) async fn info(AxumState(state): AxumState<Arc<State>>) -> Json<Value> {
    use base64::Engine;
    let key = state.identity.public_identity();
    Json(
        json!({"version":env!("CARGO_PKG_VERSION"),"server_key":base64::prelude::BASE64_STANDARD.encode(key.as_bytes()),"fingerprint":key.fingerprint()}),
    )
}
