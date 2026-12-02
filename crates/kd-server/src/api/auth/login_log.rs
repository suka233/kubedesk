use std::{net::IpAddr, sync::Arc};

use axum::{
    Json,
    body::Body,
    extract::{Query, State as AxumState},
    http::{HeaderMap, header},
};
use base64::{Engine, prelude::BASE64_URL_SAFE_NO_PAD};
use futures::{StreamExt, stream};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use sqlx::{QueryBuilder, Sqlite, SqliteConnection, SqlitePool};

use super::Principal;
use crate::{
    State,
    api::{Error, Result, activity::csv_cell, now, parse_stamp, random, stamp},
    client_address::ClientAddress,
};

#[derive(Clone, Copy)]
pub(super) struct LoginSource<'a> {
    pub ip: Option<IpAddr>,
    pub user_agent: Option<&'a str>,
}

impl<'a> LoginSource<'a> {
    pub fn new(client: ClientAddress, headers: &'a HeaderMap) -> Self {
        Self {
            ip: client.ip,
            user_agent: headers
                .get(header::USER_AGENT)
                .and_then(|value| value.to_str().ok())
                .map(|value| &value[..value.len().min(512)]),
        }
    }
}

pub(super) struct LoginLog<'a> {
    pub tenant_id: &'a str,
    pub username: Option<&'a str>,
    pub user_id: Option<&'a str>,
    pub source: LoginSource<'a>,
}

impl LoginLog<'_> {
    pub async fn record(
        &self,
        conn: &mut SqliteConnection,
        method: &str,
        result: &str,
        reason: Option<&str>,
    ) -> Result<()> {
        self.write(conn, method, result, reason, None).await
    }

    pub async fn external_success(&self, pool: &SqlitePool, token_hash: &str) -> Result<()> {
        let recorded: bool = sqlx::query_scalar(
            "SELECT EXISTS (SELECT 1 FROM login_events WHERE external_token_hash = ?)",
        )
        .bind(token_hash)
        .fetch_one(pool)
        .await?;
        if !recorded {
            self.write(
                &mut *pool.acquire().await?,
                "external",
                "success",
                None,
                Some(token_hash),
            )
            .await?;
        }
        Ok(())
    }

    async fn write(
        &self,
        conn: &mut SqliteConnection,
        method: &str,
        result: &str,
        reason: Option<&str>,
        token_hash: Option<&str>,
    ) -> Result<()> {
        sqlx::query(
            "INSERT INTO login_events (id, tenant_id, at, username, user_id, ip, user_agent, method, result, reason, external_token_hash)
             VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?) ON CONFLICT(external_token_hash) DO NOTHING",
        )
        .bind(random(16)?)
        .bind(self.tenant_id)
        .bind(now())
        .bind(self.username.map(|name| &name[..name.floor_char_boundary(512)]))
        .bind(self.user_id)
        .bind(self.source.ip.map(|ip| ip.to_string()))
        .bind(self.source.user_agent)
        .bind(method)
        .bind(result)
        .bind(reason)
        .bind(token_hash)
        .execute(conn)
        .await?;
        Ok(())
    }
}

#[derive(sqlx::FromRow, Serialize)]
struct Entry {
    id: String,
    #[serde(serialize_with = "serialize_time")]
    at: i64,
    username: Option<String>,
    ip: Option<String>,
    user_agent: Option<String>,
    method: String,
    result: String,
    reason: Option<String>,
}

fn serialize_time<S: serde::Serializer>(
    at: &i64,
    serializer: S,
) -> std::result::Result<S::Ok, S::Error> {
    serializer.serialize_str(&stamp(*at))
}

#[derive(Deserialize)]
pub(crate) struct HistoryQuery {
    limit: Option<usize>,
}

pub(crate) async fn login_history(
    AxumState(state): AxumState<Arc<State>>,
    principal: Principal,
    Query(query): Query<HistoryQuery>,
) -> Result<Json<Value>> {
    if principal.agent_id.is_some() {
        return Err(Error::forbidden());
    }
    let rows: Vec<Entry> = sqlx::query_as(
        "SELECT id, at, username, ip, user_agent, method, result, reason
         FROM login_events WHERE tenant_id = ?1 AND user_id = ?2
         UNION ALL
         SELECT e.id, e.at, e.username, e.ip, e.user_agent, e.method, e.result, e.reason
         FROM users u JOIN login_events e ON e.tenant_id = u.tenant_id AND e.username = u.username
         WHERE u.tenant_id = ?1 AND u.id = ?2 AND e.at >= u.created_at AND e.user_id IS NULL
           AND e.method IN ('password', 'totp')
         ORDER BY at DESC, id DESC LIMIT ?3",
    )
    .bind(&principal.tenant_id)
    .bind(&principal.user_id)
    .bind(limit(query.limit, 20)?)
    .fetch_all(&state.store.pool)
    .await?;
    Ok(Json(json!({"items": rows})))
}

#[derive(Deserialize)]
pub(crate) struct LogQuery {
    username: Option<String>,
    ip: Option<IpAddr>,
    result: Option<String>,
    from: Option<String>,
    to: Option<String>,
    limit: Option<usize>,
    cursor: Option<String>,
    format: Option<String>,
}

struct Filter {
    username: Option<String>,
    ip: Option<String>,
    result: Option<String>,
    from: Option<i64>,
    to: Option<i64>,
}

impl Filter {
    fn parse(query: &LogQuery) -> Result<Self> {
        let from = query.from.as_deref().map(parse_stamp).transpose()?;
        let to = query.to.as_deref().map(parse_stamp).transpose()?;
        if from.zip(to).is_some_and(|(from, to)| from > to) {
            return Err(Error::bad("from must precede to"));
        }
        Ok(Self {
            username: query.username.clone(),
            ip: query.ip.map(|ip| ip.to_canonical().to_string()),
            result: query.result.clone(),
            from,
            to,
        })
    }
}

#[derive(Serialize, Deserialize)]
struct Cursor {
    at: i64,
    id: String,
}

impl From<&Entry> for Cursor {
    fn from(entry: &Entry) -> Self {
        Self {
            at: entry.at,
            id: entry.id.clone(),
        }
    }
}

fn limit(limit: Option<usize>, default: usize) -> Result<i64> {
    let limit = limit.unwrap_or(default);
    if !(1..=200).contains(&limit) {
        return Err(Error::bad("limit must be between 1 and 200"));
    }
    Ok(limit as i64)
}

async fn filtered(
    pool: &SqlitePool,
    tenant_id: &str,
    filter: &Filter,
    cursor: Option<&Cursor>,
    limit: i64,
) -> Result<Vec<Entry>> {
    let mut sql = QueryBuilder::<Sqlite>::new(
        "SELECT id, at, username, ip, user_agent, method, result, reason FROM login_events WHERE tenant_id = ",
    );
    sql.push_bind(tenant_id);
    if let Some(username) = &filter.username {
        sql.push(" AND username = ").push_bind(username);
    }
    if let Some(ip) = &filter.ip {
        sql.push(" AND ip = ").push_bind(ip);
    }
    if let Some(result) = &filter.result {
        sql.push(" AND result = ").push_bind(result);
    }
    if let Some(at) = filter.from {
        sql.push(" AND at >= ").push_bind(at);
    }
    if let Some(at) = filter.to {
        sql.push(" AND at <= ").push_bind(at);
    }
    if let Some(cursor) = cursor {
        sql.push(" AND (at, id) < (")
            .push_bind(cursor.at)
            .push(", ")
            .push_bind(&cursor.id)
            .push(")");
    }
    sql.push(" ORDER BY at DESC, id DESC LIMIT ")
        .push_bind(limit);
    Ok(sql.build_query_as().fetch_all(pool).await?)
}

pub(crate) async fn login_logs(
    AxumState(state): AxumState<Arc<State>>,
    principal: Principal,
    Query(query): Query<LogQuery>,
) -> Result<Json<Value>> {
    principal.admin()?;
    let filter = Filter::parse(&query)?;
    let cursor: Option<Cursor> = query
        .cursor
        .as_ref()
        .map(|value| {
            BASE64_URL_SAFE_NO_PAD
                .decode(value)
                .ok()
                .and_then(|bytes| serde_json::from_slice(&bytes).ok())
                .ok_or_else(|| Error::bad("Invalid cursor"))
        })
        .transpose()?;
    let limit = limit(query.limit, 50)?;
    let mut rows = filtered(
        &state.store.pool,
        &principal.tenant_id,
        &filter,
        cursor.as_ref(),
        limit + 1,
    )
    .await?;
    let next = if rows.len() > limit as usize {
        rows.pop();
        rows.last().map(|entry| {
            BASE64_URL_SAFE_NO_PAD
                .encode(serde_json::to_vec(&Cursor::from(entry)).expect("serializable cursor"))
        })
    } else {
        None
    };
    Ok(Json(json!({"items":rows,"next_cursor":next})))
}

pub(crate) async fn login_logs_export(
    AxumState(state): AxumState<Arc<State>>,
    principal: Principal,
    Query(query): Query<LogQuery>,
) -> Result<([(header::HeaderName, &'static str); 2], Body)> {
    principal.admin()?;
    if query
        .format
        .as_deref()
        .is_some_and(|format| format != "csv")
    {
        return Err(Error::bad("Only CSV export is supported"));
    }
    let mut filter = Filter::parse(&query)?;
    let started = now();
    filter.to = Some(filter.to.unwrap_or(started).min(started));
    let tenant = principal.tenant_id;
    let prefix = stream::once(async {
        Ok::<_, Error>(String::from(
            "\u{feff}id,at,username,ip,user_agent,method,result,reason\r\n",
        ))
    });
    let pages = stream::try_unfold(
        (state, tenant, filter, None),
        |(state, tenant, filter, cursor)| async move {
            let rows = filtered(&state.store.pool, &tenant, &filter, cursor.as_ref(), 200).await?;
            let Some(last) = rows.last() else {
                return Ok(None);
            };
            let next = Some(Cursor::from(last));
            let mut chunk = String::new();
            for row in rows {
                let time = stamp(row.at);
                let cells = [
                    &row.id,
                    &time,
                    row.username.as_deref().unwrap_or_default(),
                    row.ip.as_deref().unwrap_or_default(),
                    row.user_agent.as_deref().unwrap_or_default(),
                    &row.method,
                    &row.result,
                    row.reason.as_deref().unwrap_or_default(),
                ];
                chunk.push_str(&cells.map(csv_cell).join(","));
                chunk.push_str("\r\n");
            }
            Ok(Some((chunk, (state, tenant, filter, next))))
        },
    );
    Ok((
        [
            (header::CONTENT_TYPE, "text/csv; charset=utf-8"),
            (
                header::CONTENT_DISPOSITION,
                "attachment; filename=\"login-logs.csv\"",
            ),
        ],
        Body::from_stream(prefix.chain(pages)),
    ))
}
