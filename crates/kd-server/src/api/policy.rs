use super::{Error, Result, auth::Principal};
use crate::State;
use axum::{
    Json,
    extract::{Path, State as AxumState},
    http::StatusCode,
};
use kd_proto::v1::{PolicyUpdate, RendezvousMessage, rendezvous_message::Payload};
use serde::{Deserialize, Serialize};
use serde_json::json;
use std::sync::Arc;

#[derive(Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct Permissions {
    view: bool,
    input: bool,
    clipboard: bool,
    file: bool,
    audio: bool,
    #[serde(default)]
    voice: bool,
    #[serde(default)]
    camera: bool,
    terminal: bool,
    tunnel: bool,
    restart: bool,
    agent: bool,
}
#[derive(Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct Policy {
    allow_password_auth: bool,
    require_approval: bool,
    allow_unattended: bool,
    #[serde(default = "default_fraud_warnings")]
    fraud_warnings: bool,
    permissions: Permissions,
    idle_disconnect_minutes: u32,
    recording: String,
}
impl Default for Policy {
    fn default() -> Self {
        Self {
            allow_password_auth: true,
            require_approval: false,
            allow_unattended: true,
            fraud_warnings: true,
            permissions: Permissions {
                view: true,
                input: true,
                clipboard: true,
                file: true,
                audio: true,
                voice: false,
                camera: false,
                terminal: false,
                tunnel: false,
                restart: true,
                agent: false,
            },
            idle_disconnect_minutes: 0,
            recording: "off".into(),
        }
    }
}

fn default_fraud_warnings() -> bool {
    true
}

async fn global_policy(state: &State, tenant_id: &str) -> Result<Policy> {
    let value: Option<String> =
        sqlx::query_scalar("SELECT value FROM policies WHERE tenant_id = ? AND id = 'global'")
            .bind(tenant_id)
            .fetch_optional(&state.store.pool)
            .await?;
    Ok(value
        .map(|v| serde_json::from_str(&v).expect("stored policy"))
        .unwrap_or_default())
}
pub(crate) async fn push_one(state: &State, tenant_id: &str, id: &str) -> Result<()> {
    let device = state
        .online
        .lock()
        .await
        .get(id)
        .filter(|device| !device.controller_only)
        .cloned();
    if let Some(device) = device {
        let value = sqlx::query_scalar::<_, Option<String>>(
            "SELECT COALESCE(g.value, p.value) FROM devices d
             LEFT JOIN policies g ON g.tenant_id = d.tenant_id AND g.group_id = d.group_id
             LEFT JOIN policies p ON p.tenant_id = d.tenant_id AND p.id = 'global'
             WHERE d.tenant_id = ? AND d.id = ? AND d.pubkey = ? AND d.controller_only = 0",
        )
        .bind(tenant_id)
        .bind(id)
        .bind(device.key.as_bytes().as_slice())
        .fetch_optional(&state.store.pool)
        .await?;
        let Some(value) = value else { return Ok(()) };
        let policy = value
            .map(|v| serde_json::from_str::<Policy>(&v).expect("stored policy"))
            .unwrap_or_default();
        let message = RendezvousMessage {
            payload: Some(Payload::PolicyUpdate(PolicyUpdate {
                policy_json: serde_json::to_string(&policy).expect("policy JSON"),
            })),
        };
        if device.outgoing.try_send(message).is_err() {
            device.link.close("policy delivery unavailable");
        }
    }
    Ok(())
}
async fn push_all(state: &State, tenant_id: &str) -> Result<()> {
    let ids: Vec<String> =
        sqlx::query_scalar("SELECT id FROM devices WHERE tenant_id = ? AND controller_only = 0")
            .bind(tenant_id)
            .fetch_all(&state.store.pool)
            .await?;
    for id in ids {
        push_one(state, tenant_id, &id).await?;
    }
    Ok(())
}
pub(crate) async fn get_global(
    AxumState(state): AxumState<Arc<State>>,
    principal: Principal,
) -> Result<Json<Policy>> {
    principal.admin()?;
    Ok(Json(global_policy(&state, &principal.tenant_id).await?))
}
async fn write(
    state: &Arc<State>,
    principal: &Principal,
    group: Option<&str>,
    policy: Policy,
) -> Result<Json<Policy>> {
    principal.admin()?;
    if !matches!(policy.recording.as_str(), "off" | "ask" | "always")
        || policy.idle_disconnect_minutes > 525600
    {
        return Err(Error::bad("Invalid recording mode or idle timeout"));
    }
    let mut tx = state.store.pool.begin().await?;
    if let Some(id) = group
        && sqlx::query_scalar::<_, String>("SELECT id FROM groups WHERE tenant_id = ? AND id = ?")
            .bind(&principal.tenant_id)
            .bind(id)
            .fetch_optional(&mut *tx)
            .await?
            .is_none()
    {
        return Err(Error::missing());
    }
    let id = group.map_or_else(|| "global".into(), |id| format!("group:{id}"));
    sqlx::query(
        "INSERT INTO policies (id,group_id,value,tenant_id) VALUES (?, ?, ?, ?)
         ON CONFLICT (tenant_id,id) DO UPDATE SET value = excluded.value",
    )
    .bind(id)
    .bind(group)
    .bind(serde_json::to_string(&policy).expect("policy JSON"))
    .bind(&principal.tenant_id)
    .execute(&mut *tx)
    .await?;
    tx.commit().await?;
    state
        .audit(
            &principal.tenant_id,
            "policy_changed",
            principal.actor(),
            None,
            json!({"group_id":group,"policy":policy,"ip":principal.client.ip}),
        )
        .await?;
    push_all(state, &principal.tenant_id).await?;
    Ok(Json(policy))
}
pub(crate) async fn put_global(
    AxumState(state): AxumState<Arc<State>>,
    principal: Principal,
    Json(policy): Json<Policy>,
) -> Result<Json<Policy>> {
    write(&state, &principal, None, policy).await
}
pub(crate) async fn get_group(
    AxumState(state): AxumState<Arc<State>>,
    principal: Principal,
    Path(id): Path<String>,
) -> Result<Json<Policy>> {
    principal.admin()?;
    let value: Option<String> =
        sqlx::query_scalar("SELECT value FROM policies WHERE tenant_id = ? AND group_id = ?")
            .bind(&principal.tenant_id)
            .bind(id)
            .fetch_optional(&state.store.pool)
            .await?;
    Ok(Json(
        serde_json::from_str(&value.ok_or_else(Error::missing)?).expect("stored policy"),
    ))
}
pub(crate) async fn put_group(
    AxumState(state): AxumState<Arc<State>>,
    principal: Principal,
    Path(id): Path<String>,
    Json(policy): Json<Policy>,
) -> Result<Json<Policy>> {
    write(&state, &principal, Some(&id), policy).await
}
pub(crate) async fn delete_group(
    AxumState(state): AxumState<Arc<State>>,
    principal: Principal,
    Path(id): Path<String>,
) -> Result<StatusCode> {
    principal.admin()?;
    if sqlx::query("DELETE FROM policies WHERE tenant_id = ? AND group_id = ?")
        .bind(&principal.tenant_id)
        .bind(&id)
        .execute(&state.store.pool)
        .await?
        .rows_affected()
        == 0
    {
        return Err(Error::missing());
    }
    state
        .audit(
            &principal.tenant_id,
            "policy_changed",
            principal.actor(),
            None,
            json!({"group_id":id,"inherit_global":true,"ip":principal.client.ip}),
        )
        .await?;
    push_all(&state, &principal.tenant_id).await?;
    Ok(StatusCode::NO_CONTENT)
}
