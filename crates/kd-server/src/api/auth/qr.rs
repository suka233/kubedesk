use std::sync::Arc;

use axum::{
    Extension, Json,
    extract::{Path, Query, State as AxumState},
    http::{HeaderMap, StatusCode, header},
};
use serde::Deserialize;
use serde_json::{Value, json};
use sqlx::{Row, sqlite::SqliteRow};
use subtle::ConstantTimeEq;

use super::{
    ADMIN_QR_ACCESS_SECONDS, Jwt, LoginLog, LoginSource, Principal, SessionKind,
    authenticate_local, bearer, issue, requested_tenant, sign, user_value,
};
use crate::{
    State,
    api::{Error, Result, hash, now, random, stamp},
    client_address::ClientAddress,
    events::record_audit,
};

#[derive(Deserialize)]
pub(crate) struct QrStart {
    tenant_id: Option<String>,
    #[serde(default)]
    admin: bool,
}

pub(crate) async fn qr_start(
    AxumState(state): AxumState<Arc<State>>,
    Query(query): Query<QrStart>,
    Extension(client): Extension<ClientAddress>,
    headers: HeaderMap,
) -> Result<Json<Value>> {
    state.auth.limit(&client.rate_key("qr"), 10).await?;
    let tenant_id =
        requested_tenant(query.tenant_id.as_deref()).ok_or_else(|| Error::bad("Invalid tenant"))?;
    if !state.store.tenant_exists(tenant_id).await? {
        return Err(Error::bad("Invalid tenant"));
    }
    let id = random(32)?;
    let expires = now() + 120_000;
    let mut qr_payload = format!("kubedesk://login/{id}");
    let poll_token = if query.admin {
        let mut payload = reqwest::Url::parse(&qr_payload).expect("generated QR URL");
        let origin = state.public_origin().await?;
        payload
            .query_pairs_mut()
            .append_pair("v", "1")
            .append_pair("server", &origin)
            .append_pair("fp", &state.identity.public_identity().fingerprint())
            .append_pair("expires", &expires.to_string())
            .append_pair("admin", "true");
        qr_payload = payload.into();
        Some(random(32)?)
    } else {
        None
    };
    let client_ip = client.ip.filter(|_| query.admin).map(|ip| ip.to_string());
    let user_agent = headers
        .get(header::USER_AGENT)
        .filter(|_| query.admin)
        .and_then(|value| value.to_str().ok())
        .map(|value| &value[..value.len().min(512)]);
    sqlx::query(
        "INSERT INTO qr_logins (id, expires_at, tenant_id, poll_token_hash, client_ip, user_agent)
         VALUES (?, ?, ?, ?, ?, ?)",
    )
    .bind(hash(&id))
    .bind(expires)
    .bind(tenant_id)
    .bind(poll_token.as_deref().map(hash))
    .bind(client_ip)
    .bind(user_agent)
    .execute(&state.store.pool)
    .await?;
    let mut response = json!({"qr_id":id,"qr_payload":qr_payload,"expires_at":stamp(expires)});
    if let Some(poll_token) = poll_token {
        response["poll_token"] = json!(poll_token);
    }
    Ok(Json(response))
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct QrApproval {
    approve: bool,
}
/// Account-authenticated, single-decision approval; rejection consumes the request.
pub(crate) async fn qr_approve(
    AxumState(state): AxumState<Arc<State>>,
    principal: Principal,
    Path(id): Path<String>,
    headers: HeaderMap,
    body: Option<Json<QrApproval>>,
) -> Result<StatusCode> {
    let approve = body.is_none_or(|Json(body)| body.approve);
    let log = LoginLog {
        tenant_id: &principal.tenant_id,
        username: principal.user["username"].as_str(),
        user_id: Some(&principal.user_id),
        source: LoginSource::new(principal.client, &headers),
    };
    let mut tx = state.store.pool.begin_with("BEGIN IMMEDIATE").await?;
    let decision = decide_qr(&state, &mut tx, &principal, &id, approve).await;
    match &decision {
        Ok(()) => {
            let result = if approve { "qr_approved" } else { "qr_denied" };
            log.record(
                &mut tx,
                "qr",
                result,
                (!approve).then_some("rejected_by_user"),
            )
            .await?;
        }
        Err(error) if error.status.is_client_error() => {
            log.record(&mut tx, "qr", "qr_denied", Some(error.code))
                .await?;
        }
        Err(_) => return decision.map(|()| StatusCode::NO_CONTENT),
    }
    tx.commit().await?;
    decision.map(|()| StatusCode::NO_CONTENT)
}

async fn decide_qr(
    state: &State,
    conn: &mut sqlx::SqliteConnection,
    principal: &Principal,
    id: &str,
    approve: bool,
) -> Result<()> {
    let session = principal.qr_approver()?;
    state
        .auth
        .limit(&format!("qr-approval:{}", principal.user_id), 30)
        .await?;
    if id.len() > 128 {
        return Err(Error::bad("Invalid QR identifier"));
    }
    let id = hash(id);
    let tenant_id = &principal.tenant_id;
    let role: String = sqlx::query_scalar(
        "SELECT role FROM users WHERE id = ? AND tenant_id = ? AND disabled = 0 AND auth_version = ?",
    )
    .bind(&principal.user_id)
    .bind(tenant_id)
    .bind(session.auth_version)
    .fetch_optional(&mut *conn)
    .await?
    .ok_or_else(Error::unauthorized)?;
    let row = sqlx::query(
        "SELECT poll_token_hash, client_ip, user_agent FROM qr_logins
         WHERE id = ? AND tenant_id = ? AND expires_at > ? AND approved_user_id IS NULL",
    )
    .bind(&id)
    .bind(tenant_id)
    .bind(now())
    .fetch_optional(&mut *conn)
    .await?
    .ok_or_else(|| {
        Error::new(
            StatusCode::GONE,
            "qr_expired",
            "The QR request has expired or was already answered",
        )
    })?;
    let admin = row.get::<Option<String>, _>("poll_token_hash").is_some();
    if admin {
        if role != "admin" {
            return Err(Error::forbidden());
        }
        if !session.admin_trusted() {
            return Err(Error::new(
                StatusCode::FORBIDDEN,
                "qr_approver_untrusted",
                "Sign in to the app with two-step verification or from an allowed network before approving an administrator QR login",
            ));
        }
    }
    if approve {
        sqlx::query(
            "UPDATE qr_logins SET approved_user_id = ?, approved_auth_version = ?
             WHERE id = ? AND tenant_id = ?",
        )
        .bind(&principal.user_id)
        .bind(session.auth_version)
        .bind(&id)
        .bind(tenant_id)
        .execute(&mut *conn)
        .await?;
    } else {
        sqlx::query("DELETE FROM qr_logins WHERE id = ? AND tenant_id = ?")
            .bind(&id)
            .bind(tenant_id)
            .execute(&mut *conn)
            .await?;
    }
    let mut detail = if admin { qr_requester(&row) } else { json!({}) };
    detail["method"] = json!(if admin {
        "qr_admin_approval"
    } else {
        "qr_approval"
    });
    detail["approved"] = json!(approve);
    record_audit(conn, tenant_id, "login", principal.actor(), None, detail).await?;
    Ok(())
}

fn qr_requester(row: &SqliteRow) -> Value {
    json!({"client_ip":row.get::<Option<String>,_>("client_ip"),"user_agent":row.get::<Option<String>,_>("user_agent")})
}

pub(crate) async fn qr_poll(
    AxumState(state): AxumState<Arc<State>>,
    Path(id): Path<String>,
    Extension(client): Extension<ClientAddress>,
    headers: HeaderMap,
) -> Result<Json<Value>> {
    let id = hash(&id);
    let row = sqlx::query("SELECT * FROM qr_logins WHERE id = ?")
        .bind(&id)
        .fetch_optional(&state.store.pool)
        .await?;
    let Some(row) = row.filter(|r| r.get::<i64, _>("expires_at") > now()) else {
        return Ok(Json(json!({"status":"expired"})));
    };
    let tenant_id: &str = row.get("tenant_id");
    let pending = row.get::<Option<String>, _>("approved_user_id").is_none();
    let poll_token_hash: Option<String> = row.get("poll_token_hash");
    if let Some(expected) = &poll_token_hash {
        if let Some(proof) = headers.get("x-qr-poll-token") {
            let proof = proof.to_str().map_err(|_| Error::unauthorized())?;
            if !bool::from(hash(proof).as_bytes().ct_eq(expected.as_bytes())) {
                return Err(Error::unauthorized());
            }
        } else {
            let jwt = Jwt::decode(bearer(&headers)?)?;
            let principal = authenticate_local(&state, jwt, client).await?;
            principal.qr_approver()?;
            if principal.tenant_id != tenant_id || principal.user["role"] != "admin" {
                return Err(Error::forbidden());
            }
            if !pending {
                return Ok(Json(json!({"status":"expired"})));
            }
            let mut display = qr_requester(&row);
            display["status"] = json!("pending");
            display["admin"] = json!(true);
            display["expires_at"] = json!(stamp(row.get("expires_at")));
            return Ok(Json(display));
        }
    }
    if pending {
        return Ok(Json(json!({"status":"pending"})));
    }
    let mut tx = state.store.pool.begin().await?;
    let claimed = sqlx::query(
        "DELETE FROM qr_logins WHERE id = ? AND tenant_id = ? AND expires_at > ? AND approved_user_id IS NOT NULL
         RETURNING approved_user_id, approved_auth_version",
    )
    .bind(&id)
    .bind(tenant_id)
    .bind(now())
    .fetch_optional(&mut *tx)
    .await?;
    let Some(claimed) = claimed else {
        return Ok(Json(json!({"status":"expired"})));
    };
    let admin = poll_token_hash.is_some();
    let user = sqlx::query("SELECT * FROM users WHERE id = ? AND tenant_id = ? AND disabled = 0")
        .bind(claimed.get::<&str, _>("approved_user_id"))
        .bind(tenant_id)
        .fetch_optional(&mut *tx)
        .await?;
    let Some(user) = user.filter(|user| {
        (!admin || user.get::<&str, _>("role") == "admin")
            && claimed
                .get::<Option<i64>, _>("approved_auth_version")
                .is_none_or(|version| user.get::<i64, _>("auth_version") == version)
    }) else {
        let log = LoginLog {
            tenant_id,
            username: None,
            user_id: Some(claimed.get("approved_user_id")),
            source: LoginSource::new(client, &headers),
        };
        log.record(&mut tx, "qr", "failure", Some("qr_account_changed"))
            .await?;
        tx.commit().await?;
        return Ok(Json(json!({"status":"expired"})));
    };
    let mut tokens = if admin {
        let expires = now() / 1000 + ADMIN_QR_ACCESS_SECONDS;
        let access = sign(&state, &user, SessionKind::AdminQr, expires);
        json!({"access_token":access,"expires_in":ADMIN_QR_ACCESS_SECONDS,"expires_at":stamp(expires * 1000)})
    } else {
        issue(&state, &mut tx, &user, SessionKind::UserOnly).await?
    };
    tokens["user"] = user_value(&user);
    let log = LoginLog {
        tenant_id,
        username: Some(user.get("username")),
        user_id: Some(user.get("id")),
        source: LoginSource::new(client, &headers),
    };
    log.record(&mut tx, "qr", "success", None).await?;
    tx.commit().await?;
    Ok(Json(json!({"status":"approved","tokens":tokens})))
}
