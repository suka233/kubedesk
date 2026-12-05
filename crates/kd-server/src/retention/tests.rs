use super::*;
use crate::db::Store;

#[tokio::test]
async fn retention_uses_record_age_and_preserves_operational_state() {
    let dir = tempfile::tempdir().unwrap();
    let store = Store::open(dir.path()).await.unwrap();
    let pool = &store.pool;
    let cutoff = 100;
    let at = cutoff + 2 * DAY_MS;
    sqlx::raw_sql(
        "INSERT INTO devices (id, pubkey, name, platform, created_at, last_seen_at, last_ip) VALUES
            ('idle', x'01', 'Idle', 1, 1, 99, '192.0.2.1'),
            ('online', x'02', 'Online', 1, 1, 100, '192.0.2.2');
         INSERT INTO sessions (id, controller_device_id, device_id, device_key,
             controller_connection, device_connection, path, started_at, ended_at, controller_ip, device_ip) VALUES
            ('expired', 'controller', 'idle', x'01', 1, 2, 'direct', 1, 99, '192.0.2.3', '192.0.2.1'),
            ('boundary', 'controller', 'idle', x'01', 1, 2, 'direct', 1, 100, NULL, NULL),
            ('active', 'controller', 'idle', x'01', 1, 2, 'direct', 1, NULL, '192.0.2.3', '192.0.2.1');
         INSERT INTO audit_events (id, at, type, actor, detail) VALUES
            ('expired', 99, 'session_end', '{}', '{}'),
            ('recent', 101, 'session_end', '{}', '{}');
         INSERT INTO login_events (id, tenant_id, at, ip, method, result) VALUES
            ('expired', 'default', 99, '192.0.2.1', 'password', 'success'),
            ('recent', 'default', 101, '192.0.2.2', 'password', 'success');
         INSERT INTO platform_bans (id, kind, value, reason, actor, created_at, expires_at, revoked_at) VALUES
            ('expired', 'ip', '192.0.2.10/32', 'example', 'operator', 1, 99, NULL),
            ('revoked', 'device', 'device_01', 'example', 'operator', 1, NULL, 99),
            ('expired-first', 'ip', '192.0.2.11/32', 'example', 'operator', 1, 99, 101),
            ('revoked-first', 'ip', '192.0.2.12/32', 'example', 'operator', 1, 200000000, 99),
            ('recent', 'ip', '192.0.2.13/32', 'example', 'operator', 1, 101, NULL),
            ('permanent', 'ip', '192.0.2.14/32', 'example', 'operator', 1, NULL, NULL),
            ('active', 'ip', '192.0.2.15/32', 'example', 'operator', 1, 200000000, NULL);
         INSERT INTO webhooks (id, url, events, secret) VALUES ('hook', 'https://example.com', '[]', 'test');
         INSERT INTO webhook_deliveries (id, webhook_id, payload, next_attempt_at)
             VALUES ('pending', 'hook', '{}', 99);
         INSERT INTO login_failures (scope, tenant_id, username, ip, failures, latest_at)
             VALUES ('pair', 'default', 'example', '192.0.2.1', 1, 99);",
    )
    .execute(pool)
    .await
    .unwrap();

    assert!(!prune(pool, None, at).await.unwrap());
    let (sessions, audits, logins, addresses, bans): (i64, i64, i64, i64, i64) = sqlx::query_as(
        "SELECT (SELECT COUNT(*) FROM sessions), (SELECT COUNT(*) FROM audit_events),
                (SELECT COUNT(*) FROM login_events), (SELECT COUNT(last_ip) FROM devices),
                (SELECT COUNT(*) FROM platform_bans)",
    )
    .fetch_one(pool)
    .await
    .unwrap();
    assert_eq!((sessions, audits, logins, addresses, bans), (3, 2, 2, 2, 7));

    assert!(!prune(pool, NonZeroU32::new(2), at).await.unwrap());
    for (query, expected) in [
        (
            "SELECT id FROM sessions ORDER BY id",
            &["active", "boundary"][..],
        ),
        ("SELECT id FROM audit_events", &["recent"]),
        ("SELECT id FROM login_events", &["recent"]),
        (
            "SELECT id FROM platform_bans ORDER BY id",
            &["active", "permanent", "recent"],
        ),
        ("SELECT id FROM webhook_deliveries", &["pending"]),
        ("SELECT ip FROM login_failures", &["192.0.2.1"]),
    ] {
        let ids: Vec<String> = sqlx::query_scalar(query).fetch_all(pool).await.unwrap();
        assert_eq!(ids, expected, "{query}");
    }
    let devices: Vec<(String, Vec<u8>, i64, Option<String>)> =
        sqlx::query_as("SELECT id, pubkey, last_seen_at, last_ip FROM devices ORDER BY id")
            .fetch_all(pool)
            .await
            .unwrap();
    assert_eq!(
        devices,
        [
            ("idle".into(), vec![1], cutoff - 1, None),
            ("online".into(), vec![2], cutoff, Some("192.0.2.2".into())),
        ]
    );
}

#[tokio::test]
async fn retention_caps_each_pass_and_continues_on_the_next() {
    let dir = tempfile::tempdir().unwrap();
    let store = Store::open(dir.path()).await.unwrap();
    let pool = &store.pool;
    sqlx::query(
        "WITH RECURSIVE ids(n) AS (VALUES (1) UNION ALL SELECT n + 1 FROM ids WHERE n < ?)
         INSERT INTO audit_events (id, at, type, actor, detail)
         SELECT CAST(n AS TEXT), n, 'session_end', '{}', '{}' FROM ids",
    )
    .bind(BATCH_SIZE + 2)
    .execute(pool)
    .await
    .unwrap();

    let days = NonZeroU32::new(1);
    assert!(prune(pool, days, 2 * DAY_MS).await.unwrap());
    let remaining: Vec<i64> = sqlx::query_scalar("SELECT at FROM audit_events ORDER BY at")
        .fetch_all(pool)
        .await
        .unwrap();
    assert_eq!(remaining, [BATCH_SIZE + 1, BATCH_SIZE + 2]);

    assert!(!prune(pool, days, 2 * DAY_MS).await.unwrap());
    let remaining: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM audit_events")
        .fetch_one(pool)
        .await
        .unwrap();
    assert_eq!(remaining, 0);
}
