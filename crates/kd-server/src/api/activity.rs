use super::{
    Error, ListQuery, Result, auth::Principal, decode_json, now, optional_stamp, page, parse_stamp,
    stamp,
};
use crate::{State, platform};
use axum::{
    Json,
    extract::{Path, Query, State as AxumState},
    http::{StatusCode, header},
    response::IntoResponse,
};
use kd_proto::v1::{
    RendezvousMessage, SessionReport, TerminateSession, rendezvous_message::Payload,
};
use serde_json::{Value, json};
use sqlx::{Row, sqlite::SqliteRow};
use std::{
    collections::HashMap,
    sync::{Arc, atomic::Ordering},
    time::Duration,
};

const TERMINATION_GRACE: Duration = Duration::from_secs(3);

fn session_value(row: &SqliteRow) -> Value {
    let mut controller = json!({"device_id":row.get::<String,_>("controller_device_id")});
    if let Some(id) = row.get::<Option<String>, _>("session_user_id") {
        controller["user"] = json!({"id":id,"username":row.get::<Option<String>,_>("username")});
    }
    json!({"id":row.get::<String,_>("id"),"controller":controller,"device_id":row.get::<String,_>("device_id"),"path":row.get::<String,_>("path"),"started_at":stamp(row.get("started_at")),"ended_at":optional_stamp(row.get("ended_at")),"bytes":row.get::<i64,_>("bytes")})
}
pub(crate) async fn sessions(
    AxumState(state): AxumState<Arc<State>>,
    principal: Principal,
    Query(query): Query<ListQuery>,
) -> Result<Json<Value>> {
    principal.require("sessions:read")?;
    let active = query.boolean("active")?;
    let rows = sqlx::query(
        "SELECT s.*, u.id AS session_user_id, u.username, d.owner_id FROM sessions s
         LEFT JOIN users u ON u.id = s.controller_user_id AND u.tenant_id = s.tenant_id
         LEFT JOIN devices d ON d.id = s.device_id AND d.tenant_id = s.tenant_id
         WHERE s.tenant_id = ?",
    )
    .bind(&principal.tenant_id)
    .fetch_all(&state.store.pool)
    .await?;
    let mut items = Vec::new();
    for row in rows {
        let id: &str = row.get("device_id");
        if principal
            .device_ids
            .as_ref()
            .is_some_and(|ids| !ids.is_empty() && !ids.iter().any(|s| s == id))
        {
            continue;
        }
        if !principal.has_admin_role()
            && row.get::<Option<&str>, _>("owner_id") != Some(&principal.user_id)
            && row.get::<Option<&str>, _>("session_user_id") != Some(&principal.user_id)
        {
            continue;
        }
        let ended = row.get::<Option<i64>, _>("ended_at").is_some();
        if active.is_some_and(|active| active == ended) {
            continue;
        }
        items.push(session_value(&row));
    }
    page(
        items,
        &query,
        &["id", "device_id", "path", "started_at", "ended_at", "bytes"],
        "started_at",
    )
}
pub(crate) async fn terminate(
    AxumState(state): AxumState<Arc<State>>,
    principal: Principal,
    Path(id): Path<String>,
) -> Result<StatusCode> {
    principal.admin()?;
    terminate_one(&state, &principal.tenant_id, &id).await?;
    super::admin_action(&state, &principal, "session_terminated", &id).await?;
    Ok(StatusCode::NO_CONTENT)
}
pub(crate) async fn terminate_one(state: &Arc<State>, tenant_id: &str, id: &str) -> Result<()> {
    let row = sqlx::query("SELECT * FROM sessions WHERE tenant_id = ? AND id = ?")
        .bind(tenant_id)
        .bind(id)
        .fetch_optional(&state.store.pool)
        .await?
        .ok_or_else(Error::missing)?;
    if row.get::<Option<i64>, _>("ended_at").is_some() {
        return Ok(());
    }
    // Subscribe before delivering the event so an immediate ended report cannot
    // be missed. Direct sessions have no server relay to keep alive.
    let relay_ended = state.session_links.lock().await.get_mut(id).map(|links| {
        links.tenant_termination = state.platform.is_some();
        links.ended.subscribe()
    });
    if state.platform.is_some() && relay_ended.is_none() {
        finish(state, id, 0, "administrator").await?;
        notify_termination(state, id, &row).await;
        return Ok(());
    }
    notify_termination(state, id, &row).await;
    if let Some(mut ended) = relay_ended {
        let state = state.clone();
        let id = id.to_owned();
        // Keep the deadline and cleanup alive if the HTTP requester disconnects.
        tokio::spawn(async move {
            let _ = tokio::time::timeout(TERMINATION_GRACE, ended.changed()).await;
            finish(&state, &id, 0, "administrator").await
        })
        .await
        .map_err(anyhow::Error::from)??;
    } else {
        finish(state, id, 0, "administrator").await?;
    }
    Ok(())
}
pub(crate) async fn terminate_platform(
    state: &State,
    id: &str,
    operation: Option<&platform::Operation>,
) -> Result<()> {
    let row = sqlx::query(
        "SELECT ended_at, device_connection, controller_connection FROM sessions WHERE id = ?",
    )
    .bind(id)
    .fetch_optional(&state.store.pool)
    .await?
    .ok_or_else(Error::missing)?;
    if row.get::<Option<i64>, _>("ended_at").is_none() {
        let result = finish_one(state, id, 0, "platform", operation).await;
        if !matches!(result, Ok(false)) {
            notify_termination(state, id, &row).await;
        }
        result?;
    }
    Ok(())
}

async fn notify_termination(state: &State, id: &str, row: &SqliteRow) {
    let payload = Payload::TerminateSession(TerminateSession {
        session_id: id.into(),
        reason: "administrator".into(),
    });
    let connections = [
        row.get::<i64, _>("device_connection"),
        row.get::<i64, _>("controller_connection"),
    ];
    let online = state.online.lock().await;
    for device in online
        .values()
        .filter(|d| connections.contains(&(d.connection as i64)))
    {
        if device
            .outgoing
            .try_send(RendezvousMessage {
                payload: Some(payload.clone()),
            })
            .is_err()
        {
            device
                .link
                .close("session termination delivery unavailable");
        }
    }
}

async fn device_sessions(state: &State, tenant_id: &str, device: &str) -> Result<Vec<String>> {
    Ok(sqlx::query_scalar(
        "SELECT id FROM sessions WHERE tenant_id = ?1 AND ended_at IS NULL
         AND (device_id = ?2 OR controller_device_id = ?2)",
    )
    .bind(tenant_id)
    .bind(device)
    .fetch_all(&state.store.pool)
    .await?)
}

pub(crate) async fn terminate_device(
    state: &Arc<State>,
    tenant_id: &str,
    device: &str,
) -> Result<()> {
    for id in device_sessions(state, tenant_id, device).await? {
        terminate_one(state, tenant_id, &id).await?;
    }
    Ok(())
}
pub(crate) async fn end_device(
    state: &Arc<State>,
    tenant_id: &str,
    device: &str,
    reason: &str,
) -> Result<()> {
    for id in device_sessions(state, tenant_id, device).await? {
        finish(state, &id, 0, reason).await?;
    }
    Ok(())
}
pub(crate) async fn end_connection(state: &State, connection: u64, reason: &str) -> Result<()> {
    let ids:Vec<String>=sqlx::query_scalar("SELECT id FROM sessions WHERE ended_at IS NULL AND (device_connection = ? OR controller_connection = ?)").bind(connection as i64).bind(connection as i64).fetch_all(&state.store.pool).await?;
    for id in ids {
        finish(state, &id, 0, reason).await?;
    }
    Ok(())
}
pub(crate) async fn finish(state: &State, id: &str, bytes: u64, reason: &str) -> Result<()> {
    finish_one(state, id, bytes, reason, None).await?;
    Ok(())
}

async fn finish_one(
    state: &State,
    id: &str,
    bytes: u64,
    reason: &str,
    operation: Option<&platform::Operation>,
) -> Result<bool> {
    let mut links = state.session_links.lock().await;
    let mut tx = state.store.pool.begin().await?;
    let row = sqlx::query(
        "SELECT tenant_id, device_id, started_at, ended_at, path, confirmed, bytes FROM sessions WHERE id = ?",
    )
    .bind(id)
    .fetch_optional(&mut *tx)
    .await?;
    let Some(row) = row else { return Ok(false) };
    let confirmed = row.get::<bool, _>("confirmed");
    if reason == "connection_timeout" && confirmed && state.platform.is_some() {
        return Ok(false);
    }
    let live = links.remove(id);
    let tenant_termination = live.as_ref().is_some_and(|live| live.tenant_termination);
    let bytes = if let Some(live) = live {
        live.ended.send_replace(true);
        live.a.close("session ended");
        live.b.close("session ended");
        bytes.max(live.bytes.load(Ordering::Relaxed))
    } else {
        bytes
    };
    let bytes = bytes.min(i64::MAX as u64) as i64;
    let path = row.get::<&str, _>("path");
    // Closing a losing relay must not end the selected direct session.
    if reason == "relay_ended" && path == "direct" {
        return Ok(false);
    }
    // A relay can close during the candidate race before the direct peer reports selection.
    let finish = reason != "relay_ended" || confirmed || state.platform.is_none();
    let first = finish && row.get::<Option<i64>, _>("ended_at").is_none();
    let tenant_id: &str = row.get("tenant_id");
    let ended = now();
    sqlx::query(
        "UPDATE sessions SET ended_at = COALESCE(ended_at, ?1),
             bytes = CASE WHEN bytes < ?2 THEN ?2 ELSE bytes END
         WHERE id = ?3 AND tenant_id = ?4",
    )
    .bind(finish.then_some(ended))
    .bind(bytes)
    .bind(id)
    .bind(tenant_id)
    .execute(&mut *tx)
    .await?;
    if first && state.platform.is_some() {
        let terminated_by = match reason {
            "platform" => "platform",
            "administrator" => "tenant_admin",
            "relay_ended" | "device_report" | "control_disconnected" if tenant_termination => {
                "tenant_admin"
            }
            "relay_ended" | "device_report" | "control_disconnected" => "peer",
            _ => "server",
        };
        let mut event = json!({
            "session_id": id,
            "bytes": if path == "relay" { bytes.max(row.get("bytes")) } else { 0 },
            "duration_ms": ended.saturating_sub(row.get("started_at")).max(0),
            "confirmed": confirmed,
            "terminated_by": terminated_by,
        });
        if let Some(operation) = operation {
            event["actor"] = json!(operation.actor);
            event["reason"] = json!(operation.reason);
        }
        if let Err(error) = platform::append(&mut tx, "session.end", event).await {
            tracing::error!(%error, "platform session end event write failed");
        }
    }
    tx.commit().await?;
    if first
        && !confirmed
        && reason != "server_restarted"
        && let Some(runtime) = &state.platform
    {
        runtime.session_unconfirmed(id);
    }
    drop(links);
    if let Ok(token) = session_token(id) {
        state.relays.lock().await.cancel(&token);
    }
    if first {
        state
            .audit(
                tenant_id,
                "session_end",
                json!({}),
                Some(row.get("device_id")),
                json!({"session_id":id,"bytes":bytes,"reason":reason}),
            )
            .await?;
    }
    Ok(first)
}
pub(crate) async fn report(
    state: &Arc<State>,
    key: kd_crypto::PublicIdentity,
    report: SessionReport,
) -> Result<()> {
    if !matches!(report.path.as_str(), "direct" | "relay") || report.bytes > i64::MAX as u64 {
        return Err(Error::bad("Invalid session report"));
    }
    let links = state.session_links.lock().await;
    let row = sqlx::query(
        "SELECT tenant_id, device_key, device_id, controller_device_id, controller_user_id,
                agent_token_id, ended_at, confirmed, controller_ip, device_ip
         FROM sessions WHERE id = ?",
    )
    .bind(&report.session_id)
    .fetch_optional(&state.store.pool)
    .await?
    .ok_or_else(Error::missing)?;
    if row.get::<Vec<u8>, _>("device_key") != key.as_bytes() {
        return Err(Error::forbidden());
    }
    let tenant_id: &str = row.get("tenant_id");
    if let Some(action) = &report.agent_action {
        if report.ended
            || row.get::<Option<i64>, _>("ended_at").is_some()
            || action.request_id == 0
            || action.method.is_empty()
            || action.method.len() > 64
            || !matches!(
                action.stage.as_str(),
                "requested" | "ok" | "denied" | "paused" | "failed" | "unsupported"
            )
            || action.detail_json.len() > 65_536
        {
            return Err(Error::bad("Invalid agent audit report"));
        }
        let agent: Option<String> = row.get("agent_token_id");
        if action.stage == "requested"
            && let Some(id) = &agent
        {
            let valid: bool = sqlx::query_scalar(
                "SELECT EXISTS (
                     SELECT 1 FROM agent_tokens a
                     JOIN users u ON u.id = a.user_id AND u.tenant_id = a.tenant_id
                     WHERE a.id = ? AND a.tenant_id = ? AND u.disabled = 0
                         AND (a.expires_at IS NULL OR a.expires_at > ?)
                 )",
            )
            .bind(id)
            .bind(tenant_id)
            .bind(now())
            .fetch_one(&state.store.pool)
            .await?;
            if !valid {
                return Err(Error::forbidden());
            }
        }
        let detail: Value = serde_json::from_str(&action.detail_json)
            .map_err(|_| Error::bad("Invalid agent audit JSON"))?;
        let device: String = row.get("device_id");
        let user: Option<String> = row.get("controller_user_id");
        drop(links);
        state.audit(tenant_id, "agent_action", json!({"user_id": user,"agent_token_id":agent,"reported_by":"device"}), Some(&device),
            json!({"session_id":report.session_id,"request_id":action.request_id,"method":action.method,"stage":action.stage,"detail":detail})).await?;
        return Ok(());
    }
    // Relay accounting comes from forwarded bytes; devices cannot inflate it.
    let bytes = if report.path == "direct" {
        report.bytes
    } else {
        0
    };
    if row.get::<Option<i64>, _>("ended_at").is_none() {
        let update = sqlx::query(
            "UPDATE sessions SET path = ?1, confirmed = 1,
                 bytes = CASE WHEN bytes < ?2 THEN ?2 ELSE bytes END
             WHERE id = ?3 AND tenant_id = ?4 AND ended_at IS NULL",
        )
        .bind(&report.path)
        .bind(bytes as i64)
        .bind(&report.session_id)
        .bind(tenant_id);
        if let Some(runtime) = &state.platform
            && !row.get::<bool, _>("confirmed")
        {
            let mut tx = state.store.pool.begin().await?;
            update.execute(&mut *tx).await?;
            let event = json!({
                "session_id": report.session_id,
                "tenant_id": tenant_id,
                "controller_id": row.get::<&str, _>("controller_device_id"),
                "device_id": row.get::<&str, _>("device_id"),
                "path": report.path,
                "controller_ip": row.get::<Option<&str>, _>("controller_ip"),
                "device_ip": row.get::<Option<&str>, _>("device_ip"),
            });
            if let Err(error) = platform::append(&mut tx, "session.start", event).await {
                tracing::error!(%error, "platform session start event write failed");
            }
            tx.commit().await?;
            runtime.session_confirmed(&report.session_id, &report.path);
        } else {
            update.execute(&state.store.pool).await?;
        }
    }
    drop(links);
    if report.path == "direct"
        && let Ok(token) = session_token(&report.session_id)
    {
        state.relays.lock().await.cancel(&token);
    }
    if report.ended {
        finish(state, &report.session_id, bytes, "device_report").await?;
    }
    Ok(())
}
fn session_token(id: &str) -> std::result::Result<[u8; 16], ()> {
    use base64::Engine;
    base64::prelude::BASE64_URL_SAFE_NO_PAD
        .decode(id)
        .map_err(|_| ())?
        .try_into()
        .map_err(|_| ())
}

pub(crate) fn audit_value(row: &SqliteRow) -> Value {
    let mut value = json!({"id":row.get::<String,_>("id"),"at":stamp(row.get("at")),"type":row.get::<String,_>("type"),"actor":decode_json(row.get("actor")),"detail":decode_json(row.get("detail"))});
    if let Some(device) = row.get::<Option<String>, _>("device_id") {
        value["device_id"] = json!(device)
    }
    value
}
async fn audit_items(
    state: &State,
    principal: &Principal,
    query: &ListQuery,
) -> Result<Vec<Value>> {
    principal.require("audit:read")?;
    let from = query.filter("from").map(parse_stamp).transpose()?;
    let to = query.filter("to").map(parse_stamp).transpose()?;
    if from.zip(to).is_some_and(|(a, b)| a > b) {
        return Err(Error::bad("from must precede to"));
    }
    if query
        .filter("type")
        .is_some_and(|t| !super::integrations::AUDIT_TYPES.contains(&t))
    {
        return Err(Error::bad("Unknown audit type"));
    }
    let rows = sqlx::query(
        "SELECT * FROM audit_events WHERE tenant_id = ?
         AND (? IS NULL OR at >= ?) AND (? IS NULL OR at <= ?)",
    )
    .bind(&principal.tenant_id)
    .bind(from)
    .bind(from)
    .bind(to)
    .bind(to)
    .fetch_all(&state.store.pool)
    .await?;
    let mut values = Vec::new();
    for row in rows {
        let item = audit_value(&row);
        if !principal.has_admin_role() && item["actor"]["user_id"] != principal.user_id {
            continue;
        }
        if principal.device_ids.as_ref().is_some_and(|ids| {
            !ids.is_empty()
                && !item["device_id"]
                    .as_str()
                    .is_some_and(|id| ids.iter().any(|d| d == id))
        }) {
            continue;
        }
        if query.filter("type").is_some_and(|s| item["type"] != s)
            || query
                .filter("device_id")
                .is_some_and(|s| item["device_id"] != s)
            || query.filter("actor").is_some_and(|s| {
                !item["actor"]
                    .as_object()
                    .expect("actor")
                    .values()
                    .any(|v| v.as_str() == Some(s))
            })
        {
            continue;
        }
        values.push(item);
    }
    Ok(values)
}
pub(crate) async fn audit(
    AxumState(state): AxumState<Arc<State>>,
    principal: Principal,
    Query(query): Query<ListQuery>,
) -> Result<Json<Value>> {
    page(
        audit_items(&state, &principal, &query).await?,
        &query,
        &["id", "at", "type", "device_id"],
        "at",
    )
}
pub(crate) async fn export(
    AxumState(state): AxumState<Arc<State>>,
    principal: Principal,
    Query(query): Query<ListQuery>,
) -> Result<impl IntoResponse> {
    if query.filter("format").is_some_and(|s| s != "csv") {
        return Err(Error::bad("Only CSV export is supported"));
    }
    let mut items = audit_items(&state, &principal, &query).await?;
    let mut all_query = ListQuery {
        limit: Some(200),
        cursor: None,
        sort: query.sort.clone(),
        order: query.order.clone(),
        filters: query.filters.clone(),
    };
    // Validate sorting once, then export all filtered rows in the same order.
    let _ = page(
        Vec::new(),
        &all_query,
        &["id", "at", "type", "device_id"],
        "at",
    )?;
    let mut sorted = Vec::with_capacity(items.len());
    while !items.is_empty() {
        let Json(result) = page(
            items.clone(),
            &all_query,
            &["id", "at", "type", "device_id"],
            "at",
        )?;
        let current = result["items"].as_array().expect("page");
        sorted.extend(current.iter().cloned());
        if let Some(cursor) = result["next_cursor"].as_str() {
            all_query.cursor = Some(cursor.into());
        } else {
            items.clear();
        }
    }
    let mut csv = String::from("\u{feff}id,at,type,actor,device_id,detail\r\n");
    for item in sorted {
        let row = [
            item["id"].as_str().unwrap_or_default().to_string(),
            item["at"].as_str().unwrap_or_default().to_string(),
            item["type"].as_str().unwrap_or_default().to_string(),
            item["actor"].to_string(),
            item["device_id"].as_str().unwrap_or_default().to_string(),
            item["detail"].to_string(),
        ];
        csv.push_str(
            &row.iter()
                .map(|s| csv_cell(s))
                .collect::<Vec<_>>()
                .join(","),
        );
        csv.push_str("\r\n");
    }
    Ok((
        [
            (header::CONTENT_TYPE, "text/csv; charset=utf-8"),
            (
                header::CONTENT_DISPOSITION,
                "attachment; filename=\"audit.csv\"",
            ),
        ],
        csv,
    ))
}
pub(super) fn csv_cell(s: &str) -> String {
    let safe =
        if s.trim_start().starts_with(['=', '+', '-', '@']) || s.starts_with(['\t', '\r', '\n']) {
            format!("'{s}")
        } else {
            s.into()
        };
    format!("\"{}\"", safe.replace('"', "\"\""))
}

pub(crate) async fn stats(
    AxumState(state): AxumState<Arc<State>>,
    principal: Principal,
) -> Result<Json<Value>> {
    principal.require("devices:read")?;
    principal.require("sessions:read")?;
    let rows = sqlx::query(
        "SELECT id, owner_id, pubkey FROM devices WHERE tenant_id = ? AND controller_only = 0",
    )
    .bind(&principal.tenant_id)
    .fetch_all(&state.store.pool)
    .await?;
    let devices: HashMap<&str, &[u8]> = rows
        .iter()
        .filter(|r| principal.device(r.get("id"), r.get("owner_id")).is_ok())
        .map(|r| (r.get("id"), r.get("pubkey")))
        .collect();
    let online = state
        .online
        .lock()
        .await
        .values()
        .filter(|device| {
            !device.controller_only
                && devices.get(device.id.as_str()) == Some(&device.key.as_bytes().as_slice())
        })
        .count();
    let sessions =
        sqlx::query("SELECT device_id,controller_user_id FROM sessions WHERE tenant_id = ? AND ended_at IS NULL")
            .bind(&principal.tenant_id)
            .fetch_all(&state.store.pool)
            .await?;
    let active = sessions
        .iter()
        .filter(|r| {
            devices.contains_key(r.get::<&str, _>("device_id"))
                || (!principal.is_admin()
                    && r.get::<Option<&str>, _>("controller_user_id") == Some(&principal.user_id))
        })
        .count();
    let users: i64 = if principal.is_admin() {
        sqlx::query_scalar("SELECT COUNT(*) FROM users WHERE tenant_id = ?")
            .bind(&principal.tenant_id)
            .fetch_one(&state.store.pool)
            .await?
    } else {
        1
    };
    Ok(Json(
        json!({"devices_total":devices.len(),"devices_online":online,"sessions_active":active,"users_total":users}),
    ))
}

#[cfg(test)]
mod tests;
