use std::num::NonZeroU32;

use sqlx::SqlitePool;

pub(crate) const BATCH_SIZE: i64 = 256;
const DAY_MS: i64 = 24 * 60 * 60 * 1000;

/// Runs one bounded batch per record type and reports whether a batch filled up.
pub(crate) async fn prune(
    pool: &SqlitePool,
    days: Option<NonZeroU32>,
    at: i64,
) -> Result<bool, sqlx::Error> {
    let Some(days) = days else {
        return Ok(false);
    };
    let cutoff = at - i64::from(days.get()) * DAY_MS;
    let mut more = false;
    // Each statement selects and removes its batch atomically and returns the
    // connection to the pool before the next statement.
    for sql in [
        "DELETE FROM sessions WHERE rowid IN (
            SELECT rowid FROM sessions WHERE ended_at < ? ORDER BY ended_at LIMIT ?
        )",
        "DELETE FROM audit_events WHERE rowid IN (
            SELECT rowid FROM audit_events WHERE at < ? ORDER BY at LIMIT ?
        )",
        "DELETE FROM login_events WHERE rowid IN (
            SELECT rowid FROM login_events WHERE at < ? ORDER BY at LIMIT ?
        )",
        "UPDATE devices SET last_ip = NULL WHERE rowid IN (
            SELECT rowid FROM devices WHERE last_ip IS NOT NULL AND last_seen_at < ?
            ORDER BY last_seen_at LIMIT ?
        )",
        "DELETE FROM platform_bans WHERE rowid IN (
            SELECT rowid FROM platform_bans
            WHERE COALESCE(MIN(revoked_at, expires_at), revoked_at, expires_at) < ?
            ORDER BY COALESCE(MIN(revoked_at, expires_at), revoked_at, expires_at) LIMIT ?
        )",
    ] {
        let result = sqlx::query(sql)
            .bind(cutoff)
            .bind(BATCH_SIZE)
            .execute(pool)
            .await?;
        more |= result.rows_affected() == BATCH_SIZE as u64;
    }
    Ok(more)
}

#[cfg(test)]
mod tests;
