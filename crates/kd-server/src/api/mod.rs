use std::{collections::BTreeMap, sync::Arc};

use axum::{
    Json,
    http::{StatusCode, header},
    response::{IntoResponse, Response},
};
use base64::{Engine, prelude::BASE64_URL_SAFE_NO_PAD};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use time::{OffsetDateTime, format_description::well_known::Rfc3339};

use crate::State;

pub(crate) mod accounts;
pub(crate) mod activity;
pub(crate) mod auth;
pub(crate) mod catalog;
pub(crate) mod devices;
pub(crate) mod integrations;
pub(crate) mod policy;

pub(crate) type Result<T> = std::result::Result<T, Error>;

#[derive(Debug, thiserror::Error)]
#[error("{message}")]
pub(crate) struct Error {
    status: StatusCode,
    code: &'static str,
    message: String,
    retry_after: Option<u32>,
    captcha_url: Option<&'static str>,
}

impl Error {
    pub fn new(status: StatusCode, code: &'static str, message: impl Into<String>) -> Self {
        Self {
            status,
            code,
            message: message.into(),
            retry_after: None,
            captcha_url: None,
        }
    }
    pub fn bad(message: impl Into<String>) -> Self {
        Self::new(StatusCode::BAD_REQUEST, "invalid_request", message)
    }
    pub fn unauthorized() -> Self {
        Self::new(
            StatusCode::UNAUTHORIZED,
            "unauthenticated",
            "A valid bearer token is required",
        )
    }
    pub fn forbidden() -> Self {
        Self::new(StatusCode::FORBIDDEN, "forbidden", "Permission denied")
    }
    pub fn missing() -> Self {
        Self::new(StatusCode::NOT_FOUND, "not_found", "Resource not found")
    }
    pub fn route_not_found() -> Self {
        Self::new(StatusCode::NOT_FOUND, "not_found", "Not Found")
    }
    pub fn conflict(message: impl Into<String>) -> Self {
        Self::new(StatusCode::CONFLICT, "conflict", message)
    }
}

impl IntoResponse for Error {
    fn into_response(self) -> Response {
        let mut detail = json!({"code": self.code, "message": self.message});
        if let Some(seconds) = self.retry_after {
            detail["retry_after"] = json!(seconds);
        }
        if let Some(url) = self.captcha_url {
            detail["captcha_url"] = json!(url);
        }
        let mut response = (self.status, Json(json!({"error":detail}))).into_response();
        if let Some(seconds) = self.retry_after {
            response
                .headers_mut()
                .insert(header::RETRY_AFTER, seconds.into());
        }
        response
    }
}

impl From<sqlx::Error> for Error {
    fn from(error: sqlx::Error) -> Self {
        if let sqlx::Error::Database(db) = &error {
            if db.is_unique_violation() {
                return Self::conflict("Resource already exists");
            }
            if db.is_foreign_key_violation() {
                return Self::bad("Referenced resource does not exist");
            }
        }
        tracing::error!(%error, "database operation failed");
        Self::new(
            StatusCode::INTERNAL_SERVER_ERROR,
            "internal_error",
            "Database operation failed",
        )
    }
}

impl From<anyhow::Error> for Error {
    fn from(error: anyhow::Error) -> Self {
        tracing::error!(%error, "server operation failed");
        Self::new(
            StatusCode::INTERNAL_SERVER_ERROR,
            "internal_error",
            "Server operation failed",
        )
    }
}

pub(crate) fn now() -> i64 {
    (OffsetDateTime::now_utc().unix_timestamp_nanos() / 1_000_000) as i64
}
pub(crate) fn stamp(ms: i64) -> String {
    OffsetDateTime::from_unix_timestamp_nanos(i128::from(ms) * 1_000_000)
        .expect("database timestamp in range")
        .format(
            &time::format_description::parse_borrowed::<2>(
                "[year]-[month]-[day]T[hour]:[minute]:[second].[subsecond digits:3]Z",
            )
            .expect("timestamp format"),
        )
        .expect("UTC timestamp")
}
pub(crate) fn optional_stamp(ms: Option<i64>) -> Option<String> {
    ms.map(stamp)
}
pub(crate) fn parse_stamp(s: &str) -> Result<i64> {
    OffsetDateTime::parse(s, &Rfc3339)
        .map(|t| (t.unix_timestamp_nanos() / 1_000_000) as i64)
        .map_err(|_| Error::bad("Expected an RFC 3339 timestamp"))
}
pub(crate) fn random(bytes: usize) -> anyhow::Result<String> {
    let mut data = vec![0; bytes];
    getrandom::getrandom(&mut data).map_err(|_| anyhow::anyhow!("random source unavailable"))?;
    Ok(BASE64_URL_SAFE_NO_PAD.encode(data))
}
pub(crate) fn hash(value: &str) -> String {
    BASE64_URL_SAFE_NO_PAD
        .encode(ring::digest::digest(&ring::digest::SHA256, value.as_bytes()).as_ref())
}
pub(crate) fn text(value: &str, max: usize) -> Result<()> {
    if value.trim().is_empty() || value.len() > max || value.chars().any(char::is_control) {
        return Err(Error::bad("Invalid text length or control character"));
    }
    Ok(())
}
pub(crate) fn tags(values: &[String]) -> Result<()> {
    if values.len() > 64 {
        return Err(Error::bad("Too many tags"));
    }
    for value in values {
        text(value, 64)?;
    }
    Ok(())
}
pub(crate) fn decode_json(s: &str) -> Value {
    serde_json::from_str(s).expect("server-written JSON")
}

#[derive(Default, Deserialize)]
pub(crate) struct ListQuery {
    pub limit: Option<usize>,
    pub cursor: Option<String>,
    pub sort: Option<String>,
    pub order: Option<String>,
    #[serde(flatten)]
    pub filters: BTreeMap<String, String>,
}
impl ListQuery {
    pub fn filter(&self, key: &str) -> Option<&str> {
        self.filters
            .get(key)
            .filter(|s| !s.is_empty())
            .map(String::as_str)
    }
    pub fn boolean(&self, key: &str) -> Result<Option<bool>> {
        self.filter(key)
            .map(|value| match value {
                "true" => Ok(true),
                "false" => Ok(false),
                _ => Err(Error::bad("Expected true or false")),
            })
            .transpose()
    }
}

#[derive(Deserialize, Serialize)]
struct Cursor {
    sort: String,
    order: String,
    filters: String,
    value: Value,
    id: String,
}

pub(crate) fn page(
    mut items: Vec<Value>,
    query: &ListQuery,
    fields: &[&str],
    default: &str,
) -> Result<Json<Value>> {
    let limit = query.limit.unwrap_or(50);
    if !(1..=200).contains(&limit) {
        return Err(Error::bad("limit must be between 1 and 200"));
    }
    let sort = query.sort.as_deref().unwrap_or(default);
    let order = query.order.as_deref().unwrap_or(
        if matches!(default, "at" | "started_at" | "created_at") {
            "desc"
        } else {
            "asc"
        },
    );
    if !fields.contains(&sort) || !matches!(order, "asc" | "desc") {
        return Err(Error::bad("Unsupported sort or order"));
    }
    let filters = hash(&serde_json::to_string(&query.filters).expect("serializable filters"));
    let compare = |a: &Value, aid: &str, b: &Value, bid: &str| {
        let primary = match (a.as_i64(), b.as_i64()) {
            (Some(a), Some(b)) => a.cmp(&b),
            _ => a
                .as_str()
                .map(str::to_lowercase)
                .cmp(&b.as_str().map(str::to_lowercase))
                .then_with(|| a.to_string().cmp(&b.to_string())),
        };
        let cmp = primary.then_with(|| aid.cmp(bid));
        if order == "desc" { cmp.reverse() } else { cmp }
    };
    items.sort_by(|a, b| {
        compare(
            &a[sort],
            a["id"].as_str().unwrap_or_default(),
            &b[sort],
            b["id"].as_str().unwrap_or_default(),
        )
    });
    if let Some(raw) = &query.cursor {
        let cursor: Cursor = BASE64_URL_SAFE_NO_PAD
            .decode(raw)
            .ok()
            .and_then(|bytes| serde_json::from_slice(&bytes).ok())
            .ok_or_else(|| Error::bad("Invalid cursor"))?;
        if cursor.sort != sort || cursor.order != order || cursor.filters != filters {
            return Err(Error::bad("Cursor does not match query"));
        }
        items.retain(|item| {
            compare(
                &item[sort],
                item["id"].as_str().unwrap_or_default(),
                &cursor.value,
                &cursor.id,
            )
            .is_gt()
        });
    }
    let more = items.len() > limit;
    items.truncate(limit);
    let next_cursor = if more {
        let last = items.last().expect("nonempty page");
        Some(
            BASE64_URL_SAFE_NO_PAD.encode(
                serde_json::to_vec(&Cursor {
                    sort: sort.into(),
                    order: order.into(),
                    filters,
                    value: last[sort].clone(),
                    id: last["id"].as_str().unwrap_or_default().into(),
                })
                .expect("serializable cursor"),
            ),
        )
    } else {
        None
    };
    Ok(Json(json!({"items":items,"next_cursor":next_cursor})))
}

pub(crate) async fn admin_action(
    state: &Arc<State>,
    actor: &auth::Principal,
    action: &str,
    id: &str,
) -> Result<()> {
    state
        .audit(
            &actor.tenant_id,
            "admin_action",
            actor.actor(),
            action.starts_with("device_").then_some(id),
            json!({"action":action,"id":id,"ip":actor.client.ip}),
        )
        .await?;
    Ok(())
}
