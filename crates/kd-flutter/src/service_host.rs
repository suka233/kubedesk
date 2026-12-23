use crate::{
    api::*,
    assistance,
    runtime::{emit, emit_approval_mode, emit_incoming_closed, permission_names},
};
use kd_agent::{
    control::{decode, encode},
    control_client::Client,
    control_protocol::{Command, Snapshot},
};
use std::{
    collections::{HashMap, HashSet},
    sync::atomic::{AtomicU64, Ordering},
};
use tokio::sync::watch;

static NEXT_REQUEST: AtomicU64 = AtomicU64::new(1 << 48);
static NEXT_CONNECTION: AtomicU64 = AtomicU64::new(1);

pub(crate) enum Update {
    State(Box<Snapshot>),
    Event(kd_agent::control_protocol::PanelEvent),
}
pub(crate) struct ServiceHost {
    pub client: Client,
    pub states: watch::Receiver<Snapshot>,
    pub events: tokio::sync::broadcast::Receiver<kd_agent::control_protocol::PanelEvent>,
    snapshot: Snapshot,
    approvals: HashMap<u64, String>,
    confirmations: HashMap<String, String>,
    answered_confirmations: HashSet<String>,
    generation: u64,
    activity_sequence: u64,
    pub switch_ready: bool,
    pub near: Option<std::sync::Arc<kd_core::near::Endpoint>>,
    pub near_discovery: Option<(bool, bool)>,
    pub near_dials: Option<tokio::task::JoinHandle<()>>,
    kvm_discovery: Option<tokio::task::JoinHandle<()>>,
}
impl ServiceHost {
    #[cfg(target_os = "linux")]
    pub fn system_status(&self) -> serde_json::Value {
        let snapshot = &self.snapshot;
        serde_json::json!({
            "available": true,
            "enabled": true,
            "hasPassword": snapshot.has_fixed_password,
            "deviceId": snapshot.device_id,
            "sessions": snapshot.sessions.len(),
            "permissionsGranted": snapshot.desktop_unavailable.is_none(),
            "readOnly": snapshot.settings_read_only,
            "drmCapture": snapshot.drm_capture,
            "error": snapshot.desktop_unavailable.as_ref().or(snapshot.error_message.as_ref()),
        })
    }

    #[cfg(target_os = "linux")]
    pub async fn set_drm_capture(&mut self, enabled: bool) -> Result<(), BridgeError> {
        if self.snapshot.drm_capture.is_none() {
            return Err(BridgeError::new(
                "unsupported",
                "The Linux service does not expose DRM capture",
            ));
        }
        self.call(Command::DrmCapture { enabled }).await?;
        self.snapshot.drm_capture = Some(enabled);
        Ok(())
    }

    pub fn security_supported(&self) -> bool {
        self.snapshot.host_security_supported
    }
    pub fn group_chat_supported(&self) -> bool {
        self.snapshot.group_chat_supported
    }
    pub fn claim_target(&self) -> crate::account::ClaimTarget {
        crate::account::ClaimTarget {
            id: self.snapshot.device_id.clone(),
            online: self.snapshot.status == "online",
            publisher: match (self.snapshot.claim_supported, self.snapshot.status.as_str()) {
                (false, _) => Err(kd_sdk::account::DeviceClaimResult::Unsupported),
                (true, "error") => Err(kd_sdk::account::DeviceClaimResult::Failed),
                (true, _) => Ok(crate::account::ClaimPublisher::Service(self.client.clone())),
            },
        }
    }
    pub fn security_state(&self) -> String {
        self.snapshot.security_state().to_string()
    }
    pub fn has_second_screen(&self, id: &str) -> bool {
        self.snapshot
            .second_screens
            .iter()
            .any(|session| session.id == id)
    }
    pub fn kvm_account(&mut self, account: Option<&(String, kd_sdk::account::AccountClient)>) {
        if let Some(task) = self.kvm_discovery.take() {
            task.abort();
        }
        if self.snapshot.near_kvm.is_some() {
            let account = account
                .filter(|(server, _)| {
                    server.trim_end_matches('/') == self.snapshot.server.trim_end_matches('/')
                })
                .map(|(_, client)| client.clone());
            let backend = crate::kvm::Backend::Service(self.client.clone());
            self.kvm_discovery = Some(crate::kvm::discover(backend, account));
        }
    }
    pub async fn next(&mut self) -> Option<Update> {
        loop {
            tokio::select! {
                biased;
                changed = self.states.changed() => return changed.ok().map(|_| Update::State(Box::new(self.states.borrow_and_update().clone()))),
                event = self.events.recv() => match event {
                    Ok(event) => return Some(Update::Event(event)),
                    Err(tokio::sync::broadcast::error::RecvError::Lagged(_)) => continue,
                    Err(tokio::sync::broadcast::error::RecvError::Closed) => return None,
                }
            }
        }
    }
    pub fn same_server(&self, address: &str, key: Option<[u8; 32]>) -> bool {
        self.snapshot.server.trim_end_matches('/') == address.trim_end_matches('/')
            && key.is_some_and(|key| self.snapshot.server_key.as_deref() == Some(key.as_slice()))
    }
    pub fn routing_changed(&self, snapshot: &Snapshot) -> bool {
        self.snapshot.server != snapshot.server || self.snapshot.server_key != snapshot.server_key
    }
    pub fn new(client: Client, states: watch::Receiver<Snapshot>) -> Self {
        Self {
            events: client.events(),
            client,
            states,
            snapshot: Snapshot::default(),
            approvals: HashMap::new(),
            confirmations: HashMap::new(),
            answered_confirmations: HashSet::new(),
            generation: NEXT_CONNECTION.fetch_add(1, Ordering::Relaxed),
            activity_sequence: 0,
            switch_ready: false,
            near: None,
            near_discovery: None,
            near_dials: None,
            kvm_discovery: None,
        }
    }
    pub fn apply(&mut self, snapshot: Snapshot) -> Result<ClientInfo, BridgeError> {
        for old in &self.snapshot.second_screens {
            if !snapshot
                .second_screens
                .iter()
                .any(|session| session.id == old.id)
            {
                if let Some(ended) = snapshot
                    .ended_second_screens
                    .iter()
                    .find(|session| session.id == old.id)
                {
                    publish_second_screen(ended);
                } else {
                    end_second_screen(old.clone(), "network");
                }
            }
        }
        for session in &snapshot.second_screens {
            if !self.snapshot.second_screens.contains(session) {
                publish_second_screen(session);
            }
        }
        if snapshot.collaboration != self.snapshot.collaboration {
            crate::collaboration::host_event("host_collaboration", snapshot.collaboration.clone());
        }
        emit_approval_mode(snapshot.approval_mode);
        emit(NativeEvent {
            kind: "device_name".into(),
            text: snapshot.device_name.clone(),
            ..Default::default()
        });
        let info = ClientInfo {
            device_id: snapshot.device_id.clone(),
            fingerprint: snapshot.fingerprint.clone(),
            status: snapshot.status.clone(),
            one_time_password: snapshot.one_time_password.clone(),
            has_fixed_password: snapshot.has_fixed_password,
            start_error: snapshot.error_code.as_ref().map(|code| {
                BridgeError::new(code, snapshot.error_message.as_deref().unwrap_or_default())
            }),
            retry_at_ms: snapshot.retry_at_ms,
            retry_reason: snapshot.retry_reason.clone(),
        };
        for old in &self.snapshot.sessions {
            if !snapshot.sessions.iter().any(|session| session.id == old.id) {
                if old.app_view.is_some() {
                    crate::display_controls::emit_host_app_view(old.id.clone(), None);
                }
                emit(NativeEvent {
                    kind: "host_ended".into(),
                    session_id: old.id.clone(),
                    text: snapshot
                        .ended_sessions
                        .iter()
                        .find(|end| end.id == old.id)
                        .map(|end| {
                            crate::runtime::end_text(
                                end.reason_code.as_ref().unwrap_or(&end.reason),
                                end.disconnected_by.clone(),
                            )
                        })
                        .unwrap_or_default(),
                    ..Default::default()
                });
            }
        }
        for session in &snapshot.sessions {
            let permissions = decode(&session.permissions).map_err(failure)?;
            let maximum = decode(&session.max_permissions).map_err(failure)?;
            let previous = self
                .snapshot
                .sessions
                .iter()
                .find(|old| old.id == session.id);
            if previous == Some(session) {
                continue;
            }
            if previous.is_none_or(|old| old.voice != session.voice) {
                crate::voice::emit(&session.id, true, session.voice);
            }
            if previous.is_none_or(|old| old.camera != session.camera) {
                crate::camera::emit(&session.id, true, session.camera);
            }
            if previous.and_then(|old| old.app_view.as_ref()) != session.app_view.as_ref() {
                crate::display_controls::emit_host_app_view(
                    session.id.clone(),
                    session.app_view.clone(),
                );
            }
            emit(NativeEvent {
                kind: if previous.is_none() { "host_started" } else { "host_permissions" }.into(),
                session_id: session.id.clone(), peer_id: session.controller_id.clone(), permissions: permission_names(&permissions),
                text: serde_json::json!({"peer_name":session.controller_name,"session_permissions":assistance::permission_names(&permissions),"max_permissions":assistance::permission_names(&maximum),"started_at_ms":session.started_at_ms,"path":session.path,"direct_route":session.direct_route,"bytes_sent":session.bytes_sent,"bytes_received":session.bytes_received,"controller_platform":session.controller_platform,"approval":session.approval,"workspace_adjustment":session.workspace_adjustment,"virtual_display":session.virtual_display,"matched_display":session.matched_display,"annotation":session.annotation}).to_string(), ..Default::default()
            });
        }
        self.approvals.retain(|request_id, id| {
            let pending = snapshot.incoming.iter().any(|request| &request.id == id);
            if !pending {
                emit_incoming_closed(*request_id);
            }
            pending
        });
        for request in &snapshot.incoming {
            if self
                .snapshot
                .incoming
                .iter()
                .any(|old| old.id == request.id)
            {
                continue;
            }
            let request_id = NEXT_REQUEST.fetch_add(1, Ordering::Relaxed);
            self.approvals.insert(request_id, request.id.clone());
            emit(NativeEvent {
                kind: "incoming".into(),
                incoming: Some(IncomingInfo {
                    request_id,
                    controller_id: request.controller_id.clone(),
                    controller_name: request.controller_name.clone(),
                    fingerprint: request.fingerprint.clone(),
                    sas: request.sas.clone(),
                    first_contact: request.first_contact,
                    permissions: permission_names(&decode(&request.permissions).map_err(failure)?),
                    expires_at_ms: request.expires_at_ms,
                    online_participants: request
                        .online_participants
                        .iter()
                        .map(|(display_name, platform)| IncomingParticipantInfo {
                            display_name: display_name.clone(),
                            platform: *platform,
                        })
                        .collect(),
                }),
                ..Default::default()
            });
        }
        let closed: Vec<_> = self
            .confirmations
            .iter()
            .filter(|(_, id)| {
                !snapshot
                    .confirmations
                    .iter()
                    .any(|confirmation| &confirmation.id == *id)
            })
            .map(|(id, _)| id.clone())
            .collect();
        for id in closed {
            self.confirmations.remove(&id);
            emit(NativeEvent {
                kind: "agent_confirmation_closed".into(),
                text: id,
                ..Default::default()
            });
        }
        for confirmation in &snapshot.confirmations {
            if self.answered_confirmations.contains(&confirmation.id) {
                continue;
            }
            if self.confirmations.values().any(|id| id == &confirmation.id) {
                continue;
            }
            let Some(peer) = snapshot
                .sessions
                .iter()
                .find(|session| session.id == confirmation.session_id)
            else {
                continue;
            };
            let id = format!("service-{}-{}", self.generation, confirmation.id);
            self.confirmations
                .insert(id.clone(), confirmation.id.clone());
            emit(NativeEvent { kind: "agent_confirmation".into(), session_id: confirmation.session_id.clone(), text: serde_json::json!({"id":id,"peer_name":if peer.controller_name.is_empty() { &peer.controller_id } else { &peer.controller_name },"method":confirmation.method,"summary":confirmation.params.to_string(),"requested_at_ms":confirmation.requested_at_ms,"expires_at_ms":confirmation.expires_at_ms}).to_string(), ..Default::default() });
        }
        for activity in &snapshot.activity {
            if activity.sequence <= self.activity_sequence {
                continue;
            }
            self.activity_sequence = activity.sequence;
            emit(NativeEvent { kind: "agent_activity".into(), session_id: activity.session_id.clone(), text: serde_json::json!({"peer_name":activity.peer_name,"method":activity.method,"allowed":activity.allowed,"status":activity.status,"at_ms":activity.at_ms}).to_string(), ..Default::default() });
        }
        for (kind, value) in [
            ("agent_enabled", snapshot.agent_enabled),
            ("agent_paused", snapshot.agent_paused),
            ("lan_discovery", snapshot.lan_discovery),
        ] {
            emit(NativeEvent {
                kind: kind.into(),
                text: value.to_string(),
                ..Default::default()
            });
        }
        emit(NativeEvent {
            kind: "client".into(),
            client: Some(info.clone()),
            ..Default::default()
        });
        emit(NativeEvent {
            kind: "host_security".into(),
            text: snapshot.security_state().to_string(),
            ..Default::default()
        });
        if cfg!(any(windows, test)) && self.snapshot.near_kvm != snapshot.near_kvm {
            match &snapshot.near_kvm {
                Some(snapshot) => crate::kvm::publish(snapshot),
                None => crate::kvm::reset(),
            }
        }
        self.snapshot = snapshot;
        self.answered_confirmations.retain(|id| {
            self.snapshot
                .confirmations
                .iter()
                .any(|confirmation| &confirmation.id == id)
        });
        Ok(info)
    }
    pub fn event(event: kd_agent::control_protocol::PanelEvent) {
        use kd_agent::control_protocol::PanelEvent;
        match event {
            PanelEvent::Collaboration(event) => {
                crate::collaboration::host_event("host_collaboration_notice", event)
            }
            PanelEvent::GroupChat { message, .. } => {
                crate::collaboration::host_event("host_group_chat", message)
            }
            PanelEvent::Chat { session_id, text } => emit(NativeEvent {
                kind: "host_chat".into(),
                session_id,
                text,
                ..Default::default()
            }),
            PanelEvent::Activity {
                session_id,
                kind,
                at_ms,
            } => emit(NativeEvent {
                kind: "host_activity".into(),
                session_id,
                text: serde_json::json!({"kind":kind,"at_ms":at_ms}).to_string(),
                ..Default::default()
            }),
            PanelEvent::Rejection(rejection) => crate::runtime::emit_host_rejection(rejection),
            PanelEvent::ControlSwitch(_)
            | PanelEvent::NearOffer(_)
            | PanelEvent::NearDialFailed { .. } => {}
        }
    }
    pub async fn call(&self, command: Command) -> Result<serde_json::Value, BridgeError> {
        self.client.call(command).await.map_err(failure)
    }
    pub async fn approve(
        &mut self,
        id: u64,
        allow: bool,
        permissions: Vec<String>,
    ) -> Result<(), BridgeError> {
        let request_id = self.approvals.get(&id).ok_or_else(expired)?;
        let annotation_requested = self.snapshot.incoming.iter().any(|request| {
            &request.id == request_id
                && request
                    .permissions
                    .contains(&(kd_sdk::Permission::Annotation as i32))
        });
        let permissions = allow
            .then(|| {
                let mut grants = crate::runtime::wire_permissions(&permissions)?;
                if !annotation_requested {
                    grants.retain(|grant| *grant != kd_sdk::Permission::Annotation);
                }
                Ok::<_, BridgeError>(encode(&grants))
            })
            .transpose()?;
        let request_id = self.approvals.remove(&id).ok_or_else(expired)?;
        let result = self
            .call(Command::Approve {
                id: request_id,
                permissions,
            })
            .await
            .map(|_| ());
        emit_incoming_closed(id);
        result
    }
    pub async fn answer(&mut self, id: &str, allow: bool) -> Result<(), BridgeError> {
        let id = self.confirmations.remove(id).ok_or_else(expired)?;
        self.answered_confirmations.insert(id.clone());
        self.call(Command::AgentAnswer { id, allow })
            .await
            .map(|_| ())
    }
}
impl Drop for ServiceHost {
    fn drop(&mut self) {
        if let Some(task) = self.kvm_discovery.take() {
            task.abort();
        }
        if cfg!(any(windows, test)) && self.snapshot.near_kvm.is_some() {
            crate::kvm::reset();
        }
        if let Some(dials) = self.near_dials.take() {
            dials.abort();
        }
        for session in &self.snapshot.second_screens {
            end_second_screen(session.clone(), "service_unavailable");
        }
        for &id in self.approvals.keys() {
            emit_incoming_closed(id);
        }
        for id in self.confirmations.keys() {
            emit(NativeEvent {
                kind: "agent_confirmation_closed".into(),
                text: id.clone(),
                ..Default::default()
            });
        }
    }
}

fn publish_second_screen(session: &kd_core::second_screen::Summary) {
    emit(NativeEvent {
        kind: "second_screen_session".into(),
        session_id: session.id.clone(),
        text: serde_json::json!(session).to_string(),
        ..Default::default()
    });
}

fn end_second_screen(mut session: kd_core::second_screen::Summary, reason: &str) {
    session.phase = kd_core::second_screen::Phase::Ended;
    session.end_reason = Some(reason.into());
    publish_second_screen(&session);
}
fn expired() -> BridgeError {
    BridgeError::new(
        "timeout",
        "The service confirmation expired or was answered",
    )
}
pub(crate) fn failure(error: kd_agent::control_protocol::Failure) -> BridgeError {
    BridgeError::new(&error.code, error.message)
}
