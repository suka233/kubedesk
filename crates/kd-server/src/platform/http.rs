use std::{fmt::Write, net::IpAddr, sync::Arc};

use axum::{
    Json, Router,
    extract::{DefaultBodyLimit, Path, Query, State as AxumState},
    http::{StatusCode, header},
    response::IntoResponse,
    routing::{any_service, get, post},
};
use base64::{Engine, prelude::BASE64_URL_SAFE_NO_PAD};
use serde::Deserialize;
use serde_json::{Value, json};
use sqlx::{Connection, Row, sqlite::SqliteRow};

use crate::{
    State,
    api::{
        Error, ListQuery, Result, activity, devices, hash, now, optional_stamp, parse_stamp, stamp,
    },
};

use super::{
    CONNECT_RESULTS, Operation, REGISTRATION_RESULTS, append, bans, event_value, limits::Limits,
};

pub(crate) fn router(state: &Arc<State>) -> Router<Arc<State>> {
    [
        ("/overview", get(overview)),
        ("/devices", get(device_list)),
        ("/devices/{id}", get(device)),
        ("/sessions", get(sessions)),
        ("/sessions/{id}/terminate", post(terminate)),
        ("/bans", get(bans::list).post(bans::create)),
        ("/bans/{id}/revoke", post(bans::revoke)),
        ("/limits", get(limits).put(update_limits)),
        ("/events", get(events)),
        ("/metrics", get(metrics)),
    ]
    .into_iter()
    .fold(Router::new(), |router, (path, methods)| {
        // Authenticate before a method router can expose its Allow header.
        router.route(path, any_service(methods.with_state(state.clone())))
    })
    .fallback(|| async { Error::route_not_found() })
    .layer(DefaultBodyLimit::max(64 * 1024))
}

pub(super) struct Page {
    limit: usize,
    cursor: Option<(i64, String)>,
    scope: String,
}

impl Page {
    pub fn new(query: &ListQuery, kind: &str) -> Result<Self> {
        let limit = query.limit.unwrap_or(50);
        if !(1..=500).contains(&limit) {
            return Err(Error::bad("limit must be between 1 and 500"));
        }
        let scope =
            hash(&serde_json::to_string(&(kind, &query.filters)).expect("serializable filters"));
        let cursor = query
            .cursor
            .as_deref()
            .map(|cursor| {
                let (at, id, scope_in_cursor): (i64, String, String) = BASE64_URL_SAFE_NO_PAD
                    .decode(cursor)
                    .ok()
                    .and_then(|bytes| serde_json::from_slice(&bytes).ok())
                    .ok_or_else(|| Error::bad("Invalid cursor"))?;
                if scope != scope_in_cursor {
                    return Err(Error::bad("Cursor does not match query"));
                }
                Ok((at, id))
            })
            .transpose()?;
        Ok(Self {
            limit,
            cursor,
            scope,
        })
    }

    pub fn at(&self) -> i64 {
        self.cursor.as_ref().map_or(i64::MAX, |(at, _)| *at)
    }

    pub fn id(&self) -> &str {
        self.cursor.as_ref().map_or("", |(_, id)| id.as_str())
    }

    pub fn fetch_limit(&self) -> i64 {
        (self.limit + 1) as i64
    }

    pub fn response(&self, mut items: Vec<(i64, Value)>) -> Json<Value> {
        let next_cursor = if items.len() > self.limit {
            items.truncate(self.limit);
            let (at, last) = items.last().expect("nonempty page");
            Some(BASE64_URL_SAFE_NO_PAD.encode(
                serde_json::to_vec(&(*at, &last["id"], &self.scope)).expect("serializable cursor"),
            ))
        } else {
            None
        };
        let items = items
            .into_iter()
            .map(|(_, value)| value)
            .collect::<Vec<_>>();
        Json(json!({"items": items, "next_cursor": next_cursor}))
    }
}

fn device_address(row: &SqliteRow, online: Option<&crate::OnlineDevice>) -> (bool, Option<IpAddr>) {
    let online =
        online.filter(|device| device.key.as_bytes().as_slice() == row.get::<&[u8], _>("pubkey"));
    let ip = match online {
        Some(device) => device.ip(),
        None => row
            .get::<Option<&str>, _>("last_ip")
            .and_then(|ip| ip.parse().ok()),
    };
    (online.is_some(), ip)
}

fn device_value(
    row: &SqliteRow,
    online: bool,
    ip: Option<IpAddr>,
    blocked: Option<Value>,
) -> Value {
    let owner = row
        .get::<Option<&str>, _>("owner_account_id")
        .map(|id| json!({"id": id, "username": row.get::<&str, _>("owner_username")}));
    json!({
        "id": row.get::<&str, _>("id"),
        "tenant_id": row.get::<&str, _>("tenant_id"),
        "name": row.get::<&str, _>("name"),
        "platform": devices::platform(row.get("platform")).unwrap_or("unknown"),
        "app_version": row.get::<&str, _>("app_version"),
        "os_version": row.get::<&str, _>("os_version"),
        "controller_only": row.get::<bool, _>("controller_only"),
        "created_at": stamp(row.get("created_at")),
        "last_seen_at": stamp(row.get("last_seen_at")),
        "online": online,
        "ip": ip,
        "owner": owner,
        "blocked": blocked,
    })
}

async fn device_list(
    AxumState(state): AxumState<Arc<State>>,
    Query(query): Query<ListQuery>,
) -> Result<Json<Value>> {
    let online_filter = query.boolean("online")?;
    let text = query.filter("q").map(str::to_lowercase);
    let address = text
        .as_deref()
        .and_then(|q| q.parse::<IpAddr>().ok())
        .map(|ip| ip.to_canonical());
    let page = Page::new(&query, "devices")?;
    let mut cursor = (page.at(), page.id().to_owned());
    let mut items = Vec::new();
    let fetch = page.fetch_limit();
    let runtime = state
        .platform
        .as_ref()
        .expect("authorized platform request");
    loop {
        let rows = sqlx::query(
            "SELECT d.*, u.id AS owner_account_id, u.username AS owner_username FROM devices d
             LEFT JOIN users u ON u.id = d.owner_id AND u.tenant_id = d.tenant_id
             WHERE (d.last_seen_at, d.id) < (?, ?) ORDER BY d.last_seen_at DESC, d.id DESC LIMIT ?",
        )
        .bind(cursor.0)
        .bind(&cursor.1)
        .bind(fetch)
        .fetch_all(&state.store.pool)
        .await?;
        let bans = runtime.bans.read().await;
        let devices = state.online.lock().await;
        let at = now();
        for row in &rows {
            let id = row.get::<&str, _>("id");
            let (online, ip) = device_address(row, devices.get(id));
            if online_filter.is_some_and(|expected| expected != online)
                || text.as_deref().is_some_and(|text| {
                    !id.starts_with(text)
                        && !row.get::<&str, _>("name").to_lowercase().contains(text)
                        && address.zip(ip).is_none_or(|(a, b)| a != b)
                })
            {
                continue;
            }
            items.push((
                row.get("last_seen_at"),
                device_value(row, online, ip, bans.summary(id, ip, at)),
            ));
            if items.len() > page.limit {
                break;
            }
        }
        if items.len() > page.limit || rows.len() < fetch as usize {
            return Ok(page.response(items));
        }
        let last = rows.last().expect("full batch");
        cursor = (last.get("last_seen_at"), last.get("id"));
    }
}

async fn device(
    AxumState(state): AxumState<Arc<State>>,
    Path(id): Path<String>,
) -> Result<Json<Value>> {
    let id = id.to_ascii_lowercase();
    let row = sqlx::query("SELECT d.*, u.id AS owner_account_id, u.username AS owner_username FROM devices d
                           LEFT JOIN users u ON u.id = d.owner_id AND u.tenant_id = d.tenant_id WHERE d.id = ?")
        .bind(&id)
        .fetch_optional(&state.store.pool)
        .await?
        .ok_or_else(Error::missing)?;
    let runtime = state
        .platform
        .as_ref()
        .expect("authorized platform request");
    let (online, ip, blocked) = {
        let bans = runtime.bans.read().await;
        let devices = state.online.lock().await;
        let (online, ip) = device_address(&row, devices.get(&id));
        (online, ip, bans.summary(&id, ip, now()))
    };
    let rows = sqlx::query(
        "SELECT s.*, u.id AS account_id, u.username FROM sessions s LEFT JOIN users u ON u.id = s.controller_user_id
         WHERE s.device_id = ?1 OR s.controller_device_id = ?1 ORDER BY s.started_at DESC, s.id DESC LIMIT 50",
    )
    .bind(id)
    .fetch_all(&state.store.pool)
    .await?;
    let sessions = state.sessions.lock().await;
    let recent = rows
        .iter()
        .map(|row| session_value(row, &sessions.links))
        .collect::<Vec<_>>();
    let mut device = device_value(&row, online, ip, blocked);
    device["recent_sessions"] = json!(recent);
    Ok(Json(device))
}

fn session_value(
    row: &SqliteRow,
    links: &std::collections::HashMap<String, crate::SessionLinks>,
) -> Value {
    use std::sync::atomic::Ordering;

    let id = row.get::<&str, _>("id");
    let path = row.get::<&str, _>("path");
    let ended = row.get::<Option<i64>, _>("ended_at");
    let bytes = if path == "relay" {
        let stored = row.get::<i64, _>("bytes") as u64;
        if ended.is_none() {
            links.get(id).map_or(stored, |link| {
                stored.max(link.bytes.load(Ordering::Relaxed))
            })
        } else {
            stored
        }
    } else {
        0
    };
    let user = row
        .get::<Option<&str>, _>("account_id")
        .map(|id| json!({"id": id, "username": row.get::<&str, _>("username")}));
    json!({
        "id": id,
        "tenant_id": row.get::<&str, _>("tenant_id"),
        "controller_device_id": row.get::<&str, _>("controller_device_id"),
        "controller_user": user,
        "device_id": row.get::<&str, _>("device_id"),
        "path": path,
        "confirmed": row.get::<bool, _>("confirmed"),
        "started_at": stamp(row.get("started_at")),
        "ended_at": optional_stamp(ended),
        "bytes": bytes,
        "controller_ip": row.get::<Option<&str>, _>("controller_ip"),
        "device_ip": row.get::<Option<&str>, _>("device_ip"),
    })
}

async fn sessions(
    AxumState(state): AxumState<Arc<State>>,
    Query(query): Query<ListQuery>,
) -> Result<Json<Value>> {
    let active = query.boolean("active")?;
    let device = query.filter("device").map(str::to_ascii_lowercase);
    let controller = query.filter("controller").map(str::to_ascii_lowercase);
    let ip = query
        .filter("ip")
        .map(|ip| {
            ip.parse::<IpAddr>()
                .map(|ip| ip.to_canonical().to_string())
                .map_err(|_| Error::bad("Expected an IP address"))
        })
        .transpose()?;
    let since = query.filter("since").map(parse_stamp).transpose()?;
    let page = Page::new(&query, "sessions")?;
    let rows = sqlx::query(
        "SELECT s.*, u.id AS account_id, u.username FROM sessions s LEFT JOIN users u ON u.id = s.controller_user_id
         WHERE (?1 IS NULL OR (s.ended_at IS NULL) = ?1)
         AND (?2 IS NULL OR s.device_id = ?2) AND (?3 IS NULL OR s.controller_device_id = ?3)
         AND (?4 IS NULL OR s.controller_ip = ?4 OR s.device_ip = ?4)
         AND (?5 IS NULL OR s.started_at >= ?5)
         AND (s.started_at, s.id) < (?6, ?7)
         ORDER BY s.started_at DESC, s.id DESC LIMIT ?8",
    )
    .bind(active)
    .bind(device)
    .bind(controller)
    .bind(ip)
    .bind(since)
    .bind(page.at())
    .bind(page.id())
    .bind(page.fetch_limit())
    .fetch_all(&state.store.pool)
    .await?;
    let sessions = state.sessions.lock().await;
    let items = rows
        .iter()
        .map(|row| (row.get("started_at"), session_value(row, &sessions.links)))
        .collect();
    Ok(page.response(items))
}

async fn terminate(
    AxumState(state): AxumState<Arc<State>>,
    Path(id): Path<String>,
    Json(body): Json<Operation>,
) -> Result<StatusCode> {
    tokio::spawn(async move { activity::terminate_platform(&state, &id, Some(&body)).await })
        .await
        .map_err(anyhow::Error::from)??;
    Ok(StatusCode::NO_CONTENT)
}

async fn limits(AxumState(state): AxumState<Arc<State>>) -> Json<Limits> {
    let runtime = state
        .platform
        .as_ref()
        .expect("authorized platform request");
    Json(runtime.traffic().limits)
}

#[derive(Deserialize)]
struct UpdateLimits {
    #[serde(flatten)]
    limits: Limits,
    actor: String,
}

async fn update_limits(
    AxumState(state): AxumState<Arc<State>>,
    Json(body): Json<UpdateLimits>,
) -> Result<Json<Limits>> {
    tokio::spawn(async move {
        let runtime = state
            .platform
            .as_ref()
            .expect("authorized platform request");
        // Keep the writer until the replacement is also visible to admission checks.
        let mut conn = state.store.pool.acquire().await?;
        let mut tx = conn.begin().await?;
        let mut event = json!(body.limits);
        sqlx::query(
            "INSERT INTO settings (id, tenant_id, value) VALUES ('platform_limits', NULL, ?)
             ON CONFLICT (id) DO UPDATE SET value = excluded.value",
        )
        .bind(event.to_string())
        .execute(&mut *tx)
        .await?;
        event["actor"] = json!(body.actor);
        append(&mut tx, "limits.update", event).await?;
        tx.commit().await?;
        runtime.traffic().limits = body.limits;
        runtime
            .session_rate
            .send_replace(body.limits.relay_bytes_per_second_per_session);
        Ok(Json(body.limits))
    })
    .await
    .map_err(anyhow::Error::from)?
}

#[derive(Deserialize)]
struct EventsQuery {
    #[serde(default)]
    after: u64,
    limit: Option<usize>,
}

async fn events(
    AxumState(state): AxumState<Arc<State>>,
    Query(query): Query<EventsQuery>,
) -> Result<Json<Value>> {
    let limit = query.limit.unwrap_or(500);
    if !(1..=1000).contains(&limit) {
        return Err(Error::bad("limit must be between 1 and 1000"));
    }
    let after = i64::try_from(query.after).map_err(|_| Error::bad("Invalid event sequence"))?;
    let mut tx = state.store.pool.begin().await?;
    let (oldest, pruned) = sqlx::query_as::<_, (i64, i64)>(
        "SELECT COALESCE((SELECT MIN(seq) FROM platform_events), 0),
                COALESCE((SELECT CAST(value AS INTEGER) FROM settings WHERE id = 'platform_event_pruned'), 0)",
    )
    .fetch_one(&mut *tx)
    .await?;
    let rows = sqlx::query(
        "SELECT seq, at, type, detail FROM platform_events WHERE seq > ? ORDER BY seq LIMIT ?",
    )
    .bind(after)
    .bind(limit as i64)
    .fetch_all(&mut *tx)
    .await?;
    tx.commit().await?;
    let next_after = rows.last().map_or(after, |row| row.get("seq"));
    let items = rows
        .iter()
        .map(|row| {
            event_value(
                row.get("seq"),
                row.get("at"),
                row.get("type"),
                row.get("detail"),
            )
        })
        .collect::<Vec<_>>();
    Ok(Json(
        json!({"items": items, "next_after": next_after, "oldest": oldest, "gap": pruned > after}),
    ))
}

struct Gauges {
    devices: u64,
    controllers: u64,
    sessions: [u64; 3],
}

async fn gauges(state: &State) -> Result<Gauges> {
    let online = state.online.lock().await;
    let controllers = online
        .values()
        .filter(|device| device.controller_only)
        .count() as u64;
    let devices = online.len() as u64 - controllers;
    drop(online);
    let rows = sqlx::query_as::<_, (String, i64)>(
        "SELECT CASE WHEN confirmed = 0 THEN 'pending' ELSE path END AS active_path, COUNT(*)
         FROM sessions WHERE ended_at IS NULL GROUP BY active_path",
    )
    .fetch_all(&state.store.pool)
    .await?;
    let mut sessions = [0; 3];
    for (path, count) in rows {
        let index = match path.as_str() {
            "direct" => 0,
            "relay" => 1,
            _ => 2,
        };
        sessions[index] = count as u64;
    }
    Ok(Gauges {
        devices,
        controllers,
        sessions,
    })
}

async fn overview(AxumState(state): AxumState<Arc<State>>) -> Result<Json<Value>> {
    let runtime = state
        .platform
        .as_ref()
        .expect("authorized platform request");
    let Gauges {
        devices,
        controllers,
        sessions: [direct, relay, pending],
    } = gauges(&state).await?;
    Ok(Json(json!({
        "at": stamp(now()),
        "started_at": stamp(runtime.started_at),
        "version": env!("CARGO_PKG_VERSION"),
        "online": {"devices": devices, "controllers": controllers},
        "sessions": {"direct": direct, "relay": relay, "pending": pending},
        "relay_bytes_per_second": runtime.relay.bytes_per_second(),
        "totals": runtime.totals(),
    })))
}

fn metric(
    out: &mut String,
    name: &str,
    kind: &str,
    label: Option<(&str, &[&str])>,
    values: &[u64],
) {
    writeln!(out, "# TYPE kubedesk_{name} {kind}").expect("string write");
    if let Some((key, labels)) = label {
        for (value, label) in values.iter().zip(labels) {
            writeln!(out, "kubedesk_{name}{{{key}=\"{label}\"}} {value}").expect("string write");
        }
    } else {
        writeln!(out, "kubedesk_{name} {}", values[0]).expect("string write");
    }
}

async fn metrics(AxumState(state): AxumState<Arc<State>>) -> Result<impl IntoResponse> {
    let runtime = state
        .platform
        .as_ref()
        .expect("authorized platform request");
    let gauges = gauges(&state).await?;
    let bans = runtime
        .bans
        .read()
        .await
        .active_counts(now())
        .map(|n| n as u64);
    let mut out = String::new();
    metric(&mut out, "online_devices", "gauge", None, &[gauges.devices]);
    metric(
        &mut out,
        "online_controllers",
        "gauge",
        None,
        &[gauges.controllers],
    );
    metric(
        &mut out,
        "active_sessions",
        "gauge",
        Some(("path", &["direct", "relay", "pending"])),
        &gauges.sessions,
    );
    metric(
        &mut out,
        "relay_bytes_total",
        "counter",
        None,
        &[runtime.relay.total()],
    );
    metric(
        &mut out,
        "registrations_total",
        "counter",
        Some(("result", &REGISTRATION_RESULTS)),
        &runtime.registration_totals(),
    );
    metric(
        &mut out,
        "connects_total",
        "counter",
        Some(("result", &CONNECT_RESULTS)),
        &runtime.connect_totals(),
    );
    metric(
        &mut out,
        "active_bans",
        "gauge",
        Some(("kind", &["device", "ip"])),
        &bans,
    );
    Ok((
        [(
            header::CONTENT_TYPE,
            "text/plain; version=0.0.4; charset=utf-8",
        )],
        out,
    ))
}
