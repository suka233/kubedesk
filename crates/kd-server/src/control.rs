use std::{
    net::{IpAddr, SocketAddr},
    sync::{Arc, atomic::Ordering},
    time::Duration,
};

use anyhow::{Context, Result, bail, ensure};
use base64::{Engine, prelude::BASE64_URL_SAFE_NO_PAD};
use futures::StreamExt;
use kd_crypto::PublicIdentity;
use kd_proto::v1::{
    AddressCandidate, ConnectError, ConnectErrorCode, ConnectPlan, Heartbeat, IncomingConnection,
    Register, RegisterResult, RegisterStatus, RelayEndpoint, RendezvousMessage, TransportKind,
    rendezvous_message::Payload,
};
use kd_transport::Link;
use tokio::{sync::mpsc, time::Instant};

use crate::{OnlineDevice, State, relay, wire::Channel};
use serde_json::json;

pub(crate) async fn serve(
    state: Arc<State>,
    link: Arc<dyn Link>,
    tls_peer: Option<PublicIdentity>,
) {
    let connection = state.next_connection.fetch_add(1, Ordering::Relaxed);
    let kind = link.metrics().kind;
    tracing::info!(connection, transport = ?kind, "connection established");
    let mut shutdown = state.shutdown.subscribe();
    if !*shutdown.borrow() {
        tokio::select! {
            result = handle(&state, link.clone(), tls_peer, connection) => {
                if let Err(error) = result { tracing::debug!(connection, %error, "connection protocol ended"); }
            }
            _ = shutdown.changed() => {},
        }
    }
    link.close("connection ended");
    if let Err(error) = crate::api::activity::end_connection(&state, connection).await {
        tracing::error!(%error,"session cleanup failed");
    }
    state
        .online
        .lock()
        .await
        .retain(|_, device| device.connection != connection);
    tracing::info!(connection, transport = ?kind, "connection closed");
}

async fn handle(
    state: &Arc<State>,
    link: Arc<dyn Link>,
    tls_peer: Option<PublicIdentity>,
    connection: u64,
) -> Result<()> {
    let mut channel = tokio::time::timeout(
        Duration::from_secs(5),
        Channel::accept(link, &state.identity, tls_peer),
    )
    .await??;
    let first = tokio::time::timeout(Duration::from_secs(15), channel.receive()).await??;
    if let Some(Payload::RelayBind(bind)) = first.payload {
        return relay::bind(state, channel, bind).await;
    }
    let (outgoing, mut receive) = mpsc::channel(32);
    process(state, &mut channel, first, connection, &outgoing).await?;
    let mut last_seen = Instant::now();
    loop {
        tokio::select! {
            bytes = channel.reader.next() => {
                let bytes = bytes.context("control EOF")??;
                let message = channel.decode(&bytes)?;
                process(state, &mut channel, message, connection, &outgoing).await?;
                last_seen = Instant::now();
            }
            message = receive.recv() => {
                if let Some(payload) = message.and_then(|m: RendezvousMessage| m.payload) { channel.send(payload).await?; }
            }
            _ = tokio::time::sleep_until(last_seen + Duration::from_secs(15)) => bail!("heartbeat timeout"),
        }
    }
}

async fn process(
    state: &Arc<State>,
    channel: &mut Channel,
    message: RendezvousMessage,
    connection: u64,
    outgoing: &mpsc::Sender<RendezvousMessage>,
) -> Result<()> {
    match message.payload {
        None => {}
        Some(Payload::Heartbeat(_)) => {
            state.store.seen(channel.noise.peer_identity()).await?;
            channel.send(Payload::Heartbeat(Heartbeat {})).await?;
        }
        Some(Payload::Register(request)) => {
            register(state, channel, request, connection, outgoing).await?
        }
        Some(Payload::ConnectRequest(request)) => {
            validate_candidates(&request.candidates)?;
            let target = request.target_id.to_ascii_lowercase();
            let controller = state
                .online
                .lock()
                .await
                .values()
                .find(|device| device.connection == connection)
                .cloned();
            let Some(controller) = controller else {
                channel
                    .send(Payload::ConnectError(ConnectError {
                        code: ConnectErrorCode::Rejected as i32,
                    }))
                    .await?;
                return Ok(());
            };
            let device = state
                .online
                .lock()
                .await
                .get(&target)
                .filter(|device| !device.controller_only)
                .cloned();
            let Some(device) = device else {
                let exists = kd_proto::validate_device_id(&target).is_ok()
                    && state.store.exists(&target).await?;
                let code = if exists {
                    ConnectErrorCode::Offline
                } else {
                    ConnectErrorCode::NotFound
                };
                channel
                    .send(Payload::ConnectError(ConnectError { code: code as i32 }))
                    .await?;
                return Ok(());
            };
            let Some((tenant_id, needs_approval)) = sqlx::query_as::<_, (String, bool)>(
                "SELECT d.tenant_id, d.pending_approval = 1 AND EXISTS (
                     SELECT 1 FROM settings s
                     WHERE s.id = 'tenant:' || d.tenant_id AND s.tenant_id = d.tenant_id
                       AND json_extract(s.value, '$.registration_mode') = 'approval'
                 )
                 FROM devices d WHERE d.id = ? AND d.pubkey = ? AND d.controller_only = 0",
            )
            .bind(&target)
            .bind(device.key.as_bytes().as_slice())
            .fetch_optional(&state.store.pool)
            .await?
            else {
                channel
                    .send(Payload::ConnectError(ConnectError {
                        code: ConnectErrorCode::Offline as i32,
                    }))
                    .await?;
                return Ok(());
            };
            if needs_approval {
                channel
                    .send(Payload::ConnectError(ConnectError {
                        code: ConnectErrorCode::PendingApproval as i32,
                    }))
                    .await?;
                return Ok(());
            }
            let tenant_id = tenant_id.as_str();
            let mut scopes = Vec::new();
            let mut user: Option<String> = None;
            let mut authorized = false;
            let mut agent_authorization = None;
            if !request.connect_code.is_empty() {
                match crate::api::integrations::consume_code(
                    state,
                    &request.connect_code,
                    tenant_id,
                    &target,
                )
                .await
                {
                    Ok((granted, actor, agent)) => {
                        scopes = granted;
                        user = actor;
                        agent_authorization = agent;
                        authorized = true;
                    }
                    Err(_) => {
                        channel
                            .send(Payload::ConnectError(ConnectError {
                                code: ConnectErrorCode::Rejected as i32,
                            }))
                            .await?;
                        return Ok(());
                    }
                }
            }
            let token = match state.relays.lock().await.issue(controller.key, device.key) {
                Ok(token) => token,
                Err(error) => {
                    tracing::warn!(%error, "relay plan unavailable");
                    channel
                        .send(Payload::ConnectError(ConnectError {
                            code: ConnectErrorCode::InternalError as i32,
                        }))
                        .await?;
                    return Ok(());
                }
            };
            let session_id = BASE64_URL_SAFE_NO_PAD.encode(&token);
            if user.is_none() {
                user = sqlx::query_scalar(
                    "SELECT u.id FROM devices d
                     JOIN users u ON u.id = d.owner_id AND u.tenant_id = d.tenant_id
                     WHERE d.tenant_id = ? AND d.id = ? AND d.pubkey = ?",
                )
                .bind(tenant_id)
                .bind(&controller.id)
                .bind(controller.key.as_bytes().as_slice())
                .fetch_optional(&state.store.pool)
                .await?;
            }
            let inserted = sqlx::query(
                "INSERT INTO sessions (id,controller_device_id,controller_user_id,device_id,device_key,
                     controller_connection,device_connection,path,started_at,agent_token_id,tenant_id)
                 SELECT ?, ?, ?, d.id, d.pubkey, ?, ?, 'direct', ?, ?, d.tenant_id
                 FROM devices d WHERE d.tenant_id = ? AND d.id = ? AND d.pubkey = ? AND d.controller_only = 0",
            )
            .bind(&session_id)
            .bind(&controller.id)
            .bind(&user)
            .bind(controller.connection as i64)
            .bind(device.connection as i64)
            .bind(crate::api::now())
            .bind(agent_authorization.as_ref().map(|v| &v.token_id))
            .bind(tenant_id)
            .bind(&device.id)
            .bind(device.key.as_bytes().as_slice())
            .execute(&state.store.pool)
            .await?
            .rows_affected();
            if inserted == 0 {
                state
                    .relays
                    .lock()
                    .await
                    .cancel(&token.as_slice().try_into().expect("issued token length"));
                channel
                    .send(Payload::ConnectError(ConnectError {
                        code: ConnectErrorCode::Offline as i32,
                    }))
                    .await?;
                return Ok(());
            }
            let mut actor = json!({"device_id":controller.id});
            if let Some(user) = &user {
                actor["user_id"] = json!(user);
            }
            state.audit(tenant_id,"session_start",actor,Some(&device.id),json!({"session_id":session_id,"path":"direct","confirmed":false,"server_authorized":authorized})).await?;
            let mut candidates = request.candidates;
            merge_candidates(&mut candidates, controller.candidates);
            if let Some(observed) = controller.observed {
                merge_candidates(&mut candidates, vec![observed]);
            }
            let incoming = IncomingConnection {
                token: token.clone(),
                controller_public_key: controller.key.to_bytes().to_vec(),
                controller_candidates: candidates,
                controller_id: controller.id,
                controller_name: controller.name,
                server_authorized: authorized,
                scopes,
                session_id: session_id.clone(),
                agent_authorization: agent_authorization.map(Box::new),
                controller_source_ip: controller
                    .link
                    .metrics()
                    .peer_addr
                    .filter(|_| controller.link.metrics().kind == kd_transport::TransportKind::Quic)
                    .map(|address| address.ip().to_string())
                    .unwrap_or_default(),
            };
            if device
                .outgoing
                .try_send(RendezvousMessage {
                    payload: Some(Payload::IncomingConnection(incoming)),
                })
                .is_err()
            {
                crate::api::activity::finish(state, &session_id, 0, "target_unavailable").await?;
                state
                    .relays
                    .lock()
                    .await
                    .cancel(&token.as_slice().try_into().expect("issued token length"));
                channel
                    .send(Payload::ConnectError(ConnectError {
                        code: ConnectErrorCode::Offline as i32,
                    }))
                    .await?;
                return Ok(());
            }
            let discovery = state.current_discovery().await?;
            let relay = &discovery.relay;
            channel
                .send(Payload::ConnectPlan(ConnectPlan {
                    token,
                    device_public_key: device.key.to_bytes().to_vec(),
                    device_candidates: device.candidates,
                    relay_endpoints: vec![
                        RelayEndpoint {
                            transport: TransportKind::Quic as i32,
                            address: relay.quic.clone(),
                        },
                        RelayEndpoint {
                            transport: TransportKind::WebSocket as i32,
                            address: relay.ws.clone(),
                        },
                    ],
                    session_id,
                }))
                .await?;
        }
        Some(Payload::SessionReport(report)) => {
            crate::api::activity::report(state, channel.noise.peer_identity(), report.clone())
                .await?;
            channel.send(Payload::SessionReport(report)).await?;
        }
        Some(Payload::DeviceClaim(claim)) => {
            ensure!((6..=128).contains(&claim.code.len()), "invalid claim code");
            sqlx::query(
                "UPDATE devices SET claim_hash = ?, claim_expires_at = ?
                 WHERE pubkey = ? AND owner_id IS NULL",
            )
            .bind(crate::api::hash(&claim.code))
            .bind(crate::api::now() + 300_000)
            .bind(channel.noise.peer_identity().as_bytes().as_slice())
            .execute(&state.store.pool)
            .await?;
            // Acknowledge receipt regardless of ownership.
            channel
                .send(Payload::DeviceClaim(kd_proto::v1::DeviceClaim {
                    code: String::new(),
                }))
                .await?;
        }
        _ => bail!("unexpected control message"),
    }
    Ok(())
}

async fn register(
    state: &Arc<State>,
    channel: &mut Channel,
    request: Register,
    connection: u64,
    outgoing: &mpsc::Sender<RendezvousMessage>,
) -> Result<()> {
    let key = request
        .ed25519_public_key
        .as_slice()
        .try_into()
        .ok()
        .and_then(|bytes| PublicIdentity::from_bytes(bytes).ok());
    if key != Some(channel.noise.peer_identity()) {
        channel
            .send(Payload::RegisterResult(RegisterResult {
                status: RegisterStatus::InvalidKey as i32,
                observed_candidate: None,
                id: String::new(),
            }))
            .await?;
        return Ok(());
    }
    ensure!(request.device_name.len() <= 128, "device name too long");
    ensure!(
        request.os_version.len() <= 128 && request.app_version.len() <= 128,
        "version metadata too long"
    );
    validate_candidates(&request.local_candidates)?;
    let key = channel.noise.peer_identity();
    let (status, id, tenant_id) = match state.store.register(key, &request).await {
        Ok(Ok((id, tenant_id))) => (RegisterStatus::Success, id, Some(tenant_id)),
        Ok(Err(status)) => (status, String::new(), None),
        Err(error) => {
            tracing::error!(%error, "registration persistence failed");
            (RegisterStatus::InternalError, String::new(), None)
        }
    };
    let observed = if channel.link.metrics().kind == kd_transport::TransportKind::Quic {
        channel.link.metrics().peer_addr.map(candidate)
    } else {
        None
    };
    if let Some(tenant_id) = &tenant_id {
        state
            .audit(
                tenant_id,
                "device_registered",
                json!({"device_id":id}),
                Some(&id),
                json!({"name":request.device_name}),
            )
            .await?;
        let mut candidates = request.local_candidates;
        if let Some(observed) = &observed {
            merge_candidates(&mut candidates, vec![observed.clone()]);
        }
        let mut online = state.online.lock().await;
        online.retain(|_, old| {
            if old.key != key {
                return true;
            }
            if old.connection != connection {
                old.link.close("registration replaced");
            }
            false
        });
        online.insert(
            id.clone(),
            OnlineDevice {
                connection,
                key,
                id: id.clone(),
                name: request.device_name,
                candidates,
                observed: observed.clone(),
                outgoing: outgoing.clone(),
                link: channel.link.clone(),
                controller_only: request.controller_only,
            },
        );
    } else if status == RegisterStatus::IdTaken {
        let requested = request.id.to_ascii_lowercase();
        let owner_tenant: Option<String> =
            sqlx::query_scalar("SELECT tenant_id FROM devices WHERE id = ?")
                .bind(&requested)
                .fetch_optional(&state.store.pool)
                .await?;
        if let Some(tenant_id) = owner_tenant {
            state
                .audit(
                    &tenant_id,
                    "id_conflict",
                    json!({}),
                    Some(&requested),
                    json!({}),
                )
                .await?;
        }
    }
    channel
        .send(Payload::RegisterResult(RegisterResult {
            status: status as i32,
            observed_candidate: if status == RegisterStatus::Success {
                observed
            } else {
                None
            },
            id: id.clone(),
        }))
        .await?;
    if let Some(tenant_id) = tenant_id.as_deref()
        && !request.controller_only
    {
        crate::api::policy::push_one(state, tenant_id, &id).await?;
    }
    Ok(())
}

pub(crate) fn candidate(addr: SocketAddr) -> AddressCandidate {
    AddressCandidate {
        address: addr.ip().to_string(),
        port: u32::from(addr.port()),
    }
}

fn validate_candidates(candidates: &[AddressCandidate]) -> Result<()> {
    ensure!(candidates.len() <= 64, "too many address candidates");
    for candidate in candidates {
        let ip: IpAddr = candidate.address.parse().context("invalid candidate IP")?;
        ensure!(
            !ip.is_unspecified() && !ip.is_multicast() && (1..=65535).contains(&candidate.port),
            "invalid address candidate"
        );
    }
    Ok(())
}

fn merge_candidates(into: &mut Vec<AddressCandidate>, candidates: Vec<AddressCandidate>) {
    for candidate in candidates {
        if !into.contains(&candidate) {
            into.push(candidate);
        }
    }
}
