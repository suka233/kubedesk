use std::{net::IpAddr, path::Path, time::Duration};

use anyhow::{Context, Result};
use kd_crypto::PublicIdentity;
use kd_proto::v1::{Register, RegisterStatus};
use sqlx::{
    Connection, SqliteConnection, SqlitePool,
    sqlite::{SqliteConnectOptions, SqliteJournalMode, SqlitePoolOptions},
};

use crate::{api::integrations::TenantSettings, platform};
use tokio::time::Instant;

pub(crate) const DEFAULT_TENANT: &str = "default";

pub(crate) struct Store {
    pub(crate) pool: SqlitePool,
}

pub(crate) struct Registration {
    pub status: RegisterStatus,
    pub id: String,
    pub tenant_id: String,
    pub new: bool,
}

impl Registration {
    pub fn rejected(status: RegisterStatus, request: &Register) -> Self {
        Self {
            status,
            id: request.id.to_ascii_lowercase(),
            tenant_id: DEFAULT_TENANT.to_owned(),
            new: false,
        }
    }
}

pub(crate) struct RegistrationPolicy<'a> {
    pub runtime: &'a platform::Runtime,
    pub bans: &'a platform::Bans,
    pub ip: Option<IpAddr>,
}

impl Store {
    pub async fn open(directory: &Path) -> Result<Self> {
        let options = SqliteConnectOptions::new()
            .filename(directory.join("devices.sqlite3"))
            .create_if_missing(true)
            .foreign_keys(true)
            .journal_mode(SqliteJournalMode::Wal)
            .busy_timeout(Duration::from_secs(5));
        // Rebuilding referenced tables requires one migration connection with
        // foreign keys disabled. The migration checks them before it commits.
        let mut migration_connection =
            SqliteConnection::connect_with(&options.clone().foreign_keys(false)).await?;
        sqlx::migrate!("./migrations")
            .run(&mut migration_connection)
            .await
            .context("apply database migrations")?;
        migration_connection.close().await?;

        // One writer serializes registration decisions and unique-key changes.
        let pool = SqlitePoolOptions::new()
            .max_connections(1)
            .connect_with(options)
            .await?;
        Ok(Self { pool })
    }

    pub async fn tenant_exists(&self, id: &str) -> Result<bool> {
        Ok(
            sqlx::query_scalar("SELECT EXISTS (SELECT 1 FROM tenants WHERE id = ?)")
                .bind(id)
                .fetch_one(&self.pool)
                .await?,
        )
    }

    pub async fn register(
        &self,
        key: PublicIdentity,
        request: &Register,
        policy: Option<RegistrationPolicy<'_>>,
    ) -> Result<Registration> {
        // Keep the connection through the quota update so the next registration
        // cannot see the commit before its in-memory count.
        let mut conn = self.pool.acquire().await?;
        let mut transaction = conn.begin().await?;
        let key_bytes = key.as_bytes().as_slice();
        let previous: Option<(String, String)> =
            sqlx::query_as("SELECT id, tenant_id FROM devices WHERE pubkey = ?")
                .bind(key_bytes)
                .fetch_optional(&mut *transaction)
                .await?;
        let mut attempt = Registration {
            status: RegisterStatus::Success,
            id: request.id.to_ascii_lowercase(),
            tenant_id: previous
                .as_ref()
                .map_or_else(|| DEFAULT_TENANT.to_owned(), |(_, tenant)| tenant.clone()),
            new: previous.is_none(),
        };
        if attempt.id.is_empty()
            && let Some((id, _)) = &previous
        {
            attempt.id.clone_from(id);
        }
        let now = crate::api::now();
        if let Some(policy) = &policy
            && (policy.bans.contains(&attempt.id, policy.ip, now)
                || previous
                    .as_ref()
                    .is_some_and(|(id, _)| policy.bans.contains(id, None, now)))
        {
            attempt.status = RegisterStatus::Blocked;
            return Ok(attempt);
        }
        let pending_approval = if attempt.new {
            match TenantSettings::load(&mut *transaction, DEFAULT_TENANT)
                .await?
                .registration_mode
                .as_str()
            {
                "closed" => {
                    attempt.status = RegisterStatus::Rejected;
                    return Ok(attempt);
                }
                "approval" => !request.controller_only,
                _ => false,
            }
        } else {
            false
        };
        if !request.id.is_empty() && kd_proto::validate_device_id(&request.id).is_err() {
            attempt.status = RegisterStatus::InvalidId;
            return Ok(attempt);
        }
        if attempt.id.is_empty() {
            loop {
                let candidate = random_id()?;
                if policy
                    .as_ref()
                    .is_some_and(|policy| policy.bans.contains(&candidate, None, now))
                {
                    continue;
                }
                let exists: bool =
                    sqlx::query_scalar("SELECT EXISTS (SELECT 1 FROM devices WHERE id = ?)")
                        .bind(&candidate)
                        .fetch_one(&mut *transaction)
                        .await?;
                if !exists {
                    attempt.id = candidate;
                    break;
                }
            }
        }
        let owner: Option<Vec<u8>> = sqlx::query_scalar("SELECT pubkey FROM devices WHERE id = ?")
            .bind(&attempt.id)
            .fetch_optional(&mut *transaction)
            .await?;
        if owner.is_some_and(|owner| owner != key_bytes) {
            attempt.status = RegisterStatus::IdTaken;
            return Ok(attempt);
        }
        let ip = policy
            .as_ref()
            .and_then(|policy| policy.ip)
            .map(|ip| ip.to_string());
        let checked_at = Instant::now();
        if attempt.new {
            if let Some(policy) = &policy
                && !policy.runtime.traffic().can_register(policy.ip, checked_at)
            {
                attempt.status = RegisterStatus::RateLimited;
                if request.id.is_empty() {
                    attempt.id.clear();
                }
                return Ok(attempt);
            }
            sqlx::query(
                "INSERT INTO devices (id, pubkey, name, platform, created_at, last_seen_at,
                     tenant_id, os_version, app_version, controller_only, pending_approval, last_ip)
                 VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
            )
            .bind(&attempt.id)
            .bind(key_bytes)
            .bind(&request.device_name)
            .bind(request.platform)
            .bind(now)
            .bind(now)
            .bind(DEFAULT_TENANT)
            .bind(&request.os_version)
            .bind(&request.app_version)
            .bind(request.controller_only)
            .bind(pending_approval)
            .bind(ip)
            .execute(&mut *transaction)
            .await?;
        } else {
            sqlx::query(
                "UPDATE devices SET id = ?, name = ?, platform = ?, last_seen_at = ?,
                     os_version = ?, app_version = ?, controller_only = ?,
                     last_ip = CASE WHEN ? THEN ? ELSE last_ip END
                 WHERE pubkey = ?",
            )
            .bind(&attempt.id)
            .bind(&request.device_name)
            .bind(request.platform)
            .bind(now)
            .bind(&request.os_version)
            .bind(&request.app_version)
            .bind(request.controller_only)
            .bind(policy.is_some())
            .bind(ip)
            .bind(key_bytes)
            .execute(&mut *transaction)
            .await?;
        }
        transaction.commit().await?;
        if attempt.new
            && let Some(policy) = &policy
        {
            policy.runtime.traffic().registered(policy.ip, checked_at);
        }
        Ok(attempt)
    }

    pub async fn exists(&self, id: &str) -> Result<bool> {
        Ok(sqlx::query("SELECT id FROM devices WHERE id = ?")
            .bind(id)
            .fetch_optional(&self.pool)
            .await?
            .is_some())
    }

    pub async fn seen(
        &self,
        key: PublicIdentity,
        platform_ip: Option<Option<IpAddr>>,
    ) -> Result<()> {
        sqlx::query(
            "UPDATE devices SET last_seen_at = ?, last_ip = CASE WHEN ? THEN ? ELSE last_ip END
             WHERE pubkey = ?",
        )
        .bind(crate::api::now())
        .bind(platform_ip.is_some())
        .bind(platform_ip.flatten().map(|ip| ip.to_string()))
        .bind(key.as_bytes().as_slice())
        .execute(&self.pool)
        .await?;
        Ok(())
    }

    pub async fn close(&self) {
        self.pool.close().await;
    }

    #[cfg(test)]
    async fn name(&self, id: &str) -> Result<Option<String>> {
        use sqlx::Row;
        Ok(sqlx::query("SELECT name FROM devices WHERE id = ?")
            .bind(id)
            .fetch_optional(&self.pool)
            .await?
            .map(|r| r.get(0)))
    }
}

fn random_id() -> Result<String> {
    let mut bytes = [0u8; 9];
    getrandom::getrandom(&mut bytes).map_err(|_| anyhow::anyhow!("random source unavailable"))?;
    let prefix = char::from(b'a' + bytes[0] % 26);
    let number =
        u64::from_be_bytes(bytes[1..].try_into().expect("fixed eight bytes")) % 100_000_000;
    Ok(format!("{prefix}{number:08}"))
}

#[cfg(test)]
mod tests {
    use super::*;
    use kd_crypto::DeviceIdentity;

    async fn register(
        store: &Store,
        id: &str,
        key: PublicIdentity,
        name: &str,
        platform: i32,
    ) -> std::result::Result<String, RegisterStatus> {
        let attempt = store
            .register(
                key,
                &Register {
                    id: id.into(),
                    device_name: name.into(),
                    platform,
                    ..Default::default()
                },
                None,
            )
            .await
            .unwrap();
        match attempt.status {
            RegisterStatus::Success => Ok(attempt.id),
            status => Err(status),
        }
    }

    #[tokio::test]
    async fn allocation_normalization_ownership_rename_and_persistence() {
        let dir = tempfile::tempdir().unwrap();
        let store = Store::open(dir.path()).await.unwrap();
        let a = DeviceIdentity::from_seed([1; 32]).public_identity();
        let b = DeviceIdentity::from_seed([2; 32]).public_identity();
        let id = register(&store, "", a, "A", 1).await.unwrap();
        assert_eq!(id.len(), 9);
        assert!(id.as_bytes()[0].is_ascii_lowercase());
        assert!(id.as_bytes()[1..].iter().all(u8::is_ascii_digit));
        assert_eq!(register(&store, "", a, "A", 1).await.unwrap(), id);
        assert_eq!(
            register(&store, &id.to_uppercase(), b, "B", 1).await,
            Err(RegisterStatus::IdTaken)
        );
        assert_eq!(store.name(&id).await.unwrap().as_deref(), Some("A"));
        assert_eq!(
            register(&store, "NEW_ID", a, "A2", 2).await.unwrap(),
            "new_id"
        );
        assert!(!store.exists(&id).await.unwrap());
        assert_eq!(register(&store, &id, b, "B", 1).await.unwrap(), id);
        assert_eq!(
            register(&store, "bad!", a, "A", 1).await,
            Err(RegisterStatus::InvalidId)
        );
        assert_eq!(
            register(&store, "new_ID", a, "A3", 1).await.unwrap(),
            "new_id"
        );
        store.close().await;
        let store = Store::open(dir.path()).await.unwrap();
        assert_eq!(register(&store, "", a, "A", 1).await.unwrap(), "new_id");
        assert_eq!(
            register(&store, &id, a, "A", 1).await,
            Err(RegisterStatus::IdTaken)
        );
    }

    #[tokio::test]
    async fn upgrades_existing_registry_without_rebinding_devices() {
        use sqlx::Row;
        let dir = tempfile::tempdir().unwrap();
        let legacy = tempfile::tempdir().unwrap();
        std::fs::write(
            legacy.path().join("0001_devices.sql"),
            include_str!("../migrations/0001_devices.sql"),
        )
        .unwrap();
        let pool = SqlitePoolOptions::new()
            .max_connections(1)
            .connect_with(
                SqliteConnectOptions::new()
                    .filename(dir.path().join("devices.sqlite3"))
                    .create_if_missing(true),
            )
            .await
            .unwrap();
        sqlx::migrate::Migrator::new(legacy.path())
            .await
            .unwrap()
            .run(&pool)
            .await
            .unwrap();
        let key = DeviceIdentity::from_seed([7; 32]).public_identity();
        sqlx::query("INSERT INTO devices (id,pubkey,name,platform,created_at,last_seen_at) VALUES (?, ?, ?, ?, ?, ?)").bind("existing_device").bind(key.as_bytes().as_slice()).bind("Existing").bind(1).bind(1_700_000_000_i64).bind(1_700_000_001_i64).execute(&pool).await.unwrap();
        pool.close().await;
        let store = Store::open(dir.path()).await.unwrap();
        let row = sqlx::query("SELECT * FROM devices WHERE id = 'existing_device'")
            .fetch_one(&store.pool)
            .await
            .unwrap();
        assert_eq!(row.get::<i64, _>("created_at"), 1_700_000_000_000);
        assert_eq!(row.get::<i64, _>("last_seen_at"), 1_700_000_001_000);
        assert_eq!(row.get::<Vec<u8>, _>("pubkey"), key.as_bytes());
        sqlx::query("INSERT INTO device_tags (device_id,tag) VALUES ('existing_device','example')")
            .execute(&store.pool)
            .await
            .unwrap();
        assert_eq!(
            register(&store, "renamed_device", key, "Existing", 1)
                .await
                .unwrap(),
            "renamed_device"
        );
        assert_eq!(
            sqlx::query_scalar::<_, String>("SELECT device_id FROM device_tags")
                .fetch_one(&store.pool)
                .await
                .unwrap(),
            "renamed_device"
        );
        store.close().await;
    }

    #[tokio::test]
    async fn concurrent_registration_never_overwrites_another_owner() {
        let dir = tempfile::tempdir().unwrap();
        let store = Store::open(dir.path()).await.unwrap();
        let a = DeviceIdentity::from_seed([1; 32]).public_identity();
        let b = DeviceIdentity::from_seed([2; 32]).public_identity();
        let (a, b) = tokio::join!(
            register(&store, "Shared", a, "A", 1),
            register(&store, "sHARED", b, "B", 1)
        );
        let results = [a, b];
        assert_eq!(results.iter().filter(|r| r.is_ok()).count(), 1);
        assert_eq!(
            results
                .iter()
                .filter(|r| **r == Err(RegisterStatus::IdTaken))
                .count(),
            1
        );
    }
}
