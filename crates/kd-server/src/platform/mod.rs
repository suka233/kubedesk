use std::{
    path::Path,
    sync::{
        Arc, Mutex, MutexGuard,
        atomic::{AtomicU64, Ordering},
    },
    time::Duration,
};

use anyhow::{Context, Result, ensure};
use kd_proto::v1::{ConnectErrorCode, Register, RegisterStatus};
use ring::digest::{SHA256, digest};
use serde::Deserialize;
use serde_json::{Value, json};
use sqlx::{SqliteConnection, SqlitePool};
use subtle::ConstantTimeEq;
use tokio::{sync::RwLock, time::Instant};
use zeroize::Zeroizing;

use crate::{
    State,
    api::{self, now, stamp},
    db::Registration,
    relay::RateLimiter,
    retention::BATCH_SIZE,
};

mod bans;
pub(crate) mod http;
mod limits;

pub(crate) use bans::Bans;
use limits::{Limits, Traffic};

pub(crate) const REGISTRATION_RESULTS: [&str; 4] = ["ok", "rejected", "blocked", "rate_limited"];
pub(crate) const CONNECT_RESULTS: [&str; 7] = [
    "ok",
    "offline",
    "not_found",
    "rejected",
    "pending_approval",
    "blocked",
    "rate_limited",
];
const SESSION_RESULTS: [&str; 3] = ["direct", "relay", "unconfirmed"];
const RETENTION_MS: i64 = 7 * 24 * 60 * 60 * 1000;

#[derive(Deserialize)]
pub(crate) struct Operation {
    pub actor: String,
    pub reason: String,
}

pub(crate) struct Runtime {
    token: [u8; 32],
    pub bans: RwLock<Bans>,
    traffic: Mutex<Traffic>,
    pub started_at: i64,
    registrations: [AtomicU64; REGISTRATION_RESULTS.len()],
    connects: [AtomicU64; CONNECT_RESULTS.len()],
    sessions: [AtomicU64; SESSION_RESULTS.len()],
    pub relay: Arc<RelayTraffic>,
    pub aggregate_limit: Arc<RateLimiter>,
    pub session_rate: Arc<tokio::sync::watch::Sender<u64>>,
}

impl Runtime {
    pub async fn load(path: &Path, pool: &SqlitePool, aggregate_rate: u64) -> Result<Self> {
        let contents =
            Zeroizing::new(std::fs::read_to_string(path).context("read platform token file")?);
        let token = contents.trim();
        ensure!(
            !token.is_empty()
                && token.len() <= 16_384
                && token.bytes().all(|b| b.is_ascii_graphic() || b == b' '),
            "platform token must be a nonempty ASCII bearer token"
        );
        let limits: Option<String> =
            sqlx::query_scalar("SELECT value FROM settings WHERE id = 'platform_limits'")
                .fetch_optional(pool)
                .await?;
        let limits: Limits = limits
            .as_deref()
            .map(serde_json::from_str)
            .transpose()
            .context("read platform limits")?
            .unwrap_or_default();
        Ok(Self {
            token: digest(&SHA256, token.as_bytes())
                .as_ref()
                .try_into()
                .expect("SHA-256 digest length"),
            bans: RwLock::new(Bans::load(pool).await?),
            traffic: Mutex::new(Traffic::new(limits)),
            started_at: now(),
            registrations: Default::default(),
            connects: Default::default(),
            sessions: Default::default(),
            relay: Arc::new(RelayTraffic::new()),
            aggregate_limit: Arc::new(RateLimiter::new(aggregate_rate)),
            session_rate: Arc::new(
                tokio::sync::watch::channel(limits.relay_bytes_per_second_per_session).0,
            ),
        })
    }

    pub fn authorizes(&self, token: &str) -> bool {
        bool::from(self.token.ct_eq(digest(&SHA256, token.as_bytes()).as_ref()))
    }

    pub fn traffic(&self) -> MutexGuard<'_, Traffic> {
        self.traffic.lock().expect("traffic limits lock poisoned")
    }

    pub async fn registration(
        &self,
        state: &State,
        request: &Register,
        attempt: &Registration,
        ip: Option<std::net::IpAddr>,
    ) {
        let index = match attempt.status {
            RegisterStatus::Success => 0,
            RegisterStatus::Blocked => 2,
            RegisterStatus::RateLimited => 3,
            _ => 1,
        };
        increment(&self.registrations[index], 1);
        record(
            state,
            "register",
            json!({
                "device_id": event_id(&attempt.id),
                "tenant_id": attempt.tenant_id,
                "ip": ip,
                "platform": api::devices::platform(request.platform).unwrap_or("unknown"),
                "app_version": if request.app_version.len() <= 128 { &request.app_version } else { "" },
                "controller_only": request.controller_only,
                "new": attempt.new,
                "result": REGISTRATION_RESULTS[index],
            }),
        )
        .await;
    }

    pub async fn connected(
        &self,
        state: &State,
        controller: &str,
        ip: Option<std::net::IpAddr>,
        user: Option<&str>,
        target: &str,
        outcome: std::result::Result<&str, ConnectErrorCode>,
    ) {
        let index = match outcome {
            Ok(_) => 0,
            Err(ConnectErrorCode::Offline) => 1,
            Err(ConnectErrorCode::NotFound) => 2,
            Err(ConnectErrorCode::PendingApproval) => 4,
            Err(ConnectErrorCode::Blocked) => 5,
            Err(ConnectErrorCode::RateLimited) => 6,
            Err(_) => 3,
        };
        increment(&self.connects[index], 1);
        let mut event = json!({
            "controller_id": controller,
            "controller_ip": ip,
            "controller_user_id": user,
            "target_id": event_id(target),
            "result": CONNECT_RESULTS[index],
        });
        if let Ok(id) = outcome {
            event["session_id"] = json!(id);
        }
        record(state, "connect", event).await;
    }

    pub fn session_confirmed(&self, id: &str, path: &str) {
        self.traffic().settle_target(id, true, Instant::now());
        increment(&self.sessions[usize::from(path == "relay")], 1);
    }

    pub fn session_unconfirmed(&self, id: &str) {
        self.traffic().settle_target(id, false, Instant::now());
        increment(&self.sessions[2], 1);
    }

    pub fn registration_totals(&self) -> [u64; REGISTRATION_RESULTS.len()] {
        self.registrations
            .each_ref()
            .map(|n| n.load(Ordering::Relaxed))
    }

    pub fn connect_totals(&self) -> [u64; CONNECT_RESULTS.len()] {
        self.connects.each_ref().map(|n| n.load(Ordering::Relaxed))
    }

    pub fn totals(&self) -> Value {
        fn by_label<const N: usize>(labels: [&str; N], values: [u64; N]) -> Value {
            Value::Object(
                labels
                    .into_iter()
                    .zip(values)
                    .map(|(label, value)| (label.into(), json!(value)))
                    .collect(),
            )
        }
        json!({
            "relay_bytes": self.relay.total(),
            "registrations": by_label(REGISTRATION_RESULTS, self.registration_totals()),
            "connects": by_label(CONNECT_RESULTS, self.connect_totals()),
            "sessions": by_label(SESSION_RESULTS, self.sessions.each_ref().map(|n| n.load(Ordering::Relaxed))),
        })
    }
}

fn event_id(id: &str) -> &str {
    if kd_proto::validate_device_id(id).is_ok() {
        id
    } else {
        ""
    }
}

pub(crate) async fn append(
    conn: &mut SqliteConnection,
    kind: &str,
    detail: Value,
) -> Result<(), sqlx::Error> {
    sqlx::query("INSERT INTO platform_events (at, type, detail) VALUES (?, ?, ?)")
        .bind(now())
        .bind(kind)
        .bind(detail.to_string())
        .execute(conn)
        .await?;
    Ok(())
}

pub(crate) async fn record(state: &State, kind: &str, detail: Value) {
    let result = async {
        let mut conn = state.store.pool.acquire().await?;
        append(&mut conn, kind, detail).await
    }
    .await;
    if let Err(error) = result {
        tracing::error!(%error, kind, "platform event write failed");
    }
}

pub(crate) async fn prune(pool: &SqlitePool, at: i64) -> Result<bool, sqlx::Error> {
    let cutoff = at - RETENTION_MS;
    let mut tx = pool.begin().await?;
    let deleted: Vec<i64> = sqlx::query_scalar(
        "DELETE FROM platform_events WHERE seq IN (
            SELECT seq FROM platform_events WHERE at <= ? ORDER BY at, seq LIMIT ?
        ) RETURNING seq",
    )
    .bind(cutoff)
    .bind(BATCH_SIZE)
    .fetch_all(&mut *tx)
    .await?;
    let more = deleted.len() == BATCH_SIZE as usize;
    if let Some(last) = deleted.into_iter().max() {
        sqlx::query(
            "INSERT INTO settings (id, tenant_id, value) VALUES ('platform_event_pruned', NULL, ?)
             ON CONFLICT (id) DO UPDATE SET value = MAX(CAST(value AS INTEGER), CAST(excluded.value AS INTEGER))",
        )
        .bind(last)
        .execute(&mut *tx)
        .await?;
    }
    tx.commit().await?;
    Ok(more)
}

pub(crate) fn event_value(seq: i64, at: i64, kind: &str, detail: &str) -> Value {
    let mut event = api::decode_json(detail);
    event["seq"] = json!(seq);
    event["at"] = json!(stamp(at));
    event["type"] = json!(kind);
    event
}

fn increment(counter: &AtomicU64, amount: u64) {
    let _ = counter.fetch_update(Ordering::Relaxed, Ordering::Relaxed, |old| {
        Some(old.saturating_add(amount))
    });
}

const RELAY_BUCKET: Duration = Duration::from_millis(100);
const RELAY_BUCKETS: usize = 100;

pub(crate) struct RelayTraffic {
    started: Instant,
    total: AtomicU64,
    buckets: Mutex<[(u64, u64); RELAY_BUCKETS]>,
}

impl RelayTraffic {
    fn new() -> Self {
        Self {
            started: Instant::now(),
            total: AtomicU64::new(0),
            buckets: Mutex::new([(0, 0); RELAY_BUCKETS]),
        }
    }

    fn tick(&self) -> u64 {
        (self.started.elapsed().as_millis() / RELAY_BUCKET.as_millis()) as u64
    }

    pub fn record(&self, bytes: u64) {
        increment(&self.total, bytes);
        let mut buckets = self.buckets.lock().expect("relay traffic lock poisoned");
        let tick = self.tick();
        let (at, total) = &mut buckets[(tick % RELAY_BUCKETS as u64) as usize];
        if *at != tick {
            *at = tick;
            *total = 0;
        }
        *total = total.saturating_add(bytes);
    }

    pub fn total(&self) -> u64 {
        self.total.load(Ordering::Relaxed)
    }

    pub fn bytes_per_second(&self) -> u64 {
        let buckets = self.buckets.lock().expect("relay traffic lock poisoned");
        let tick = self.tick();
        buckets
            .iter()
            .filter(|(at, _)| tick - at < RELAY_BUCKETS as u64)
            .fold(0u64, |sum, (_, bytes)| sum.saturating_add(*bytes))
            / 10
    }
}
