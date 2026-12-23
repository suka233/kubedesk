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
    AddressCandidate, ConnectError, ConnectErrorCode, ConnectPlan, ConnectRequest, Heartbeat,
    IncomingConnection, Register, RegisterResult, RegisterStatus, RelayEndpoint, RendezvousMessage,
    TransportKind, rendezvous_message::Payload,
};
use kd_transport::Link;
use sqlx::Row;
use tokio::{
    io::AsyncWriteExt,
    sync::{mpsc, watch},
    time::Instant,
};

use crate::{
    OnlineDevice, State, api,
    client_address::ControlAddress,
    db::{Registration, RegistrationPolicy},
    platform, relay,
    wire::Channel,
};
use serde_json::json;

const CONTROL_IDLE_TIMEOUT: Duration = Duration::from_secs(45);

pub(crate) async fn serve(
    state: Arc<State>,
    link: Arc<dyn Link>,
    tls_peer: Option<PublicIdentity>,
    address: ControlAddress,
) {
    let connection = state.next_connection.fetch_add(1, Ordering::Relaxed);
    let kind = link.metrics().kind;
    tracing::info!(connection, transport = ?kind, "connection established");
    let mut shutdown = state.shutdown.subscribe();
    if !*shutdown.borrow() {
        tokio::select! {
            result = handle(&state, link.clone(), tls_peer, connection, address) => {
                if let Err(error) = result { tracing::debug!(connection, %error, "connection protocol ended"); }
            }
            _ = shutdown.changed() => {},
        }
    }
    link.close("connection ended");
    let reason = if state.platform.is_some() && *shutdown.borrow() {
        "server_shutdown"
    } else {
        "control_disconnected"
    };
    let mut online = state.online.lock().await;
    let mut sessions = state.sessions.lock().await;
    online.retain(|_, device| device.connection != connection);
    drop(online);
    if let Err(error) =
        api::activity::end_connection(&state, &mut sessions, connection, reason).await
    {
        tracing::error!(%error,"session cleanup failed");
    }
    tracing::info!(connection, transport = ?kind, "connection closed");
}

async fn handle(
    state: &Arc<State>,
    link: Arc<dyn Link>,
    tls_peer: Option<PublicIdentity>,
    connection: u64,
    address: ControlAddress,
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
    let (kick, mut kicked) = watch::channel(false);
    let control = Control {
        connection,
        address,
        outgoing,
        kick,
    };
    process(state, &mut channel, first, &control).await?;
    let mut last_seen = Instant::now();
    loop {
        tokio::select! {
            _ = kicked.changed() => {
                // Give queued termination notifications a chance to reach both peers.
                let _ = tokio::time::timeout(Duration::from_millis(250), async {
                    while let Ok(message) = receive.try_recv() {
                        if let Some(payload) = message.payload {
                            channel.send(payload).await?;
                        }
                    }
                    channel.writer.shutdown().await?;
                    channel.link.closed().await;
                    Ok::<_, anyhow::Error>(())
                }).await;
                return Ok(());
            }
            bytes = channel.reader.next() => {
                let bytes = bytes.context("control EOF")??;
                let message = channel.decode(&bytes)?;
                process(state, &mut channel, message, &control).await?;
                last_seen = Instant::now();
            }
            message = receive.recv() => {
                if let Some(payload) = message.and_then(|m: RendezvousMessage| m.payload) { channel.send(payload).await?; }
            }
            _ = tokio::time::sleep_until(last_seen + CONTROL_IDLE_TIMEOUT) => bail!("heartbeat timeout"),
        }
    }
}

struct Control {
    connection: u64,
    address: ControlAddress,
    outgoing: mpsc::Sender<RendezvousMessage>,
    kick: watch::Sender<bool>,
}

async fn process(
    state: &Arc<State>,
    channel: &mut Channel,
    message: RendezvousMessage,
    control: &Control,
) -> Result<()> {
    match message.payload {
        None => {}
        Some(Payload::Heartbeat(_)) => {
            let ip = state
                .platform
                .as_ref()
                .map(|_| control.address.ip(&*channel.link));
            state.store.seen(channel.noise.peer_identity(), ip).await?;
            channel.send(Payload::Heartbeat(Heartbeat {})).await?;
        }
        Some(Payload::RegistrationSessions(list)) => {
            let next = tokio::time::timeout(Duration::from_secs(5), channel.receive()).await??;
            let Some(Payload::Register(request)) = next.payload else {
                bail!("session list must be followed by registration");
            };
            register(
                state,
                channel,
                request,
                control,
                Some(&list.active_session_ids),
            )
            .await?;
        }
        Some(Payload::Register(request)) => {
            register(state, channel, request, control, None).await?
        }
        Some(Payload::ConnectRequest(request)) => {
            connect(state, channel, control, request).await?;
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

async fn connect(
    state: &State,
    channel: &mut Channel,
    control: &Control,
    request: ConnectRequest,
) -> Result<()> {
    let runtime = state.platform.as_ref();
    let bans = match runtime {
        Some(runtime) => Some(runtime.bans.read().await),
        None => None,
    };
    let mut attempt = ConnectAttempt {
        state,
        platform: runtime.zip(bans.as_deref()),
        target: request.target_id.to_ascii_lowercase(),
        ip: runtime.and_then(|_| control.address.ip(&*channel.link)),
        controller_id: String::new(),
        controller_user: None,
    };
    let result = attempt
        .plan(control.connection, channel.noise.peer_identity(), request)
        .await;
    let payload = match result {
        Ok(Ok(plan)) => Payload::ConnectPlan(plan),
        Ok(Err(code)) => {
            attempt.record(Err(code)).await;
            Payload::ConnectError(ConnectError { code: code as i32 })
        }
        Err(error) => {
            attempt.record(Err(ConnectErrorCode::InternalError)).await;
            return Err(error);
        }
    };
    drop(bans);
    channel.send(payload).await
}

struct ConnectAttempt<'a> {
    state: &'a State,
    platform: Option<(&'a platform::Runtime, &'a platform::Bans)>,
    target: String,
    ip: Option<IpAddr>,
    controller_id: String,
    controller_user: Option<String>,
}

impl ConnectAttempt<'_> {
    async fn record(&self, outcome: std::result::Result<&str, ConnectErrorCode>) {
        if let Some((runtime, _)) = self.platform {
            runtime
                .connected(
                    self.state,
                    &self.controller_id,
                    self.ip,
                    self.controller_user.as_deref(),
                    &self.target,
                    outcome,
                )
                .await;
        }
    }

    async fn plan(
        &mut self,
        connection: u64,
        key: PublicIdentity,
        request: ConnectRequest,
    ) -> Result<std::result::Result<ConnectPlan, ConnectErrorCode>> {
        use ConnectErrorCode as Code;

        let state = self.state;
        let (controller, device) = {
            let online = state.online.lock().await;
            let controller = online
                .values()
                .find(|device| device.connection == connection)
                .cloned();
            let device = online
                .get(&self.target)
                .filter(|device| !device.controller_only)
                .cloned();
            (controller, device)
        };
        if let Some(controller) = &controller {
            self.controller_id.clone_from(&controller.id);
        }

        let mut account_tenant = None;
        if let Some((_, bans)) = self.platform {
            // The authenticated device key proves ownership of this registration.
            // A transferable connection code does not identify its holder.
            let account: Option<(String, String, Option<String>)> = sqlx::query_as(
                "SELECT d.id, d.tenant_id, u.id FROM devices d
                 LEFT JOIN users u ON u.id = d.owner_id AND u.tenant_id = d.tenant_id AND u.disabled = 0
                 WHERE d.pubkey = ?",
            )
            .bind(key.as_bytes().as_slice())
            .fetch_optional(&state.store.pool)
            .await?;
            if let Some((id, tenant, user)) = account {
                self.controller_id = id;
                self.controller_user = user;
                if self.controller_user.is_some() {
                    account_tenant = Some(tenant);
                }
            }
            let at = api::now();
            if bans.contains(&self.controller_id, self.ip, at)
                || bans.contains(&self.target, device.as_ref().and_then(OnlineDevice::ip), at)
            {
                return Ok(Err(Code::Blocked));
            }
        }
        validate_candidates(&request.candidates)?;
        let Some(controller) = controller else {
            return Ok(Err(Code::Rejected));
        };

        let target = if device.is_some()
            || (self.platform.is_some() && kd_proto::validate_device_id(&self.target).is_ok())
        {
            sqlx::query(
                "SELECT d.tenant_id, d.pubkey, d.controller_only, d.pending_approval = 1 AND EXISTS (
                     SELECT 1 FROM settings s
                     WHERE s.id = 'tenant:' || d.tenant_id AND s.tenant_id = d.tenant_id
                       AND json_extract(s.value, '$.registration_mode') = 'approval'
                 ) AS needs_approval, EXISTS (
                     SELECT 1 FROM devices c
                     JOIN users u ON u.id = c.owner_id AND u.tenant_id = c.tenant_id AND u.disabled = 0
                     WHERE c.pubkey = ? AND c.tenant_id = d.tenant_id AND c.owner_id = d.owner_id
                 ) AS controller_owns_device
                 FROM devices d WHERE d.id = ?",
            )
            .bind(key.as_bytes().as_slice())
            .bind(&self.target)
            .fetch_optional(&state.store.pool)
            .await?
        } else {
            None
        };
        let tenant = target.as_ref().map(|row| row.get::<&str, _>("tenant_id"));
        let managed = account_tenant
            .as_deref()
            .zip(tenant)
            .is_some_and(|(a, b)| a == b);
        let untrusted = self
            .platform
            .filter(|_| !managed)
            .map(|(runtime, _)| runtime);
        if let Some(runtime) = untrusted
            && !runtime
                .traffic()
                .connect(&controller.id, self.ip, Instant::now())
        {
            return Ok(Err(Code::RateLimited));
        }
        let Some(device) = device else {
            let exists = if self.platform.is_some() {
                target.is_some()
            } else {
                kd_proto::validate_device_id(&self.target).is_ok()
                    && state.store.exists(&self.target).await?
            };
            return Ok(Err(if exists {
                Code::Offline
            } else {
                Code::NotFound
            }));
        };
        let Some(target) = target.as_ref().filter(|row| {
            !row.get::<bool, _>("controller_only")
                && row.get::<&[u8], _>("pubkey") == device.key.as_bytes().as_slice()
        }) else {
            return Ok(Err(Code::Offline));
        };
        let tenant_id = target.get::<&str, _>("tenant_id");
        if target.get::<bool, _>("needs_approval") {
            return Ok(Err(Code::PendingApproval));
        }

        let authorize = async || {
            if request.connect_code.is_empty() {
                Ok((Vec::new(), None, None))
            } else {
                api::integrations::consume_code(
                    state,
                    &request.connect_code,
                    tenant_id,
                    &self.target,
                )
                .await
            }
        };
        let authorization = if self.platform.is_none() {
            match authorize().await {
                Ok(authorization) => Some(authorization),
                Err(_) => return Ok(Err(Code::Rejected)),
            }
        } else {
            None
        };
        let token = match state
            .relays
            .lock()
            .await
            .issue(controller.key, device.key, managed)
        {
            Ok(token) => token,
            Err(error) => {
                tracing::warn!(%error, "relay plan unavailable");
                return Ok(Err(Code::InternalError));
            }
        };
        let session_id = BASE64_URL_SAFE_NO_PAD.encode(token);
        if let Some(runtime) = untrusted
            && !runtime.traffic().reserve_target(
                &controller.id,
                &device.id,
                &session_id,
                Instant::now(),
            )
        {
            state.relays.lock().await.cancel(&token);
            return Ok(Err(Code::RateLimited));
        }

        let result = async {
            let (scopes, mut user, agent_authorization) = match authorization {
                Some(authorization) => authorization,
                None => match authorize().await {
                    Ok(authorization) => authorization,
                    Err(_) => return Ok(Err(Code::Rejected)),
                },
            };
            let authorized = !request.connect_code.is_empty();
            if user.is_none() {
                if self.platform.is_some() {
                    if managed {
                        user.clone_from(&self.controller_user);
                    }
                } else {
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
            }
            let inserted = sqlx::query(
                "INSERT INTO sessions (id,controller_device_id,controller_user_id,device_id,device_key,
                     controller_connection,device_connection,path,started_at,agent_token_id,tenant_id,
                     controller_ip,device_ip)
                 SELECT ?, ?, ?, d.id, d.pubkey, ?, ?, 'direct', ?, ?, d.tenant_id, ?, ?
                 FROM devices d WHERE d.tenant_id = ? AND d.id = ? AND d.pubkey = ? AND d.controller_only = 0",
            )
            .bind(&session_id)
            .bind(&controller.id)
            .bind(&user)
            .bind(controller.connection as i64)
            .bind(device.connection as i64)
            .bind(api::now())
            .bind(agent_authorization.as_ref().map(|v| &v.token_id))
            .bind(self.ip.map(|ip| ip.to_string()))
            .bind(self.platform.and_then(|_| device.ip()).map(|ip| ip.to_string()))
            .bind(tenant_id)
            .bind(&device.id)
            .bind(device.key.as_bytes().as_slice())
            .execute(&state.store.pool)
            .await?
            .rows_affected();
            if inserted == 0 {
                return Ok(Err(Code::Offline));
            }
            let mut actor = json!({"device_id": controller.id});
            if let Some(user) = &user {
                actor["user_id"] = json!(user);
            }
            state.audit(
                tenant_id,
                "session_start",
                actor,
                Some(&device.id),
                json!({"session_id": session_id, "path": "direct", "confirmed": false, "server_authorized": authorized}),
            ).await?;
            let mut candidates = request.candidates;
            merge_candidates(&mut candidates, controller.candidates);
            if let Some(observed) = controller.observed {
                merge_candidates(&mut candidates, vec![observed]);
            }
            let incoming = IncomingConnection {
                token: token.to_vec(),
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
                controller_owns_device: target.get("controller_owns_device"),
            };
            let Ok(permit) = device.outgoing.try_reserve() else {
                api::activity::finish(state, &session_id, 0, "target_unavailable").await?;
                return Ok(Err(Code::Offline));
            };
            let discovery = state.current_discovery().await?;
            self.record(Ok(&session_id)).await;
            permit.send(RendezvousMessage { payload: Some(Payload::IncomingConnection(incoming)) });
            Ok(Ok(ConnectPlan {
                token: token.to_vec(),
                device_public_key: device.key.to_bytes().to_vec(),
                device_candidates: device.candidates,
                relay_endpoints: vec![
                    RelayEndpoint { transport: TransportKind::Quic as i32, address: discovery.relay.quic },
                    RelayEndpoint { transport: TransportKind::WebSocket as i32, address: discovery.relay.ws },
                ],
                session_id: session_id.clone(),
            }))
        }.await;
        if !matches!(result, Ok(Ok(_))) {
            state.relays.lock().await.cancel(&token);
            if let Some(runtime) = untrusted {
                runtime
                    .traffic()
                    .settle_target(&session_id, false, Instant::now());
            }
        }
        result
    }
}

async fn register(
    state: &Arc<State>,
    channel: &mut Channel,
    request: Register,
    control: &Control,
    active_session_ids: Option<&[String]>,
) -> Result<()> {
    let runtime = state.platform.as_ref();
    let ip = runtime.and_then(|_| control.address.ip(&*channel.link));
    let key = channel.noise.peer_identity();
    let requested_key = request
        .ed25519_public_key
        .as_slice()
        .try_into()
        .ok()
        .and_then(|bytes| PublicIdentity::from_bytes(bytes).ok());
    if requested_key != Some(key) {
        if let Some(runtime) = runtime {
            runtime
                .registration(
                    state,
                    &request,
                    &Registration::rejected(RegisterStatus::InvalidKey, &request),
                    ip,
                )
                .await;
        }
        channel
            .send(Payload::RegisterResult(RegisterResult {
                status: RegisterStatus::InvalidKey as i32,
                observed_candidate: None,
                id: String::new(),
            }))
            .await?;
        return Ok(());
    }
    let validation = (|| {
        ensure!(request.device_name.len() <= 128, "device name too long");
        ensure!(
            request.os_version.len() <= 128 && request.app_version.len() <= 128,
            "version metadata too long"
        );
        validate_candidates(&request.local_candidates)
    })();
    if let Err(error) = validation {
        if let Some(runtime) = runtime {
            runtime
                .registration(
                    state,
                    &request,
                    &Registration::rejected(RegisterStatus::Rejected, &request),
                    ip,
                )
                .await;
        }
        return Err(error);
    }
    let bans = match runtime {
        Some(runtime) => Some(runtime.bans.read().await),
        None => None,
    };
    let policy = runtime
        .zip(bans.as_deref())
        .map(|(runtime, bans)| RegistrationPolicy { runtime, bans, ip });
    let attempt = match state.store.register(key, &request, policy).await {
        Ok(attempt) => attempt,
        Err(error) => {
            tracing::error!(%error, "registration persistence failed");
            Registration::rejected(RegisterStatus::InternalError, &request)
        }
    };
    if let Some(runtime) = runtime {
        runtime.registration(state, &request, &attempt, ip).await;
    }
    let success = attempt.status == RegisterStatus::Success;
    let observed = if success && channel.link.metrics().kind == kd_transport::TransportKind::Quic {
        channel.link.metrics().peer_addr.map(candidate)
    } else {
        None
    };
    if success {
        state
            .audit(
                &attempt.tenant_id,
                "device_registered",
                json!({"device_id": attempt.id}),
                Some(&attempt.id),
                json!({"name": request.device_name}),
            )
            .await?;
        let mut candidates = request.local_candidates;
        if let Some(observed) = &observed {
            merge_candidates(&mut candidates, vec![observed.clone()]);
        }
        let mut online = state.online.lock().await;
        let mut sessions = state.sessions.lock().await;
        // Serialize replacement with disconnect cleanup so the new list also
        // covers sessions on the connection we are about to replace.
        if let Some(old) = online
            .values()
            .find(|old| old.key == key && old.connection != control.connection)
        {
            old.link.close("registration replaced");
            api::activity::end_connection(
                state,
                &mut sessions,
                old.connection,
                "control_disconnected",
            )
            .await?;
        }
        if !request.controller_only {
            api::activity::reconcile(
                state,
                &mut sessions,
                key,
                control.connection,
                active_session_ids,
            )
            .await?;
        }
        online.retain(|_, old| old.key != key);
        online.insert(
            attempt.id.clone(),
            OnlineDevice {
                connection: control.connection,
                key,
                id: attempt.id.clone(),
                name: request.device_name,
                candidates,
                observed: observed.clone(),
                outgoing: control.outgoing.clone(),
                link: channel.link.clone(),
                controller_only: request.controller_only,
                address: control.address,
                kick: control.kick.clone(),
            },
        );
    } else if attempt.status == RegisterStatus::IdTaken {
        let owner_tenant: Option<String> =
            sqlx::query_scalar("SELECT tenant_id FROM devices WHERE id = ?")
                .bind(&attempt.id)
                .fetch_optional(&state.store.pool)
                .await?;
        if let Some(tenant_id) = owner_tenant {
            state
                .audit(
                    &tenant_id,
                    "id_conflict",
                    json!({}),
                    Some(&attempt.id),
                    json!({}),
                )
                .await?;
        }
    }
    drop(bans);
    channel
        .send(Payload::RegisterResult(RegisterResult {
            status: attempt.status as i32,
            observed_candidate: observed,
            id: if success {
                attempt.id.clone()
            } else {
                String::new()
            },
        }))
        .await?;
    if success && !request.controller_only {
        api::policy::push_one(state, &attempt.tenant_id, &attempt.id).await?;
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
