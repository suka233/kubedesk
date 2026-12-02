use std::{collections::HashSet, net::IpAddr, sync::Arc};

use axum::{
    Json,
    extract::{Path, Query, State as AxumState},
    http::StatusCode,
    response::{IntoResponse, Response},
};
use ipnet::IpNet;
use serde::Deserialize;
use serde_json::{Value, json};
use sqlx::{Row, SqlitePool, sqlite::SqliteRow};

use crate::{
    State,
    api::{Error, ListQuery, Result, activity, now, optional_stamp, parse_stamp, random, stamp},
};

use super::{Operation, append, http::Page};

enum Target {
    Device(String),
    Ip(IpNet),
}

impl Target {
    fn parse(kind: &str, value: &str) -> Result<Self> {
        match kind {
            "device" => {
                kd_proto::validate_device_id(value).map_err(|_| Error::bad("Invalid device ID"))?;
                Ok(Self::Device(value.to_ascii_lowercase()))
            }
            "ip" => {
                let net = value
                    .parse::<IpNet>()
                    .or_else(|_| value.parse::<IpAddr>().map(IpNet::from))
                    .map_err(|_| Error::bad("Expected an IP address or CIDR"))?
                    .trunc();
                let net = match net {
                    IpNet::V6(net) if net.prefix_len() >= 96 => {
                        net.network().to_ipv4_mapped().map_or(IpNet::V6(net), |ip| {
                            IpNet::new(ip.into(), net.prefix_len() - 96)
                                .expect("IPv4 prefix length")
                        })
                    }
                    _ => net,
                };
                Ok(Self::Ip(net))
            }
            _ => Err(Error::bad("Expected device or ip ban kind")),
        }
    }

    fn kind(&self) -> &'static str {
        match self {
            Self::Device(_) => "device",
            Self::Ip(_) => "ip",
        }
    }

    fn value(&self) -> String {
        match self {
            Self::Device(id) => id.clone(),
            Self::Ip(net) => net.to_string(),
        }
    }

    fn matches(&self, device: &str, ip: Option<IpAddr>) -> bool {
        match self {
            Self::Device(id) => id == device,
            Self::Ip(net) => ip.is_some_and(|ip| net.contains(&ip)),
        }
    }
}

struct Ban {
    id: String,
    target: Target,
    reason: String,
    actor: String,
    created_at: i64,
    expires_at: Option<i64>,
    revoked_at: Option<i64>,
    revoked_by: Option<String>,
}

impl Ban {
    fn from_row(row: &SqliteRow) -> Self {
        Self {
            id: row.get("id"),
            target: Target::parse(row.get("kind"), row.get("value")).expect("stored ban target"),
            reason: row.get("reason"),
            actor: row.get("actor"),
            created_at: row.get("created_at"),
            expires_at: row.get("expires_at"),
            revoked_at: row.get("revoked_at"),
            revoked_by: row.get("revoked_by"),
        }
    }

    fn active(&self, at: i64) -> bool {
        self.revoked_at.is_none() && self.expires_at.is_none_or(|expires| expires > at)
    }

    fn value(&self) -> Value {
        json!({
            "id": self.id,
            "kind": self.target.kind(),
            "value": self.target.value(),
            "reason": self.reason,
            "actor": self.actor,
            "created_at": stamp(self.created_at),
            "expires_at": optional_stamp(self.expires_at),
            "revoked_at": optional_stamp(self.revoked_at),
            "revoked_by": self.revoked_by,
        })
    }
}

pub(crate) struct Bans(Vec<Ban>);

impl Bans {
    pub async fn load(pool: &SqlitePool) -> anyhow::Result<Self> {
        let rows = sqlx::query(
            "SELECT * FROM platform_bans WHERE revoked_at IS NULL
             AND (expires_at IS NULL OR expires_at > ?) ORDER BY created_at DESC, id DESC",
        )
        .bind(now())
        .fetch_all(pool)
        .await?;
        Ok(Self(rows.iter().map(Ban::from_row).collect()))
    }

    pub fn contains(&self, device: &str, ip: Option<IpAddr>, at: i64) -> bool {
        self.0
            .iter()
            .any(|ban| ban.active(at) && ban.target.matches(device, ip))
    }

    pub fn summary(&self, device: &str, ip: Option<IpAddr>, at: i64) -> Option<Value> {
        self.0
            .iter()
            .find(|ban| ban.active(at) && ban.target.matches(device, ip))
            .map(|ban| json!({"ban_id": ban.id, "expires_at": optional_stamp(ban.expires_at)}))
    }

    pub fn active_counts(&self, at: i64) -> [usize; 2] {
        let mut counts = [0, 0];
        for ban in self.0.iter().filter(|ban| ban.active(at)) {
            counts[usize::from(matches!(ban.target, Target::Ip(_)))] += 1;
        }
        counts
    }
}

pub(super) async fn list(
    AxumState(state): AxumState<Arc<State>>,
    Query(query): Query<ListQuery>,
) -> Result<Json<Value>> {
    let active = query.boolean("active")?.unwrap_or(false);
    let kind = query.filter("kind");
    if kind.is_some_and(|kind| !matches!(kind, "device" | "ip")) {
        return Err(Error::bad("Expected device or ip ban kind"));
    }
    let page = Page::new(&query, "bans")?;
    let rows = sqlx::query(
        "SELECT * FROM platform_bans
         WHERE (?1 IS NULL OR kind = ?1)
           AND (NOT ?2 OR (revoked_at IS NULL AND (expires_at IS NULL OR expires_at > ?3)))
           AND (created_at, id) < (?4, ?5)
         ORDER BY created_at DESC, id DESC LIMIT ?6",
    )
    .bind(kind)
    .bind(active)
    .bind(now())
    .bind(page.at())
    .bind(page.id())
    .bind(page.fetch_limit())
    .fetch_all(&state.store.pool)
    .await?;
    Ok(page.response(
        rows.iter()
            .map(|row| {
                let ban = Ban::from_row(row);
                (ban.created_at, ban.value())
            })
            .collect(),
    ))
}

#[derive(Deserialize)]
pub(super) struct Create {
    kind: String,
    value: String,
    #[serde(flatten)]
    operation: Operation,
    expires_at: Option<String>,
}

pub(super) async fn create(
    AxumState(state): AxumState<Arc<State>>,
    Json(body): Json<Create>,
) -> Result<Response> {
    let target = Target::parse(&body.kind, &body.value)?;
    let expires_at = body.expires_at.as_deref().map(parse_stamp).transpose()?;
    // Finish applying a committed ban even if the HTTP client disconnects.
    tokio::spawn(async move {
        let runtime = state
            .platform
            .as_ref()
            .expect("authorized platform request");
        let mut bans = runtime.bans.write().await;
        let created_at = now();
        if expires_at.is_some_and(|expires| expires <= created_at) {
            return Err(Error::bad("expires_at must be in the future"));
        }
        let mut tx = state.store.pool.begin().await?;
        let value = target.value();
        let previous: Option<String> = sqlx::query_scalar(
            "SELECT id FROM platform_bans WHERE kind = ? AND value = ? AND revoked_at IS NULL
             AND (expires_at IS NULL OR expires_at > ?)",
        )
        .bind(target.kind())
        .bind(&value)
        .bind(created_at)
        .fetch_optional(&mut *tx)
        .await?;
        if let Some(id) = previous {
            return Ok((StatusCode::CONFLICT, Json(json!({"error": {
                "code": "conflict", "message": "Subject already has an active ban", "ban_id": id,
            }}))).into_response());
        }
        let ban = Ban {
            id: random(16)?,
            target,
            reason: body.operation.reason,
            actor: body.operation.actor,
            created_at,
            expires_at,
            revoked_at: None,
            revoked_by: None,
        };
        sqlx::query(
            "INSERT INTO platform_bans (id, kind, value, reason, actor, created_at, expires_at)
             VALUES (?, ?, ?, ?, ?, ?, ?)",
        )
        .bind(&ban.id)
        .bind(ban.target.kind())
        .bind(value)
        .bind(&ban.reason)
        .bind(&ban.actor)
        .bind(created_at)
        .bind(expires_at)
        .execute(&mut *tx)
        .await?;
        let result = ban.value();
        append(&mut tx, "ban.create", result.clone()).await?;
        tx.commit().await?;
        bans.0.retain(|ban| ban.active(created_at));
        bans.0.insert(0, ban);
        if bans.0[0].active(now()) {
            enforce(&state, &bans.0[0].target).await?;
        }
        Ok((StatusCode::CREATED, Json(result)).into_response())
    })
    .await
    .map_err(anyhow::Error::from)?
}

async fn enforce(state: &Arc<State>, target: &Target) -> Result<()> {
    let key: Option<Vec<u8>> = match target {
        Target::Device(id) => {
            sqlx::query_scalar("SELECT pubkey FROM devices WHERE id = ?")
                .bind(id)
                .fetch_optional(&state.store.pool)
                .await?
        }
        Target::Ip(_) => None,
    };
    let affected: HashSet<u64> = state
        .online
        .lock()
        .await
        .values()
        .filter(|device| {
            target.matches(&device.id, device.ip())
                || key.as_deref() == Some(device.key.as_bytes().as_slice())
        })
        .map(|device| device.connection)
        .collect();
    let result = async {
        let rows = sqlx::query(
            "SELECT id, controller_device_id, device_id, controller_ip, device_ip,
                    controller_connection, device_connection
             FROM sessions WHERE ended_at IS NULL",
        )
        .fetch_all(&state.store.pool)
        .await?;
        let mut error = None;
        for row in rows {
            let matches = |id, ip, connection| {
                let ip = row
                    .get::<Option<&str>, _>(ip)
                    .and_then(|ip| ip.parse().ok());
                affected.contains(&(row.get::<i64, _>(connection) as u64))
                    || target.matches(row.get(id), ip)
            };
            if (matches(
                "controller_device_id",
                "controller_ip",
                "controller_connection",
            ) || matches("device_id", "device_ip", "device_connection"))
                && let Err(cause) = activity::terminate_platform(state, row.get("id"), None).await
            {
                error.get_or_insert(cause);
            }
        }
        error.map_or(Ok(()), Err)
    }
    .await;
    state.online.lock().await.retain(|_, device| {
        if affected.contains(&device.connection) {
            device.kick.send_replace(true);
            false
        } else {
            true
        }
    });
    result
}

pub(super) async fn revoke(
    AxumState(state): AxumState<Arc<State>>,
    Path(id): Path<String>,
    Json(body): Json<Operation>,
) -> Result<StatusCode> {
    tokio::spawn(async move {
        let runtime = state
            .platform
            .as_ref()
            .expect("authorized platform request");
        let mut bans = runtime.bans.write().await;
        let mut tx = state.store.pool.begin().await?;
        let row = sqlx::query("SELECT revoked_at FROM platform_bans WHERE id = ?")
            .bind(&id)
            .fetch_optional(&mut *tx)
            .await?
            .ok_or_else(Error::missing)?;
        if row.get::<Option<i64>, _>("revoked_at").is_none() {
            let revoked_at = now();
            sqlx::query("UPDATE platform_bans SET revoked_at = ?, revoked_by = ? WHERE id = ?")
                .bind(revoked_at)
                .bind(&body.actor)
                .bind(&id)
                .execute(&mut *tx)
                .await?;
            append(
                &mut tx,
                "ban.revoke",
                json!({"ban_id": id, "actor": body.actor, "reason": body.reason}),
            )
            .await?;
            tx.commit().await?;
            bans.0.retain(|ban| ban.id != id && ban.active(revoked_at));
        }
        Ok(StatusCode::NO_CONTENT)
    })
    .await
    .map_err(anyhow::Error::from)?
}
