use super::{
    Error, ListQuery, Result, admin_action, auth::Principal, decode_json, page, random, tags, text,
};
use crate::State;
use axum::{
    Json,
    extract::{Path, Query, State as AxumState},
    http::StatusCode,
};
use serde::Deserialize;
use serde_json::{Value, json};
use sqlx::{Row, SqliteConnection, sqlite::SqliteRow};
use std::{
    collections::{BTreeMap, BTreeSet},
    sync::Arc,
};

fn group_value(row: &SqliteRow) -> Value {
    json!({"id":row.get::<String,_>("id"),"name":row.get::<String,_>("name"),"description":row.get::<String,_>("description"),"device_count":row.get::<i64,_>("device_count")})
}
async fn group(state: &State, tenant_id: &str, id: &str) -> Result<Value> {
    let row = sqlx::query(
        "SELECT g.*, (SELECT COUNT(*) FROM devices d WHERE d.tenant_id = g.tenant_id
                       AND d.group_id = g.id) AS device_count
         FROM groups g WHERE g.tenant_id = ? AND g.id = ?",
    )
    .bind(tenant_id)
    .bind(id)
    .fetch_optional(&state.store.pool)
    .await?
    .ok_or_else(Error::missing)?;
    Ok(group_value(&row))
}
pub(crate) async fn groups(
    AxumState(state): AxumState<Arc<State>>,
    principal: Principal,
    Query(query): Query<ListQuery>,
) -> Result<Json<Value>> {
    principal.require("devices:read")?;
    let rows = sqlx::query("SELECT g.*, 0 AS device_count FROM groups g WHERE tenant_id = ?")
        .bind(&principal.tenant_id)
        .fetch_all(&state.store.pool)
        .await?;
    let devices = sqlx::query("SELECT id,owner_id,group_id FROM devices WHERE tenant_id = ?")
        .bind(&principal.tenant_id)
        .fetch_all(&state.store.pool)
        .await?;
    let mut counts = BTreeMap::<String, u64>::new();
    for device in devices {
        if principal
            .device(device.get("id"), device.get("owner_id"))
            .is_ok()
            && let Some(group) = device.get::<Option<String>, _>("group_id")
        {
            *counts.entry(group).or_default() += 1;
        }
    }
    let items = rows
        .iter()
        .map(|row| {
            let mut value = group_value(row);
            value["device_count"] = json!(
                counts
                    .get(row.get::<&str, _>("id"))
                    .copied()
                    .unwrap_or_default()
            );
            value
        })
        .collect();
    page(
        items,
        &query,
        &["id", "name", "description", "device_count"],
        "name",
    )
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct GroupInput {
    name: String,
    #[serde(default)]
    description: String,
}
pub(crate) async fn create_group(
    AxumState(state): AxumState<Arc<State>>,
    principal: Principal,
    Json(body): Json<GroupInput>,
) -> Result<(StatusCode, Json<Value>)> {
    principal.admin()?;
    text(&body.name, 128)?;
    if body.description.len() > 2048 {
        return Err(Error::bad("Description too long"));
    }
    let id = random(16)?;
    sqlx::query("INSERT INTO groups (id,name,description,tenant_id) VALUES (?, ?, ?, ?)")
        .bind(&id)
        .bind(body.name)
        .bind(body.description)
        .bind(&principal.tenant_id)
        .execute(&state.store.pool)
        .await?;
    admin_action(&state, &principal, "group_created", &id).await?;
    Ok((
        StatusCode::CREATED,
        Json(group(&state, &principal.tenant_id, &id).await?),
    ))
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct GroupUpdate {
    name: Option<String>,
    description: Option<String>,
}
pub(crate) async fn update_group(
    AxumState(state): AxumState<Arc<State>>,
    principal: Principal,
    Path(id): Path<String>,
    Json(body): Json<GroupUpdate>,
) -> Result<Json<Value>> {
    principal.admin()?;
    let old = group(&state, &principal.tenant_id, &id).await?;
    let name = body
        .name
        .as_deref()
        .unwrap_or_else(|| old["name"].as_str().expect("name"));
    text(name, 128)?;
    let description = body
        .description
        .as_deref()
        .unwrap_or_else(|| old["description"].as_str().expect("description"));
    if description.len() > 2048 {
        return Err(Error::bad("Description too long"));
    }
    sqlx::query("UPDATE groups SET name = ?, description = ? WHERE id = ? AND tenant_id = ?")
        .bind(name)
        .bind(description)
        .bind(&id)
        .bind(&principal.tenant_id)
        .execute(&state.store.pool)
        .await?;
    admin_action(&state, &principal, "group_updated", &id).await?;
    Ok(Json(group(&state, &principal.tenant_id, &id).await?))
}
pub(crate) async fn remove_group(
    AxumState(state): AxumState<Arc<State>>,
    principal: Principal,
    Path(id): Path<String>,
) -> Result<StatusCode> {
    principal.admin()?;
    let mut tx = state.store.pool.begin().await?;
    let ids: Vec<String> =
        sqlx::query_scalar("SELECT id FROM devices WHERE tenant_id = ? AND group_id = ?")
            .bind(&principal.tenant_id)
            .bind(&id)
            .fetch_all(&mut *tx)
            .await?;
    if sqlx::query("DELETE FROM groups WHERE tenant_id = ? AND id = ?")
        .bind(&principal.tenant_id)
        .bind(&id)
        .execute(&mut *tx)
        .await?
        .rows_affected()
        == 0
    {
        return Err(Error::missing());
    }
    tx.commit().await?;
    for id in ids {
        super::policy::push_one(&state, &principal.tenant_id, &id).await?;
    }
    admin_action(&state, &principal, "group_deleted", &id).await?;
    Ok(StatusCode::NO_CONTENT)
}
pub(crate) async fn used_tags(
    AxumState(state): AxumState<Arc<State>>,
    principal: Principal,
    Query(query): Query<ListQuery>,
) -> Result<Json<Value>> {
    principal.require("devices:read")?;
    let rows = sqlx::query(
        "SELECT t.device_id, t.tag, d.owner_id FROM device_tags t
         JOIN devices d ON d.id = t.device_id AND d.tenant_id = t.tenant_id
         WHERE t.tenant_id = ?",
    )
    .bind(&principal.tenant_id)
    .fetch_all(&state.store.pool)
    .await?;
    let mut counts = BTreeMap::<String, u64>::new();
    for row in rows {
        if principal
            .device(row.get("device_id"), row.get("owner_id"))
            .is_ok()
        {
            *counts.entry(row.get("tag")).or_default() += 1
        }
    }
    let field = query.sort.as_deref().unwrap_or("tag");
    let order = query.order.as_deref().unwrap_or("asc");
    if !matches!(field, "tag" | "count") || !matches!(order, "asc" | "desc") {
        return Err(Error::bad("Unsupported sort or order"));
    }
    let mut counts = counts.into_iter().collect::<Vec<_>>();
    counts.sort_by(|a, b| {
        let cmp = if field == "count" {
            a.1.cmp(&b.1).then_with(|| a.0.cmp(&b.0))
        } else {
            a.0.cmp(&b.0)
        };
        if order == "desc" { cmp.reverse() } else { cmp }
    });
    Ok(Json(json!(
        counts
            .into_iter()
            .map(|(tag, count)| json!({"tag":tag,"count":count}))
            .collect::<Vec<_>>()
    )))
}

async fn book_access(
    state: &State,
    principal: &Principal,
    id: &str,
    write: bool,
) -> Result<SqliteRow> {
    principal.require(if write {
        "addressbook:write"
    } else {
        "addressbook:read"
    })?;
    let row = sqlx::query("SELECT * FROM address_books WHERE tenant_id = ? AND id = ?")
        .bind(&principal.tenant_id)
        .bind(id)
        .fetch_optional(&state.store.pool)
        .await?
        .ok_or_else(Error::missing)?;
    if row.get::<&str, _>("owner_id") != principal.user_id {
        let shared: Option<String> = sqlx::query_scalar(
            "SELECT s.user_id FROM address_book_shares s JOIN users u ON u.id = s.user_id
             WHERE s.book_id = ? AND s.user_id = ? AND u.tenant_id = ?",
        )
        .bind(id)
        .bind(&principal.user_id)
        .bind(&principal.tenant_id)
        .fetch_optional(&state.store.pool)
        .await?;
        if write || shared.is_none() {
            return Err(Error::missing());
        }
    }
    Ok(row)
}
async fn book_value(state: &State, row: &SqliteRow) -> Result<Value> {
    let users: Vec<String> = sqlx::query_scalar(
        "SELECT s.user_id FROM address_book_shares s JOIN users u ON u.id = s.user_id
         WHERE s.book_id = ? AND u.tenant_id = ? ORDER BY s.user_id",
    )
    .bind(row.get::<&str, _>("id"))
    .bind(row.get::<&str, _>("tenant_id"))
    .fetch_all(&state.store.pool)
    .await?;
    Ok(
        json!({"id":row.get::<String,_>("id"),"name":row.get::<String,_>("name"),"shared_with":users}),
    )
}
pub(crate) async fn books(
    AxumState(state): AxumState<Arc<State>>,
    principal: Principal,
    Query(query): Query<ListQuery>,
) -> Result<Json<Value>> {
    principal.require("addressbook:read")?;
    let rows = sqlx::query(
        "SELECT * FROM address_books b WHERE b.tenant_id = ?1 AND
             (b.owner_id = ?2 OR EXISTS (
                 SELECT 1 FROM address_book_shares s JOIN users u ON u.id = s.user_id
                 WHERE s.book_id = b.id AND s.user_id = ?2 AND u.tenant_id = b.tenant_id
             ))",
    )
    .bind(&principal.tenant_id)
    .bind(&principal.user_id)
    .fetch_all(&state.store.pool)
    .await?;
    let mut items = Vec::new();
    for row in rows {
        items.push(book_value(&state, &row).await?)
    }
    page(items, &query, &["id", "name"], "name")
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct BookInput {
    name: String,
    #[serde(default)]
    shared_with: Vec<String>,
}

async fn insert_shares(
    conn: &mut SqliteConnection,
    tenant_id: &str,
    book: &str,
    users: Vec<String>,
) -> Result<()> {
    for user in users.into_iter().collect::<BTreeSet<_>>() {
        let changed = sqlx::query(
            "INSERT INTO address_book_shares (book_id,user_id)
             SELECT ?, id FROM users WHERE id = ? AND tenant_id = ?",
        )
        .bind(book)
        .bind(user)
        .bind(tenant_id)
        .execute(&mut *conn)
        .await?
        .rows_affected();
        if changed == 0 {
            return Err(Error::bad("Referenced resource does not exist"));
        }
    }
    Ok(())
}

pub(crate) async fn create_book(
    AxumState(state): AxumState<Arc<State>>,
    principal: Principal,
    Json(body): Json<BookInput>,
) -> Result<(StatusCode, Json<Value>)> {
    principal.require("addressbook:write")?;
    text(&body.name, 128)?;
    if body.shared_with.len() > 100 {
        return Err(Error::bad("Too many shares"));
    }
    let id = random(16)?;
    let mut tx = state.store.pool.begin().await?;
    let changed = sqlx::query(
        "INSERT INTO address_books (id,owner_id,name,tenant_id)
         SELECT ?, id, ?, tenant_id FROM users WHERE id = ? AND tenant_id = ?",
    )
    .bind(&id)
    .bind(body.name)
    .bind(&principal.user_id)
    .bind(&principal.tenant_id)
    .execute(&mut *tx)
    .await?
    .rows_affected();
    if changed == 0 {
        return Err(Error::bad("Referenced resource does not exist"));
    }
    insert_shares(&mut tx, &principal.tenant_id, &id, body.shared_with).await?;
    tx.commit().await?;
    admin_action(&state, &principal, "address_book_created", &id).await?;
    Ok((
        StatusCode::CREATED,
        Json(book_value(&state, &book_access(&state, &principal, &id, false).await?).await?),
    ))
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct BookUpdate {
    name: Option<String>,
    shared_with: Option<Vec<String>>,
}
pub(crate) async fn update_book(
    AxumState(state): AxumState<Arc<State>>,
    principal: Principal,
    Path(id): Path<String>,
    Json(body): Json<BookUpdate>,
) -> Result<Json<Value>> {
    let row = book_access(&state, &principal, &id, true).await?;
    let name = body.name.as_deref().unwrap_or_else(|| row.get("name"));
    text(name, 128)?;
    if body.shared_with.as_ref().is_some_and(|v| v.len() > 100) {
        return Err(Error::bad("Too many shares"));
    }
    let mut tx = state.store.pool.begin().await?;
    if sqlx::query("UPDATE address_books SET name = ? WHERE id = ? AND tenant_id = ?")
        .bind(name)
        .bind(&id)
        .bind(&principal.tenant_id)
        .execute(&mut *tx)
        .await?
        .rows_affected()
        == 0
    {
        return Err(Error::missing());
    }
    if let Some(users) = body.shared_with {
        sqlx::query("DELETE FROM address_book_shares WHERE book_id = ?")
            .bind(&id)
            .execute(&mut *tx)
            .await?;
        insert_shares(&mut tx, &principal.tenant_id, &id, users).await?;
    }
    tx.commit().await?;
    admin_action(&state, &principal, "address_book_updated", &id).await?;
    Ok(Json(
        book_value(&state, &book_access(&state, &principal, &id, false).await?).await?,
    ))
}
pub(crate) async fn remove_book(
    AxumState(state): AxumState<Arc<State>>,
    principal: Principal,
    Path(id): Path<String>,
) -> Result<StatusCode> {
    book_access(&state, &principal, &id, true).await?;
    sqlx::query("DELETE FROM address_books WHERE id = ? AND tenant_id = ?")
        .bind(&id)
        .bind(&principal.tenant_id)
        .execute(&state.store.pool)
        .await?;
    admin_action(&state, &principal, "address_book_deleted", &id).await?;
    Ok(StatusCode::NO_CONTENT)
}
async fn entry_value(state: &State, principal: &Principal, row: &SqliteRow) -> Value {
    let device_id: &str = row.get("device_id");
    let (online, platform, device_name) =
        if row.get::<Option<&str>, _>("visible_device_id").is_some()
            && principal.require("devices:read").is_ok()
            && principal
                .device(device_id, row.get("device_owner_id"))
                .is_ok()
        {
            let name: &str = row.get("device_name");
            (
                Some(state.device_online(device_id, row.get("device_key")).await),
                super::devices::platform(row.get("device_platform")),
                (!name.trim().is_empty()).then_some(name),
            )
        } else {
            (None, None, None)
        };
    json!({
        "id": row.get::<String, _>("id"),
        "device_id": device_id,
        "alias": row.get::<String, _>("alias"),
        "tags": decode_json(row.get("tags")),
        "note": row.get::<String, _>("note"),
        "password_hint": null,
        "online": online,
        "platform": platform,
        "device_name": device_name,
    })
}
async fn entry(state: &State, tenant_id: &str, book: &str, id: &str) -> Result<SqliteRow> {
    sqlx::query(
        "SELECT e.*, d.id AS visible_device_id, d.owner_id AS device_owner_id,
                d.name AS device_name, d.platform AS device_platform, d.pubkey AS device_key
         FROM address_book_entries e
         JOIN address_books b ON b.id = e.book_id
         LEFT JOIN devices d ON d.id = e.device_id AND d.tenant_id = b.tenant_id
             AND d.controller_only = 0
         WHERE b.tenant_id = ? AND e.book_id = ? AND e.id = ?",
    )
    .bind(tenant_id)
    .bind(book)
    .bind(id)
    .fetch_optional(&state.store.pool)
    .await?
    .ok_or_else(Error::missing)
}
pub(crate) async fn entries(
    AxumState(state): AxumState<Arc<State>>,
    principal: Principal,
    Path(id): Path<String>,
    Query(query): Query<ListQuery>,
) -> Result<Json<Value>> {
    book_access(&state, &principal, &id, false).await?;
    let rows = sqlx::query(
        "SELECT e.*, d.id AS visible_device_id, d.owner_id AS device_owner_id,
                d.name AS device_name, d.platform AS device_platform, d.pubkey AS device_key
         FROM address_book_entries e
         JOIN address_books b ON b.id = e.book_id
         LEFT JOIN devices d ON d.id = e.device_id AND d.tenant_id = b.tenant_id
             AND d.controller_only = 0
         WHERE b.tenant_id = ? AND e.book_id = ?",
    )
    .bind(&principal.tenant_id)
    .bind(id)
    .fetch_all(&state.store.pool)
    .await?;
    let mut entries = Vec::with_capacity(rows.len());
    for row in &rows {
        entries.push(entry_value(&state, &principal, row).await);
    }
    page(
        entries,
        &query,
        &["id", "device_id", "alias", "note"],
        "alias",
    )
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct EntryInput {
    device_id: String,
    #[serde(default)]
    alias: String,
    #[serde(default)]
    tags: Vec<String>,
    #[serde(default)]
    note: String,
}
fn validate_entry(body: &EntryInput) -> Result<()> {
    kd_proto::validate_device_id(&body.device_id).map_err(|_| Error::bad("Invalid device ID"))?;
    if body.alias.len() > 128 || body.note.len() > 4096 {
        return Err(Error::bad("Entry text too long"));
    }
    tags(&body.tags)
}
pub(crate) async fn create_entry(
    AxumState(state): AxumState<Arc<State>>,
    principal: Principal,
    Path(book): Path<String>,
    Json(body): Json<EntryInput>,
) -> Result<(StatusCode, Json<Value>)> {
    book_access(&state, &principal, &book, true).await?;
    validate_entry(&body)?;
    let id = random(16)?;
    let changed = sqlx::query(
        "INSERT INTO address_book_entries (id,book_id,device_id,alias,tags,note)
         SELECT ?, id, ?, ?, ?, ? FROM address_books WHERE id = ? AND tenant_id = ?",
    )
    .bind(&id)
    .bind(body.device_id)
    .bind(body.alias)
    .bind(json!(body.tags).to_string())
    .bind(body.note)
    .bind(&book)
    .bind(&principal.tenant_id)
    .execute(&state.store.pool)
    .await?
    .rows_affected();
    if changed == 0 {
        return Err(Error::missing());
    }
    admin_action(&state, &principal, "address_entry_created", &id).await?;
    let row = entry(&state, &principal.tenant_id, &book, &id).await?;
    Ok((
        StatusCode::CREATED,
        Json(entry_value(&state, &principal, &row).await),
    ))
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct EntryUpdate {
    device_id: Option<String>,
    alias: Option<String>,
    tags: Option<Vec<String>>,
    note: Option<String>,
}
pub(crate) async fn update_entry(
    AxumState(state): AxumState<Arc<State>>,
    principal: Principal,
    Path((book, id)): Path<(String, String)>,
    Json(body): Json<EntryUpdate>,
) -> Result<Json<Value>> {
    book_access(&state, &principal, &book, true).await?;
    let old = entry(&state, &principal.tenant_id, &book, &id).await?;
    let body = EntryInput {
        device_id: body.device_id.unwrap_or_else(|| old.get("device_id")),
        alias: body.alias.unwrap_or_else(|| old.get("alias")),
        tags: body.tags.unwrap_or_else(|| {
            serde_json::from_value(decode_json(old.get("tags"))).expect("stored tags")
        }),
        note: body.note.unwrap_or_else(|| old.get("note")),
    };
    validate_entry(&body)?;
    let changed = sqlx::query(
        "UPDATE address_book_entries SET device_id = ?, alias = ?, tags = ?, note = ?
         WHERE id = ? AND book_id = (SELECT id FROM address_books WHERE id = ? AND tenant_id = ?)",
    )
    .bind(body.device_id)
    .bind(body.alias)
    .bind(json!(body.tags).to_string())
    .bind(body.note)
    .bind(&id)
    .bind(&book)
    .bind(&principal.tenant_id)
    .execute(&state.store.pool)
    .await?
    .rows_affected();
    if changed == 0 {
        return Err(Error::missing());
    }
    admin_action(&state, &principal, "address_entry_updated", &id).await?;
    let row = entry(&state, &principal.tenant_id, &book, &id).await?;
    Ok(Json(entry_value(&state, &principal, &row).await))
}
pub(crate) async fn remove_entry(
    AxumState(state): AxumState<Arc<State>>,
    principal: Principal,
    Path((book, id)): Path<(String, String)>,
) -> Result<StatusCode> {
    book_access(&state, &principal, &book, true).await?;
    if sqlx::query(
        "DELETE FROM address_book_entries WHERE id = ?
         AND book_id = (SELECT id FROM address_books WHERE id = ? AND tenant_id = ?)",
    )
    .bind(&id)
    .bind(&book)
    .bind(&principal.tenant_id)
    .execute(&state.store.pool)
    .await?
    .rows_affected()
        == 0
    {
        return Err(Error::missing());
    }
    admin_action(&state, &principal, "address_entry_deleted", &id).await?;
    Ok(StatusCode::NO_CONTENT)
}
