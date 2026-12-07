use crate::{
    State,
    api::{now, random, stamp},
};
use anyhow::Result;
use serde_json::{Value, json};
use sqlx::{Row, SqliteConnection};
use std::{sync::Arc, time::Duration};

impl State {
    pub(crate) async fn audit(
        &self,
        tenant_id: &str,
        kind: &str,
        actor: Value,
        device: Option<&str>,
        detail: Value,
    ) -> Result<()> {
        let mut tx = self.store.pool.begin().await?;
        record_audit(&mut tx, tenant_id, kind, actor, device, detail).await?;
        tx.commit().await?;
        Ok(())
    }
}

pub(crate) async fn record_audit(
    conn: &mut SqliteConnection,
    tenant_id: &str,
    kind: &str,
    actor: Value,
    device: Option<&str>,
    detail: Value,
) -> Result<()> {
    let id = random(16)?;
    let at = now();
    let mut event = json!({"id":id,"at":stamp(at),"type":kind,"actor":actor,"detail":detail});
    if let Some(device) = device {
        event["device_id"] = json!(device)
    }
    let payload = event.to_string();
    sqlx::query("INSERT INTO audit_events (id,at,type,actor,device_id,detail,tenant_id) VALUES (?, ?, ?, ?, ?, ?, ?)")
        .bind(&id).bind(at).bind(kind).bind(actor.to_string()).bind(device).bind(detail.to_string()).bind(tenant_id).execute(&mut *conn).await?;
    let hooks = sqlx::query("SELECT id,events FROM webhooks WHERE tenant_id = ?")
        .bind(tenant_id)
        .fetch_all(&mut *conn)
        .await?;
    for hook in hooks {
        let events: Vec<String> = serde_json::from_str(hook.get("events"))?;
        if events.iter().any(|e| e == kind) {
            sqlx::query("INSERT INTO webhook_deliveries (id,webhook_id,payload,next_attempt_at) VALUES (?, ?, ?, ?)").bind(random(16)?).bind(hook.get::<&str,_>("id")).bind(&payload).bind(at).execute(&mut *conn).await?;
        }
    }
    Ok(())
}

/// Signs the exact UTF-8 event body sent to a webhook.
pub(crate) fn signature(secret: &str, payload: &str) -> String {
    let key = ring::hmac::Key::new(ring::hmac::HMAC_SHA256, secret.as_bytes());
    let tag = ring::hmac::sign(&key, payload.as_bytes());
    let hex: String = tag.as_ref().iter().map(|b| format!("{b:02x}")).collect();
    format!("sha256={hex}")
}

pub(crate) async fn deliver(state: Arc<State>) -> Result<()> {
    let mut shutdown = state.shutdown.subscribe();
    if *shutdown.borrow() {
        return Ok(());
    }
    let mut tick = tokio::time::interval(Duration::from_millis(250));
    loop {
        tokio::select! {
            _=shutdown.changed()=>return Ok(()),
            _=tick.tick()=>{},
        }
        let batch = async {
            let rows=sqlx::query("SELECT d.*, w.url, w.secret FROM webhook_deliveries d JOIN webhooks w ON w.id = d.webhook_id WHERE d.next_attempt_at <= ? ORDER BY d.next_attempt_at LIMIT 8").bind(now()).fetch_all(&state.store.pool).await?;
            let jobs=rows.into_iter().map(|row|{
                let state=state.clone();
                async move {
                    let id:String=row.get("id");let payload:String=row.get("payload");let attempts:i64=row.get("attempts");
                    let response=state.auth.client.post(row.get::<String,_>("url")).header("Content-Type","application/json").header("X-KubeDesk-Signature",signature(row.get("secret"),&payload)).body(payload).send().await;
                    let success=response.is_ok_and(|r|r.status().is_success());
                    if success || attempts>=3 {
                        sqlx::query("DELETE FROM webhook_deliveries WHERE id = ?").bind(&id).execute(&state.store.pool).await?;
                        if !success {tracing::warn!(delivery=%id,"webhook exhausted three retries");}
                    }else{
                        sqlx::query("UPDATE webhook_deliveries SET attempts = attempts + 1, next_attempt_at = ? WHERE id = ?").bind(now()+1000*(1_i64<<attempts)).bind(&id).execute(&state.store.pool).await?;
                    }
                    Ok::<_,sqlx::Error>(())
                }
            });
            for result in futures::future::join_all(jobs).await {
                result?;
            }
            Ok::<_, sqlx::Error>(())
        };
        tokio::select! {
            _=shutdown.changed()=>return Ok(()),
            result=batch=>if let Err(error)=result {tracing::error!(%error,"webhook batch failed");},
        }
    }
}
