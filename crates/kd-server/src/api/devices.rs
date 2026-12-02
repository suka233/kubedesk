use super::{
    Error, ListQuery, Result, admin_action, auth::Principal, hash, now, optional_stamp, page,
    stamp, tags,
};
use crate::State;
use axum::{
    Json,
    extract::{Path, Query, State as AxumState},
    http::StatusCode,
};
use serde_json::{Value, json};
use sqlx::{Row, sqlite::SqliteRow};
use std::sync::Arc;

pub(crate) fn platform(value: i32) -> Option<&'static str> {
    Some(match kd_proto::v1::Platform::try_from(value).ok()? {
        kd_proto::v1::Platform::Windows => "windows",
        kd_proto::v1::Platform::Macos => "macos",
        kd_proto::v1::Platform::Linux => "linux",
        kd_proto::v1::Platform::Android => "android",
        kd_proto::v1::Platform::Ios => "ios",
        kd_proto::v1::Platform::Web => "web",
        kd_proto::v1::Platform::Unspecified | kd_proto::v1::Platform::Cli => return None,
    })
}
pub(crate) async fn row(state: &State, tenant_id: &str, id: &str) -> Result<SqliteRow> {
    sqlx::query(
        "SELECT d.*, u.id AS owner_account_id, u.username AS owner_username FROM devices d
         LEFT JOIN users u ON u.id = d.owner_id AND u.tenant_id = d.tenant_id
         WHERE d.tenant_id = ? AND d.id = ?",
    )
    .bind(tenant_id)
    .bind(id)
    .fetch_optional(&state.store.pool)
    .await?
    .ok_or_else(Error::missing)
}
pub(crate) async fn value(state: &State, row: &SqliteRow) -> Result<Value> {
    let id: String = row.get("id");
    let tags: Vec<String> = sqlx::query_scalar(
        "SELECT tag FROM device_tags WHERE device_id = ? AND tenant_id = ? ORDER BY tag",
    )
    .bind(&id)
    .bind(row.get::<&str, _>("tenant_id"))
    .fetch_all(&state.store.pool)
    .await?;
    let key: &[u8] = row.get("pubkey");
    let fingerprint = key
        .try_into()
        .ok()
        .and_then(|bytes| kd_crypto::PublicIdentity::from_bytes(bytes).ok())
        .map(|key| key.fingerprint())
        .unwrap_or_default();
    let owner = row
        .get::<Option<String>, _>("owner_account_id")
        .map(|id| json!({"id":id,"username":row.get::<Option<String>,_>("owner_username")}));
    Ok(json!({
        "id": id,
        "name": row.get::<String, _>("name"),
        "alias": row.get::<Option<String>, _>("alias"),
        "platform": platform(row.get("platform")).unwrap_or("unknown"),
        "os_version": row.get::<String, _>("os_version"),
        "app_version": row.get::<String, _>("app_version"),
        "fingerprint": fingerprint,
        "online": state.device_online(&id, key).await,
        "pending_approval": row.get::<bool, _>("pending_approval"),
        "last_seen_at": optional_stamp(Some(row.get("last_seen_at"))),
        "owner": owner,
        "group_id": row.get::<Option<String>, _>("group_id"),
        "tags": tags,
        "created_at": stamp(row.get("created_at")),
    }))
}
pub(crate) async fn list(
    AxumState(state): AxumState<Arc<State>>,
    principal: Principal,
    Query(query): Query<ListQuery>,
) -> Result<Json<Value>> {
    principal.require("devices:read")?;
    let online = query.boolean("online")?;
    let pending = query.boolean("pending")?;
    let rows = sqlx::query(
        "SELECT d.*, u.id AS owner_account_id, u.username AS owner_username FROM devices d
         LEFT JOIN users u ON u.id = d.owner_id AND u.tenant_id = d.tenant_id
         WHERE d.tenant_id = ?1 AND d.controller_only = 0
           AND (?2 IS NULL OR d.pending_approval = ?2)",
    )
    .bind(&principal.tenant_id)
    .bind(pending)
    .fetch_all(&state.store.pool)
    .await?;
    let mut items = Vec::new();
    for row in rows {
        let id: String = row.get("id");
        if principal
            .device(&id, row.get::<Option<&str>, _>("owner_id"))
            .is_err()
        {
            continue;
        }
        let device = value(&state, &row).await?;
        if online.is_some_and(|o| device["online"] != o)
            || query
                .filter("group_id")
                .is_some_and(|s| device["group_id"] != s)
            || query
                .filter("owner_id")
                .is_some_and(|s| device["owner"]["id"] != s)
            || query.filter("tag").is_some_and(|s| {
                !device["tags"]
                    .as_array()
                    .expect("tags")
                    .iter()
                    .any(|t| t == s)
            })
        {
            continue;
        }
        if let Some(q) = query.filter("q") {
            let q = q.to_lowercase();
            if !["id", "name", "alias"].iter().any(|field| {
                device[field]
                    .as_str()
                    .is_some_and(|s| s.to_lowercase().contains(&q))
            }) {
                continue;
            }
        }
        items.push(device);
    }
    page(
        items,
        &query,
        &[
            "id",
            "name",
            "alias",
            "platform",
            "os_version",
            "app_version",
            "fingerprint",
            "online",
            "last_seen_at",
            "created_at",
            "group_id",
        ],
        "name",
    )
}
pub(crate) async fn get(
    AxumState(state): AxumState<Arc<State>>,
    principal: Principal,
    Path(id): Path<String>,
) -> Result<Json<Value>> {
    principal.require("devices:read")?;
    let row = row(&state, &principal.tenant_id, &id).await?;
    principal.device(&id, row.get::<Option<&str>, _>("owner_id"))?;
    Ok(Json(value(&state, &row).await?))
}
pub(crate) async fn update(
    AxumState(state): AxumState<Arc<State>>,
    principal: Principal,
    Path(id): Path<String>,
    Json(body): Json<Value>,
) -> Result<Json<Value>> {
    principal.require("devices:write")?;
    let object = body
        .as_object()
        .ok_or_else(|| Error::bad("Expected an object"))?;
    let changes_owner = object.contains_key("owner_id");
    if changes_owner {
        principal.admin()?;
    }
    let tenant_id = &principal.tenant_id;
    let row = row(&state, tenant_id, &id).await?;
    principal.device(&id, row.get::<Option<&str>, _>("owner_id"))?;
    if object
        .keys()
        .any(|k| !["alias", "group_id", "owner_id", "tags"].contains(&k.as_str()))
    {
        return Err(Error::bad("Unknown device field"));
    }
    let nullable = |field: &str| -> Result<Option<String>> {
        if let Some(v) = object.get(field) {
            if v.is_null() {
                return Ok(None);
            }
            let text = v
                .as_str()
                .filter(|s| s.len() <= 128)
                .ok_or_else(|| Error::bad("Expected string or null"))?;
            Ok(Some(text.into()))
        } else {
            Ok(row.get(field))
        }
    };
    let alias = nullable("alias")?;
    let group = nullable("group_id")?;
    let owner = nullable("owner_id")?;
    let device_tags: Option<Vec<String>> = object
        .get("tags")
        .map(|v| serde_json::from_value(v.clone()).map_err(|_| Error::bad("Expected tags array")))
        .transpose()?;
    if let Some(tags_) = &device_tags {
        tags(tags_)?;
    }
    let mut tx = state.store.pool.begin().await?;
    if let Some(group) = &group
        && !sqlx::query_scalar::<_, bool>(
            "SELECT EXISTS (SELECT 1 FROM groups WHERE tenant_id = ? AND id = ?)",
        )
        .bind(tenant_id)
        .bind(group)
        .fetch_one(&mut *tx)
        .await?
    {
        return Err(Error::bad("Referenced resource does not exist"));
    }
    if let Some(owner) = &owner
        && !sqlx::query_scalar::<_, bool>(
            "SELECT EXISTS (SELECT 1 FROM users WHERE tenant_id = ? AND id = ?)",
        )
        .bind(tenant_id)
        .bind(owner)
        .fetch_one(&mut *tx)
        .await?
    {
        return Err(Error::bad("Referenced resource does not exist"));
    }
    let changed = sqlx::query(
        "UPDATE devices SET alias = ?1, group_id = ?2,
             owner_id = CASE WHEN ?4 THEN ?3 ELSE owner_id END,
             pending_approval = CASE WHEN ?4 AND ?3 IS NOT NULL THEN 0 ELSE pending_approval END,
             claim_hash = CASE WHEN ?4 THEN NULL ELSE claim_hash END,
             claim_expires_at = CASE WHEN ?4 THEN NULL ELSE claim_expires_at END
         WHERE tenant_id = ?5 AND id = ?6",
    )
    .bind(alias)
    .bind(group)
    .bind(owner)
    .bind(changes_owner)
    .bind(tenant_id)
    .bind(&id)
    .execute(&mut *tx)
    .await?
    .rows_affected();
    if changed == 0 {
        return Err(Error::missing());
    }
    if let Some(tags) = device_tags {
        sqlx::query("DELETE FROM device_tags WHERE device_id = ? AND tenant_id = ?")
            .bind(&id)
            .bind(tenant_id)
            .execute(&mut *tx)
            .await?;
        let unique: std::collections::BTreeSet<_> = tags.into_iter().collect();
        for tag in unique {
            sqlx::query("INSERT INTO device_tags (device_id, tag, tenant_id) VALUES (?, ?, ?)")
                .bind(&id)
                .bind(tag)
                .bind(tenant_id)
                .execute(&mut *tx)
                .await?;
        }
    }
    tx.commit().await?;
    admin_action(&state, &principal, "device_updated", &id).await?;
    if object.contains_key("group_id") {
        super::policy::push_one(&state, tenant_id, &id).await?;
    }
    Ok(Json(
        value(&state, &self::row(&state, tenant_id, &id).await?).await?,
    ))
}
pub(crate) async fn remove(
    AxumState(state): AxumState<Arc<State>>,
    principal: Principal,
    Path(id): Path<String>,
) -> Result<StatusCode> {
    principal.admin()?;
    let key: Vec<u8> =
        sqlx::query_scalar("DELETE FROM devices WHERE tenant_id = ? AND id = ? RETURNING pubkey")
            .bind(&principal.tenant_id)
            .bind(&id)
            .fetch_optional(&state.store.pool)
            .await?
            .ok_or_else(Error::missing)?;
    super::activity::end_device(&state, &principal.tenant_id, &id, "device_unbound").await?;
    let mut online = state.online.lock().await;
    if let std::collections::hash_map::Entry::Occupied(entry) = online.entry(id.clone())
        && entry.get().key.as_bytes().as_slice() == key
    {
        entry.remove().link.close("device unbound");
    }
    drop(online);
    admin_action(&state, &principal, "device_deleted", &id).await?;
    Ok(StatusCode::NO_CONTENT)
}
pub(crate) async fn claim(
    AxumState(state): AxumState<Arc<State>>,
    principal: Principal,
    Path(id): Path<String>,
    Json(body): Json<super::auth::Code>,
) -> Result<Json<Value>> {
    principal.require("devices:write")?;
    state.auth.limit_claim(&principal.user_id).await?;
    let device = row(&state, &principal.tenant_id, &id).await?;
    if device.get::<Option<String>, _>("owner_id").is_some() {
        return Err(Error::conflict("Device already has an owner"));
    }
    if body.code.len() < 6 || body.code.len() > 128 {
        return Err(Error::bad("Invalid confirmation code"));
    }
    let count = sqlx::query(
        "UPDATE devices SET owner_id = ?1, pending_approval = 0,
             claim_hash = NULL, claim_expires_at = NULL
         WHERE tenant_id = ?2 AND id = ?3 AND owner_id IS NULL
           AND claim_hash = ?4 AND claim_expires_at > ?5
           AND EXISTS (SELECT 1 FROM users WHERE id = ?1 AND tenant_id = ?2)",
    )
    .bind(&principal.user_id)
    .bind(&principal.tenant_id)
    .bind(&id)
    .bind(hash(&body.code))
    .bind(now())
    .execute(&state.store.pool)
    .await?
    .rows_affected();
    if count != 1 {
        return Err(Error::bad("Invalid or expired confirmation code"));
    }
    admin_action(&state, &principal, "device_claimed", &id).await?;
    Ok(Json(
        value(&state, &row(&state, &principal.tenant_id, &id).await?).await?,
    ))
}
pub(crate) async fn release(
    AxumState(state): AxumState<Arc<State>>,
    principal: Principal,
    Path(id): Path<String>,
) -> Result<StatusCode> {
    principal.require("devices:write")?;
    // Check the token's device scope here. The update below checks ownership atomically.
    principal.device(&id, Some(&principal.user_id))?;
    let mut tx = state.store.pool.begin().await?;
    let changed = sqlx::query(
        "UPDATE devices SET owner_id = NULL, claim_hash = NULL, claim_expires_at = NULL
         WHERE tenant_id = ? AND id = ? AND owner_id = ?",
    )
    .bind(&principal.tenant_id)
    .bind(&id)
    .bind(&principal.user_id)
    .execute(&mut *tx)
    .await?
    .rows_affected();
    if changed == 0 {
        return Err(Error::missing());
    }
    crate::events::record_audit(
        &mut tx,
        &principal.tenant_id,
        "admin_action",
        principal.actor(),
        Some(&id),
        json!({"action":"device_released","id":id,"ip":principal.client.ip}),
    )
    .await?;
    tx.commit().await?;
    Ok(StatusCode::NO_CONTENT)
}

pub(crate) async fn approve(
    AxumState(state): AxumState<Arc<State>>,
    principal: Principal,
    Path(id): Path<String>,
) -> Result<StatusCode> {
    principal.admin()?;
    principal.require("devices:write")?;
    let mut tx = state.store.pool.begin().await?;
    let result =
        sqlx::query("UPDATE devices SET pending_approval = 0 WHERE tenant_id = ? AND id = ?")
            .bind(&principal.tenant_id)
            .bind(&id)
            .execute(&mut *tx)
            .await?;
    if result.rows_affected() == 0 {
        return Err(Error::missing());
    }
    crate::events::record_audit(
        &mut tx,
        &principal.tenant_id,
        "admin_action",
        principal.actor(),
        Some(&id),
        json!({"action":"device_approved","id":id,"ip":principal.client.ip}),
    )
    .await?;
    tx.commit().await?;
    Ok(StatusCode::NO_CONTENT)
}
pub(crate) async fn disconnect(
    AxumState(state): AxumState<Arc<State>>,
    principal: Principal,
    Path(id): Path<String>,
) -> Result<StatusCode> {
    principal.admin()?;
    row(&state, &principal.tenant_id, &id).await?;
    super::activity::terminate_device(&state, &principal.tenant_id, &id).await?;
    admin_action(&state, &principal, "device_disconnected", &id).await?;
    Ok(StatusCode::NO_CONTENT)
}
