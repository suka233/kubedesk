//! Service-owned local control state and approval routing.

use crate::control_protocol::{self as wire, *};
use kd_core::{
    AgentEvent, ApprovalRequest, HostEvent, HostHandle, HostServerStatus, Node, Permission,
    SwitchEndpoint, SwitchError, SwitchIssuer,
    second_screen::{Phase as ScreenPhase, Session as SecondScreen},
};
use std::{
    cell::{Cell, RefCell},
    collections::{HashMap, HashSet},
    io,
    rc::Rc,
    sync::{
        Arc,
        atomic::{AtomicU64, Ordering},
    },
    time::{Duration, SystemTime},
};
use tokio::{
    io::{AsyncRead, AsyncWrite},
    sync::{broadcast, mpsc, watch},
    task::{AbortHandle, JoinSet},
};

static NEXT_HOST: AtomicU64 = AtomicU64::new(1);

/// Native consent used only when no desktop control connection owns the request.
#[async_trait::async_trait(?Send)]
pub trait Fallback {
    async fn approve(&self, request: ApprovalRequest) -> bool;
    async fn agent(&self, id: u64, method: String, params: serde_json::Value) -> bool;
    fn attached(&self, _attached: bool) {}
    fn controllers(&self, _controllers: Vec<(String, String)>) {}
    fn sessions(&self, _active: usize, _agents: usize) {}
}

/// Fail-closed fallback for a helper without a native prompt implementation.
pub struct Deny;
#[async_trait::async_trait(?Send)]
impl Fallback for Deny {
    async fn approve(&self, _: ApprovalRequest) -> bool {
        false
    }
    async fn agent(&self, _: u64, _: String, _: serde_json::Value) -> bool {
        false
    }
}

#[derive(Clone, Copy)]
pub(crate) struct PanelPeer {
    pub session: Option<u32>,
    pub console_login: Option<u64>,
    pub interactive: bool,
    pub settings_read_only: bool,
    pub near_console: bool,
    #[cfg(target_os = "macos")]
    pub console_pid: Option<u32>,
    #[cfg(any(windows, test))]
    pub display_console: Option<u32>,
}

struct Attachment {
    id: u64,
    interactive: bool,
}

#[derive(Default)]
struct NearSessions {
    attachment: Option<kd_core::near::Attachment>,
    dials: JoinSet<(u64, kd_core::Result<()>)>,
    replies: JoinSet<(u64, Result<serde_json::Value, Failure>)>,
}

impl Drop for NearSessions {
    fn drop(&mut self) {
        drop(self.attachment.take());
        // The retirement signal lets each dial finish closing its established links.
        self.dials.detach_all();
    }
}

#[derive(Clone, Copy, PartialEq, Eq, Hash)]
enum PanelKey {
    Desktop(Option<u32>),
    Observer(u64),
}

/// One host's control surface. Dropping it retires every connection and observer.
pub struct Panel {
    host: Rc<HostHandle>,
    node: Arc<Node>,
    states: watch::Sender<Snapshot>,
    events: broadcast::Sender<PanelEvent>,
    pending: RefCell<HashMap<String, u64>>,
    confirmations: RefCell<HashMap<String, u64>>,
    paused: RefCell<HashSet<String>>,
    attached: RefCell<HashMap<PanelKey, Attachment>>,
    healthy: Cell<bool>,
    next_connection: Cell<u64>,
    epoch: u64,
    observer: RefCell<Option<AbortHandle>>,
    near_checked_at: Cell<tokio::time::Instant>,
    second_screens: RefCell<Vec<SecondScreen>>,
    fallback: Rc<dyn Fallback>,
    require_fixed: bool,
    switch_ready: Cell<bool>,
    switch_links: RefCell<JoinSet<()>>,
    #[cfg(test)]
    test_displays: RefCell<Option<Box<dyn kd_core::second_screen::Backend>>>,
    #[cfg(target_os = "linux")]
    drm_capture: RefCell<Option<(std::path::PathBuf, watch::Sender<bool>)>>,
}
impl Drop for Panel {
    fn drop(&mut self) {
        self.host.switch_responder().set_available(false);
        if let Some(task) = self.observer.get_mut().take() {
            task.abort();
        }
        self.fallback.attached(false);
    }
}

fn snapshot_collaboration(
    states: &watch::Sender<Snapshot>,
    rooms: &[kd_core::HostCollaborationState],
) {
    let collaboration = kd_core::collaboration::desktops(rooms);
    states.send_if_modified(|snapshot| {
        if snapshot.collaboration == collaboration {
            return false;
        }
        snapshot.collaboration = collaboration;
        true
    });
}

impl Panel {
    /// Observes the existing host; neither authentication nor remote policy is duplicated here.
    pub fn start(
        node: &Arc<Node>,
        host: Rc<HostHandle>,
        agent_enabled: bool,
        require_fixed: bool,
        fallback: Rc<dyn Fallback>,
    ) -> kd_core::Result<Rc<Self>> {
        node.route_near_to_desktop();
        let mut kvm = node.service_kvm().map(|kvm| kvm.subscribe());
        let mut snapshot = Snapshot {
            host_security: host.host_security(),
            host_security_supported: true,
            fraud_warnings_supported: true,
            switch_supported: true,
            near_identity: Some(node.near_service_identity()),
            near_browse_supported: true,
            near_kvm: kvm
                .as_mut()
                .map(|snapshots| snapshots.borrow_and_update().clone()),
            second_screen_policy: host.second_screen_policy_status() as i32,
            server: node.server_address().unwrap_or_default().into(),
            server_key: node.server_public_key()?.map(Vec::from),
            device_name: node.name(),
            device_id: host.id().map(str::to_owned),
            fingerprint: node.fingerprint(),
            reconnect_supported: true,
            claim_supported: true,
            group_chat_supported: true,
            one_time_password: host.refresh_one_time_password()?,
            has_fixed_password: host.has_fixed_password(),
            approval_mode: host.approval_mode(),
            agent_enabled,
            ..Default::default()
        };
        let mut server_status = host.server_status();
        snapshot.update_server_status(
            &server_status.borrow_and_update(),
            node.registration_retry_reason(),
        );
        snapshot.update_settings_lock(host.settings_lock_state());
        let (states, _) = watch::channel(snapshot);
        let mut events = host.subscribe();
        let mut agents = host.agent_events();
        let collaboration = host.collaboration();
        let mut collaboration_changes = collaboration.changes();
        let mut collaboration_events = collaboration.events();
        let mut group_chat = host.group_chat().messages();
        snapshot_collaboration(&states, &collaboration_changes.latest());
        let panel = Rc::new(Self {
            host,
            node: node.clone(),
            states,
            events: broadcast::channel(128).0,
            pending: RefCell::new(HashMap::new()),
            confirmations: RefCell::new(HashMap::new()),
            paused: RefCell::new(HashSet::new()),
            attached: RefCell::new(HashMap::new()),
            healthy: Cell::new(true),
            next_connection: Cell::new(0),
            epoch: NEXT_HOST.fetch_add(1, Ordering::Relaxed),
            observer: RefCell::new(None),
            near_checked_at: Cell::new(tokio::time::Instant::now()),
            second_screens: RefCell::default(),
            fallback,
            require_fixed,
            switch_ready: Cell::new(false),
            switch_links: Default::default(),
            #[cfg(test)]
            test_displays: RefCell::new(None),
            #[cfg(target_os = "linux")]
            drm_capture: RefCell::new(None),
        });
        let weak = Rc::downgrade(&panel);
        let task = tokio::task::spawn_local(async move {
            let mut tick = tokio::time::interval(Duration::from_millis(100));
            loop {
                // Built and consumed once per loop turn, so boxing the event would only add an allocation.
                #[allow(clippy::large_enum_variant)]
                enum Update {
                    Host(Result<HostEvent, tokio::sync::broadcast::error::RecvError>),
                    Agent(Result<AgentEvent, tokio::sync::broadcast::error::RecvError>),
                    Server,
                    Collaboration(Arc<Vec<kd_core::HostCollaborationState>>),
                    CollaborationNotice(kd_core::HostCollaborationEvent),
                    GroupChat(kd_core::HostGroupChatMessage),
                    Kvm(Option<String>),
                    Tick,
                }
                let update = tokio::select! {
                    event = events.recv() => Update::Host(event),
                    event = agents.recv() => Update::Agent(event),
                    Ok(()) = server_status.changed() => Update::Server,
                    Ok(update) = collaboration_changes.changed() => Update::Collaboration(update),
                    notice = collaboration_events.recv() => match notice {
                        Ok(notice) => Update::CollaborationNotice(notice),
                        Err(broadcast::error::RecvError::Lagged(_)) => continue,
                        Err(broadcast::error::RecvError::Closed) => break,
                    },
                    message = group_chat.recv() => match message {
                        Ok(message) => Update::GroupChat(message),
                        Err(broadcast::error::RecvError::Lagged(_)) => continue,
                        Err(broadcast::error::RecvError::Closed) => break,
                    },
                    snapshot = async {
                        match &mut kvm {
                            Some(snapshots) => snapshots.changed().await.ok().map(|()| snapshots.borrow_and_update().clone()),
                            None => std::future::pending().await,
                        }
                    } => Update::Kvm(snapshot),
                    _ = tick.tick() => Update::Tick,
                };
                let Some(panel) = weak.upgrade() else {
                    break;
                };
                match update {
                    Update::Host(Ok(event)) => panel.host_event(event),
                    Update::Agent(Ok(event)) => panel.agent_event(event),
                    Update::Server => {
                        let (status, retry_reason) = {
                            let status = server_status.borrow_and_update();
                            (status.clone(), panel.node.registration_retry_reason())
                        };
                        panel.change(|state| {
                            state.update_server_status(&status, retry_reason);
                            if matches!(status, HostServerStatus::Online) {
                                state.device_id = panel.node.registered_id();
                                if let Ok(Some(key)) = panel.node.server_public_key() {
                                    state.server_key = Some(key.into());
                                }
                            }
                        });
                    }
                    Update::Host(Err(error)) | Update::Agent(Err(error)) => {
                        panel.host.disconnect_all();
                        panel.detach_current();
                        panel.paused.borrow_mut().clear();
                        panel.change(|state| {
                            state.sessions.clear();
                            state.agent_paused = false;
                        });
                        if matches!(error, tokio::sync::broadcast::error::RecvError::Closed) {
                            panel.healthy.set(false);
                            break;
                        }
                    }
                    Update::Collaboration(rooms) => snapshot_collaboration(&panel.states, &rooms),
                    Update::Kvm(snapshot) => {
                        if snapshot.is_none() {
                            kvm = None;
                        }
                        panel.change(|state| state.near_kvm = snapshot);
                    }
                    Update::CollaborationNotice(notice) => {
                        let _ = panel.events.send(PanelEvent::Collaboration(
                            kd_core::collaboration::host_event(&notice),
                        ));
                    }
                    Update::GroupChat(message) => {
                        let _ = panel.events.send(PanelEvent::GroupChat {
                            desktop_id: message.desktop_id,
                            message: kd_core::collaboration::host_chat_message(&message),
                        });
                    }
                    Update::Tick => panel.refresh(),
                }
            }
        });
        *panel.observer.borrow_mut() = Some(task.abort_handle());
        Ok(panel)
    }

    fn change(&self, update: impl FnOnce(&mut Snapshot)) {
        let changed = self.states.send_if_modified(|snapshot| {
            let before = snapshot.clone();
            update(snapshot);
            *snapshot != before
        });
        if changed {
            let state = self.states.borrow();
            self.fallback.controllers(
                state
                    .sessions
                    .iter()
                    .map(|session| {
                        (
                            session.controller_name.clone(),
                            session.controller_id.clone(),
                        )
                    })
                    .collect(),
            );
            self.fallback.sessions(
                state.sessions.len(),
                state
                    .sessions
                    .iter()
                    .filter(|session| session.permissions.contains(&(Permission::Agent as i32)))
                    .count(),
            );
        }
    }

    /// Marks a login item that owns the application's canonical host state.
    pub fn use_shared_host_state(&self) {
        self.change(|snapshot| snapshot.shared_host_state = true);
    }

    #[cfg(target_os = "linux")]
    pub(crate) fn service_desktop(&self, unavailable: Option<&str>) {
        self.change(|snapshot| {
            snapshot.desktop_unavailable = unavailable.map(str::to_owned);
            snapshot.switch_supported = false;
            snapshot.group_chat_supported = false;
        });
    }

    #[cfg(target_os = "linux")]
    pub(crate) fn configure_drm_capture(
        &self,
        directory: &std::path::Path,
        enabled: watch::Sender<bool>,
    ) {
        let initial = *enabled.borrow();
        self.drm_capture
            .replace(Some((directory.to_owned(), enabled)));
        self.change(|state| state.drm_capture = Some(initial));
    }

    fn has_interactive_panel(&self) -> bool {
        self.attached.borrow().values().any(|peer| peer.interactive)
    }

    fn key(&self, id: u64) -> String {
        format!("{}-{id}", self.epoch)
    }
    fn host_event(&self, event: HostEvent) {
        match event {
            HostEvent::ControlSwitch(event) if self.switch_ready.get() => {
                let _ = self.events.send(PanelEvent::ControlSwitch(event));
            }
            HostEvent::ConnectionRequest(request) => {
                if self.host.approval_permissions(request.request_id).is_none() {
                    return;
                }
                if self.has_interactive_panel() {
                    let id = self.key(request.request_id);
                    self.pending
                        .borrow_mut()
                        .insert(id.clone(), request.request_id);
                    self.change(|state| {
                        state.incoming.push(Incoming {
                            id,
                            controller_id: request.peer.id,
                            controller_name: request.peer.name,
                            fingerprint: request.peer.fingerprint,
                            sas: request.peer.sas,
                            first_contact: request.first_contact,
                            permissions: encode(&request.requested_permissions),
                            expires_at_ms: wire::milliseconds(request.expires_at),
                            online_participants: request
                                .online_participants
                                .into_iter()
                                .map(|p| (p.display_name, p.platform))
                                .collect(),
                        })
                    });
                } else {
                    let fallback = self.fallback.clone();
                    let host = Rc::downgrade(&self.host);
                    tokio::task::spawn_local(async move {
                        let id = request.request_id;
                        let lifetime = request.clone();
                        let approved = tokio::select! {
                            biased;
                            _ = lifetime.closed() => return,
                            approved = fallback.approve(request) => approved,
                        };
                        if let Some(host) = host.upgrade() {
                            host.approve(id, approved);
                        }
                    });
                }
            }
            HostEvent::ConnectionRequestClosed { request_id } => {
                let id = self.key(request_id);
                if self.pending.borrow_mut().remove(&id).is_some() {
                    self.change(|state| state.incoming.retain(|request| request.id != id));
                }
            }
            HostEvent::SessionStarted {
                session_id,
                peer,
                path,
                bytes_sent,
                bytes_received,
                permissions,
                controller_platform,
                approval,
            } => {
                let annotation = self.host.annotation_status(&session_id);
                let voice = self
                    .host
                    .features(&session_id)
                    .and_then(|features| features.voice())
                    .map(|voice| voice.state());
                let camera = self
                    .host
                    .features(&session_id)
                    .and_then(|features| features.camera())
                    .map(|camera| camera.state());
                self.change(|state| {
                    state.sessions.push(Session {
                        id: session_id,
                        controller_id: peer.id,
                        controller_name: peer.name,
                        controller_platform: format!("{controller_platform:?}")
                            .to_ascii_lowercase(),
                        approval: match approval {
                            kd_core::SessionApproval::User => "user",
                            kd_core::SessionApproval::Automatic => "automatic",
                        }
                        .into(),
                        started_at_ms: wire::milliseconds(SystemTime::now()),
                        path: path.as_str().into(),
                        direct_route: path.direct_route(),
                        bytes_sent,
                        bytes_received,
                        permissions: encode(&permissions),
                        max_permissions: encode(&permissions),
                        workspace_adjustment: None,
                        virtual_display: None,
                        matched_display: None,
                        app_view: None,
                        annotation,
                        voice,
                        camera,
                    })
                });
            }
            HostEvent::SessionTraffic {
                session_id,
                path,
                bytes_sent,
                bytes_received,
            } => self.change(|state| {
                if let Some(session) = state
                    .sessions
                    .iter_mut()
                    .find(|session| session.id == session_id)
                {
                    session.path = path.as_str().into();
                    session.direct_route = path.direct_route();
                    session.bytes_sent = bytes_sent;
                    session.bytes_received = bytes_received;
                }
            }),
            HostEvent::SessionEnded {
                session_id,
                reason,
                reason_code,
                disconnected_by,
                ..
            } => self.change(|state| {
                state.ended_sessions.push(EndedSession {
                    id: session_id.clone(),
                    reason,
                    reason_code: Some(reason_code.into()),
                    disconnected_by,
                });
                if state.ended_sessions.len() > 50 {
                    state.ended_sessions.remove(0);
                }
                state.sessions.retain(|session| session.id != session_id);
                state
                    .confirmations
                    .retain(|confirmation| confirmation.session_id != session_id);
            }),
            HostEvent::Rejected(rejection) => {
                let _ = self.events.send(PanelEvent::Rejection(rejection.into()));
            }
            HostEvent::Chat { session_id, text } => {
                let _ = self.events.send(PanelEvent::Chat { session_id, text });
            }
            HostEvent::Voice { session_id, state } => self.change(|snapshot| {
                if let Some(session) = snapshot
                    .sessions
                    .iter_mut()
                    .find(|session| session.id == session_id)
                {
                    session.voice = Some(state);
                }
            }),
            HostEvent::Camera { session_id, state } => self.change(|snapshot| {
                if let Some(session) = snapshot
                    .sessions
                    .iter_mut()
                    .find(|session| session.id == session_id)
                {
                    session.camera = Some(state);
                    if let Ok(permissions) = self.host.session_permissions(&session_id) {
                        session.permissions = encode(&permissions);
                    }
                    update_camera_permission(session);
                }
            }),
            HostEvent::Activity {
                session_id,
                kind,
                at,
            } => {
                let _ = self.events.send(PanelEvent::Activity {
                    session_id,
                    kind: match kind {
                        kd_core::ActivityKind::Input => "input",
                        kd_core::ActivityKind::Clipboard => "clipboard",
                        kd_core::ActivityKind::FileTransfer => "fileTransfer",
                        kd_core::ActivityKind::Terminal => "terminal",
                    }
                    .into(),
                    at_ms: wire::milliseconds(at),
                });
            }
            HostEvent::Annotation { session_id, status } => {
                self.change(|state| {
                    if let Some(session) = state
                        .sessions
                        .iter_mut()
                        .find(|session| session.id == session_id)
                    {
                        session.annotation = Some(status);
                    }
                });
            }
            HostEvent::WorkspaceAdjusted { session_id, window } => {
                self.change(|state| {
                    if let Some(session) = state
                        .sessions
                        .iter_mut()
                        .find(|session| session.id == session_id)
                    {
                        session.workspace_adjustment = window;
                    }
                });
            }
            HostEvent::VirtualDisplay {
                session_id,
                display,
            } => self.change(|snapshot| {
                if let Some(session) = snapshot
                    .sessions
                    .iter_mut()
                    .find(|session| session.id == session_id)
                {
                    session.virtual_display = display;
                }
            }),
            HostEvent::MatchWindow {
                session_id,
                display,
            } => self.change(|snapshot| {
                if let Some(session) = snapshot
                    .sessions
                    .iter_mut()
                    .find(|session| session.id == session_id)
                {
                    session.matched_display = display;
                }
            }),
            HostEvent::AppView {
                session_id,
                display,
            } => self.change(|snapshot| {
                if let Some(session) = snapshot
                    .sessions
                    .iter_mut()
                    .find(|session| session.id == session_id)
                {
                    session.app_view = display;
                }
            }),
            HostEvent::OneTimePassword(password) => {
                self.change(|state| state.one_time_password = password)
            }
            _ => {}
        }
    }
    fn agent_event(&self, event: AgentEvent) {
        match event {
            AgentEvent::Confirmation {
                approval_id,
                session_id,
                method,
                params,
                requested_at,
                expires_at,
            } => {
                if self.has_interactive_panel() {
                    let id = self.key(approval_id);
                    self.confirmations
                        .borrow_mut()
                        .insert(id.clone(), approval_id);
                    self.change(|state| {
                        state.confirmations.push(Confirmation {
                            id,
                            session_id,
                            method,
                            params,
                            requested_at_ms: wire::milliseconds(requested_at),
                            expires_at_ms: wire::milliseconds(expires_at),
                        })
                    });
                } else {
                    let fallback = self.fallback.clone();
                    let host = Rc::downgrade(&self.host);
                    tokio::task::spawn_local(async move {
                        let approved = fallback.agent(approval_id, method, params).await;
                        if let Some(host) = host.upgrade() {
                            host.confirm_agent_action(approval_id, approved);
                        }
                    });
                }
            }
            AgentEvent::ConfirmationClosed { approval_id } => {
                let id = self.key(approval_id);
                self.confirmations.borrow_mut().remove(&id);
                self.change(|state| {
                    state
                        .confirmations
                        .retain(|confirmation| confirmation.id != id)
                });
            }
            AgentEvent::Paused { session_id } => {
                self.paused.borrow_mut().insert(session_id);
                self.change(|state| state.agent_paused = true);
            }
            AgentEvent::Resumed { session_id } | AgentEvent::Stopped { session_id } => {
                self.paused.borrow_mut().remove(&session_id);
                self.change(|state| state.agent_paused = !self.paused.borrow().is_empty());
            }
            AgentEvent::Activity {
                session_id,
                peer_name,
                method,
                allowed,
                status,
                at,
            } => self.change(|state| {
                let sequence = state.activity.last().map_or(1, |last| last.sequence + 1);
                state.activity.push(Activity {
                    sequence,
                    session_id,
                    peer_name,
                    method,
                    allowed,
                    status: format!("{status:?}"),
                    at_ms: wire::milliseconds(at),
                });
                if state.activity.len() > 50 {
                    state.activity.remove(0);
                }
            }),
            _ => {}
        }
    }
    fn refresh(&self) {
        while self.switch_links.borrow_mut().try_join_next().is_some() {}
        let now = wire::milliseconds(SystemTime::now());
        let sessions = self.node.second_screen_sessions().borrow().clone();
        let screens: Vec<_> = sessions
            .iter()
            .map(SecondScreen::summary)
            .filter(|screen| screen.phase != ScreenPhase::Ended)
            .collect();
        let previous = self.second_screens.replace(sessions);
        let near_identity =
            (self.near_checked_at.get().elapsed() >= Duration::from_secs(2)).then(|| {
                self.near_checked_at.set(tokio::time::Instant::now());
                self.node.near_service_identity()
            });
        self.change(|state| {
            state.host_security = self.host.host_security();
            state.second_screen_policy = self.host.second_screen_policy_status() as i32;
            if let Some(identity) = near_identity {
                state.near_identity = Some(identity);
            }
            state.ended_second_screens.extend(
                previous
                    .iter()
                    .filter(|previous| !screens.iter().any(|screen| screen.id == previous.id))
                    .map(SecondScreen::summary)
                    .filter(|screen| screen.phase == ScreenPhase::Ended),
            );
            let excess = state.ended_second_screens.len().saturating_sub(32);
            state.ended_second_screens.drain(..excess);
            state.second_screens = screens;
            state.update_settings_lock(self.host.settings_lock_state());
            state.has_fixed_password = self.host.has_fixed_password();
            state.incoming.retain(|request| {
                request.expires_at_ms > now
                    && self
                        .pending
                        .borrow()
                        .get(&request.id)
                        .is_some_and(|id| self.host.approval_permissions(*id).is_some())
            });
            state
                .confirmations
                .retain(|request| request.expires_at_ms > now);
            for session in &mut state.sessions {
                if let Ok(permissions) = self.host.session_permissions(&session.id) {
                    session.permissions = encode(&permissions);
                }
                if let Some(voice) = self
                    .host
                    .features(&session.id)
                    .and_then(|features| features.voice())
                {
                    session.voice = Some(voice.state());
                }
                if let Some(camera) = self
                    .host
                    .features(&session.id)
                    .and_then(|features| features.camera())
                {
                    session.camera = Some(camera.state());
                    update_camera_permission(session);
                }
            }
        });
        let state = self.states.borrow();
        self.pending
            .borrow_mut()
            .retain(|id, _| state.incoming.iter().any(|request| &request.id == id));
        self.confirmations
            .borrow_mut()
            .retain(|id, _| state.confirmations.iter().any(|request| &request.id == id));
    }
    fn detach_current(&self) {
        self.switch_ready.set(false);
        self.host.switch_responder().set_available(false);
        self.host.switch_issuer().revoke_pending();
        self.switch_links.borrow_mut().abort_all();
        self.host.lock_settings();
        self.attached.borrow_mut().clear();
        self.fallback.attached(false);
        self.clear_approvals();
    }

    pub(crate) fn clear_approvals(&self) {
        for (_, id) in self.pending.borrow_mut().drain() {
            self.host.approve(id, false);
        }
        for (_, id) in self.confirmations.borrow_mut().drain() {
            self.host.confirm_agent_action(id, false);
        }
        self.change(|state| {
            state.incoming.clear();
            state.confirmations.clear();
        });
    }
    async fn call(
        &self,
        command: Command,
        console_login: Option<u64>,
        fraud_warnings_supported: bool,
    ) -> Result<serde_json::Value, Failure> {
        let security_command = matches!(
            &command,
            Command::HostSecurity { .. }
                | Command::DeviceId { .. }
                | Command::UnlockSettings { .. }
                | Command::LockSettings
                | Command::SetSettingsPin { .. }
                | Command::CheckSettingsUnlocked
        );
        let expired = || Failure::new("timeout", "Confirmation expired or already answered");
        match command {
            Command::HostSecurity { mut settings } => {
                if !fraud_warnings_supported {
                    settings.fraud_warnings = self.host.host_security().fraud_warnings;
                }
                self.host.set_host_security(settings).map_err(core_error)?;
            }
            Command::DeviceId { id } => {
                let registered = self.host.set_device_id(&id).await.map_err(core_error)?;
                self.change(|state| state.device_id = Some(registered));
            }
            Command::DeviceName { name } => {
                let result = self.host.set_device_name(&name).await;
                self.change(|state| state.device_name = self.host.device_name());
                return result.map(serde_json::Value::String).map_err(core_error);
            }
            Command::ApprovalMode { mode } => {
                self.host.set_approval_mode(mode).map_err(core_error)?;
                self.change(|state| state.approval_mode = self.host.approval_mode());
            }
            #[cfg(target_os = "linux")]
            Command::DrmCapture { enabled } => {
                self.host.require_settings_unlocked().map_err(core_error)?;
                let configuration = self.drm_capture.borrow();
                let (directory, active) = configuration.as_ref().ok_or_else(|| {
                    Failure::new(
                        "unsupported",
                        "DRM capture requires the Linux system service",
                    )
                })?;
                if *active.borrow() != enabled {
                    crate::config::Settings::set_drm_capture(directory, enabled).map_err(
                        |error| {
                            tracing::warn!(%error, "could not save DRM capture setting");
                            Failure::new("internal", "Could not save DRM capture setting")
                        },
                    )?;
                    active.send_replace(enabled);
                    self.change(|state| state.drm_capture = Some(enabled));
                }
            }
            Command::UnlockSettings { pin } => {
                self.host.unlock_settings(&pin).map_err(core_error)?
            }
            Command::LockSettings => self.host.lock_settings(),
            Command::SetSettingsPin { pin } => self
                .host
                .set_settings_pin(pin.as_deref())
                .map_err(core_error)?,
            Command::CheckSettingsUnlocked => {
                self.host.require_settings_unlocked().map_err(core_error)?
            }
            Command::ReconnectServer => self.node.reconnect_server(),
            Command::PublishClaimCode { device_id } => {
                return match self.node.publish_device_claim_code(&device_id).await {
                    Ok(code) => Ok(serde_json::Value::String(code.to_string())),
                    Err(error) => {
                        let code = match &error {
                            kd_core::Error::Settings { code, .. } => code,
                            kd_core::Error::Rendezvous(error) => {
                                error.permanent_code().unwrap_or("server_unavailable")
                            }
                            _ => "claim_failed",
                        };
                        Err(Failure::new(code, &error.to_string()))
                    }
                };
            }
            Command::RefreshPassword => {
                let password = self.host.refresh_one_time_password().map_err(core_error)?;
                self.change(|state| state.one_time_password = password.clone());
                return Ok(serde_json::Value::String(password));
            }
            Command::SetPassword { password } => {
                self.host.require_settings_unlocked().map_err(core_error)?;
                if password
                    .as_ref()
                    .is_some_and(|value| value.len() < 8 || value.len() > 4096)
                {
                    return Err(Failure::new(
                        "invalid_argument",
                        "Use a password of 8 to 4096 bytes",
                    ));
                }
                if password.is_none() && self.require_fixed {
                    self.host.require_confirmation();
                }
                self.host.set_password(password).map_err(core_error)?;
                self.refresh();
            }
            Command::Permissions {
                session_id,
                permissions,
            } => self
                .host
                .set_session_permissions(&session_id, decode(&permissions)?)
                .map_err(core_error)?,
            Command::Collaboration { desktop_id, action } => self
                .host
                .collaboration()
                .control(desktop_id, action)
                .await
                .map_err(|error| core_error(error.into()))?,
            Command::AnnotationClear => self.host.clear_annotations().map_err(core_error)?,
            Command::AnnotationClose => self.host.close_annotations().map_err(core_error)?,
            Command::Voice { session_id, action } => {
                return voice_action(action, self.host.features(&session_id)).await;
            }
            Command::Camera { session_id, action } => {
                return camera_action(action, self.host.features(&session_id)).await;
            }
            Command::Disconnect { session_id } => {
                if !self.host.disconnect_session(&session_id) {
                    return Err(Failure::new("closed", "Session ended"));
                }
            }
            Command::RemoveVirtualDisplay {
                session_id,
                display_id,
            } => {
                if !self.host.remove_virtual_display(&session_id, display_id) {
                    return Err(Failure::new("closed", "Session ended"));
                }
            }
            Command::EndMatchWindow { session_id } => {
                if !self.host.end_match_window(&session_id) {
                    return Err(Failure::new("closed", "Session ended"));
                }
            }
            Command::EndAppView { session_id } => {
                if !self.host.end_app_view(&session_id) {
                    return Err(Failure::new("closed", "Session ended"));
                }
            }
            Command::Approve { id, permissions } => {
                let grants = permissions
                    .map(|permissions| decode(&permissions))
                    .transpose()?;
                let raw = self.pending.borrow_mut().remove(&id).ok_or_else(expired)?;
                if !self.host.approve_permissions(raw, grants) {
                    return Err(expired());
                }
                self.change(|state| state.incoming.retain(|request| request.id != id));
            }
            Command::AgentAnswer { id, allow } => {
                let raw = self
                    .confirmations
                    .borrow_mut()
                    .remove(&id)
                    .ok_or_else(expired)?;
                if !self.host.confirm_agent_action(raw, allow) {
                    return Err(expired());
                }
                self.change(|state| state.confirmations.retain(|request| request.id != id));
            }
            Command::AgentEnabled { enabled } => {
                self.host.require_settings_unlocked().map_err(core_error)?;
                self.host.set_agent_enabled(enabled).map_err(core_error)?;
                self.change(|state| state.agent_enabled = enabled);
            }
            Command::LanDiscovery { enabled } => {
                self.host
                    .set_lan_discovery_async(enabled)
                    .await
                    .map_err(core_error)?;
                self.change(|state| state.lan_discovery = enabled);
            }
            Command::Chat { session_id, text } => self
                .host
                .send_chat(&session_id, text)
                .await
                .map_err(core_error)?,
            Command::GroupChat { text } => self
                .host
                .group_chat()
                .send(console_login.unwrap_or_default(), text)
                .map_err(|error| core_error(error.into()))?,
            Command::SwitchReady => {
                self.switch_ready.set(true);
                let responder = self.host.switch_responder();
                if let Some(login) = console_login {
                    responder.set_console_available(login);
                } else {
                    responder.set_available(true);
                }
            }
            #[cfg(any(windows, test))]
            Command::DisplayLease(_) => return Err(crate::display_lease::denied()),
            Command::NearReady { .. }
            | Command::NearDiscovery { .. }
            | Command::NearBrowse { .. }
            | Command::NearDial(_)
            | Command::NearSecondScreen { .. }
            | Command::NearKvm { .. }
            | Command::NearKvmCandidates { .. } => return Err(near_denied()),
            #[cfg(target_os = "macos")]
            Command::NearPlaybackWindow { .. } => return Err(near_denied()),
            Command::SwitchCheck { direct } => {
                self.require_switch_ready()?;
                self.host
                    .switch_issuer()
                    .check(direct)
                    .map_err(switch_failure)?;
            }
            Command::SwitchIssue {
                digest,
                peer,
                direct,
            } => {
                self.require_switch_ready()?;
                let destination = self
                    .host
                    .switch_issuer()
                    .issue(digest, peer, direct)
                    .await
                    .map_err(switch_failure)?;
                return to_json(destination);
            }
            Command::SwitchCommit { digest, session_id } => {
                self.require_switch_ready()?;
                self.host
                    .switch_issuer()
                    .commit(digest, &session_id)
                    .await
                    .map_err(switch_failure)?;
            }
            Command::SwitchRevoke { digest } => self.host.switch_issuer().revoke(digest).await,
            Command::SwitchAnswer {
                session_id,
                request_id,
                allow,
            } => {
                self.require_switch_ready()?;
                self.host
                    .switch_responder()
                    .answer(&session_id, request_id, allow)
                    .map_err(switch_failure)?;
            }
            Command::SwitchConnect {
                session_id,
                request_id,
                desktop,
            } => {
                self.require_switch_ready()?;
                let mut links = self.switch_links.borrow_mut();
                if links.len() >= 16 {
                    return Err(switch_failure(SwitchError::Busy));
                }
                let responder = self.host.switch_responder();
                let endpoint = SwitchEndpoint::new().map_err(core_error)?;
                let address = endpoint.address().map_err(core_error)?;
                let target = responder
                    .take_target(&session_id, request_id)
                    .map_err(switch_failure)?;
                let node = self.node.clone();
                links.spawn_local(async move {
                    let failure = match endpoint.serve(desktop, &node, target).await {
                        Ok(()) => SwitchError::ConnectionFailed,
                        Err(error) => SwitchError::from_connection(&error),
                    };
                    let _ = responder.connected(&session_id, request_id, Err(failure));
                });
                return to_json(address);
            }
            Command::SwitchConnected {
                session_id,
                request_id,
                result,
            } => {
                self.require_switch_ready()?;
                self.host
                    .switch_responder()
                    .connected(&session_id, request_id, result)
                    .map_err(switch_failure)?;
            }
        }
        self.refresh();
        if security_command {
            let state = self.states.borrow();
            return Ok(if fraud_warnings_supported {
                state.security_state()
            } else {
                state.for_panel(false).security_state()
            });
        }
        Ok(serde_json::Value::Null)
    }

    fn require_switch_ready(&self) -> Result<(), Failure> {
        if self.switch_ready.get() {
            Ok(())
        } else {
            Err(switch_failure(SwitchError::Unavailable))
        }
    }

    /// Serves one authenticated desktop. Authorization is rechecked before each command and every 100 ms.
    pub async fn serve<S>(
        self: Rc<Self>,
        stream: S,
        authorized: impl Fn() -> bool + 'static,
    ) -> io::Result<()>
    where
        S: AsyncRead + AsyncWrite + Unpin + 'static,
    {
        self.serve_panel(stream, None, None, authorized).await
    }

    #[cfg(windows)]
    pub(crate) fn windows_host_status(
        &self,
        sessions: Option<&[kd_core::WindowsSessionCandidate]>,
        current_session_id: u32,
        access: WindowsPanelAccess,
    ) -> io::Result<WindowsHostStatus> {
        if !self.healthy.get() {
            return Err(io::Error::from(io::ErrorKind::NotConnected));
        }
        Ok(self
            .states
            .borrow()
            .windows_host_status(sessions, current_session_id, access))
    }

    pub(crate) async fn serve_panel<S>(
        self: Rc<Self>,
        stream: S,
        windows_session: Option<u32>,
        console_login: Option<u64>,
        authorized: impl Fn() -> bool + 'static,
    ) -> io::Result<()>
    where
        S: AsyncRead + AsyncWrite + Unpin + 'static,
    {
        self.serve_peer(
            stream,
            PanelPeer {
                session: windows_session,
                console_login,
                interactive: true,
                settings_read_only: false,
                near_console: true,
                #[cfg(target_os = "macos")]
                console_pid: None,
                #[cfg(any(windows, test))]
                display_console: windows_session,
            },
            authorized,
            |_| Ok(()),
        )
        .await
    }

    pub(crate) async fn serve_peer<S>(
        self: Rc<Self>,
        mut stream: S,
        peer: PanelPeer,
        authorized: impl Fn() -> bool + 'static,
        permitted: impl Fn(&Command) -> Result<(), Failure> + 'static,
    ) -> io::Result<()>
    where
        S: AsyncRead + AsyncWrite + Unpin + 'static,
    {
        let hello = tokio::time::timeout(Duration::from_secs(3), wire::read(&mut stream))
            .await
            .map_err(|_| io::Error::from(io::ErrorKind::TimedOut))??;
        self.serve_peer_after_hello(stream, peer, authorized, permitted, hello)
            .await
    }

    pub(crate) async fn serve_peer_after_hello<S>(
        self: Rc<Self>,
        mut stream: S,
        peer: PanelPeer,
        authorized: impl Fn() -> bool + 'static,
        permitted: impl Fn(&Command) -> Result<(), Failure> + 'static,
        hello: ClientMessage,
    ) -> io::Result<()>
    where
        S: AsyncRead + AsyncWrite + Unpin + 'static,
    {
        if !self.healthy.get() {
            return Err(io::Error::from(io::ErrorKind::PermissionDenied));
        }
        let (live_events, host_rejections, group_chat, fraud_warnings_supported) = match hello {
            ClientMessage::Hello {
                version: VERSION,
                events,
                host_rejections,
                group_chat,
                fraud_warnings_supported,
            } => (
                events,
                host_rejections,
                group_chat,
                fraud_warnings_supported,
            ),
            _ => {
                return Err(io::Error::new(
                    io::ErrorKind::InvalidData,
                    "unsupported control handshake",
                ));
            }
        };
        if !authorized() || !self.healthy.get() {
            return Err(io::Error::from(io::ErrorKind::PermissionDenied));
        }
        let id = self.next_connection.get() + 1;
        let key = if peer.interactive {
            PanelKey::Desktop(peer.session)
        } else {
            PanelKey::Observer(id)
        };
        let had_interactive = self.has_interactive_panel();
        {
            let mut attached = self.attached.borrow_mut();
            let std::collections::hash_map::Entry::Vacant(entry) = attached.entry(key) else {
                return Err(io::Error::from(io::ErrorKind::PermissionDenied));
            };
            entry.insert(Attachment {
                id,
                interactive: peer.interactive,
            });
        }
        self.next_connection.set(id);
        if peer.interactive && !had_interactive {
            self.fallback.attached(true);
        }
        struct Lease(Rc<Panel>, PanelKey, u64);
        impl Drop for Lease {
            fn drop(&mut self) {
                let mut attached = self.0.attached.borrow_mut();
                let Some(peer) = attached.get(&self.1).filter(|peer| peer.id == self.2) else {
                    return;
                };
                let was_interactive = peer.interactive;
                attached.remove(&self.1);
                if attached.is_empty() {
                    drop(attached);
                    self.0.detach_current();
                } else if was_interactive && !attached.values().any(|peer| peer.interactive) {
                    drop(attached);
                    self.0.host.lock_settings();
                    self.0.fallback.attached(false);
                    self.0.clear_approvals();
                }
            }
        }
        let _lease = Lease(self.clone(), key, id);
        let valid = || {
            authorized()
                && self.healthy.get()
                && self
                    .attached
                    .borrow()
                    .get(&key)
                    .is_some_and(|peer| peer.id == id)
        };
        let mut events = self.events.subscribe();
        let mut states = self.states.subscribe();
        let mut near = NearSessions::default();
        struct KvmPanel(Option<kd_core::kvm::Service>);
        impl Drop for KvmPanel {
            fn drop(&mut self) {
                if let Some(kvm) = &self.0 {
                    kvm.set_panel_devices(Vec::new());
                }
            }
        }
        let kvm = KvmPanel(
            (peer.near_console && peer.interactive && !peer.settings_read_only && live_events)
                .then(|| self.node.service_kvm())
                .flatten(),
        );
        #[cfg(target_os = "macos")]
        let mut playback_windows = HashMap::new();
        #[cfg(any(windows, test))]
        let mut displays = peer
            .display_console
            .and_then(|session| self.display_leases(session));
        let state_message = |states: &mut watch::Receiver<Snapshot>| {
            let mut state = states
                .borrow_and_update()
                .for_panel(fraud_warnings_supported);
            state.settings_read_only = peer.settings_read_only;
            if !peer.near_console || !live_events {
                state.near_identity = None;
                state.second_screens.clear();
                state.ended_second_screens.clear();
            }
            if kvm.0.is_none() {
                state.near_kvm = None;
            }
            #[cfg(any(windows, test))]
            {
                state.display_lease_supported = peer.display_console.is_some();
            }
            if !peer.interactive {
                state.incoming.clear();
                state.confirmations.clear();
            }
            ServerMessage::State(Box::new(state))
        };
        tokio::time::timeout(
            Duration::from_secs(3),
            wire::write(&mut stream, &state_message(&mut states)),
        )
        .await
        .map_err(|_| io::Error::from(io::ErrorKind::TimedOut))??;
        let (mut reader, mut writer) = tokio::io::split(stream);
        let (requests, mut incoming) = mpsc::channel(16);
        let reader = tokio::task::spawn_local(async move {
            while let Ok(request) = wire::read::<ClientMessage>(&mut reader).await {
                if requests.send(request).await.is_err() {
                    break;
                }
            }
        });
        struct Reader(AbortHandle);
        impl Drop for Reader {
            fn drop(&mut self) {
                self.0.abort();
            }
        }
        let _reader = Reader(reader.abort_handle());
        let mut tick = tokio::time::interval(Duration::from_millis(100));
        loop {
            let response = tokio::select! {
                request = incoming.recv() => {
                    if !valid() { break; }
                    match request {
                        Some(ClientMessage::Call { id, command: Command::NearReady { desktop } }) => {
                            let result = if !peer.near_console || !live_events {
                                Err(near_denied())
                            } else { self.node.attach_near_desktop(desktop).map(|attachment| {
                                near.attachment = Some(attachment);
                                serde_json::Value::Null
                            }).map_err(core_error) };
                            ServerMessage::Reply { id, result }
                        }
                        Some(ClientMessage::Call { id, command: Command::NearDiscovery { cast, kvm } }) => {
                            let result = near.attachment.as_ref().ok_or_else(near_denied).map(|attachment| {
                                attachment.discovery(cast, kvm);
                                serde_json::Value::Null
                            });
                            ServerMessage::Reply { id, result }
                        }
                        Some(ClientMessage::Call { id, command: Command::NearBrowse { millis } }) => {
                            let error = if near.attachment.is_none() {
                                near_denied()
                            } else if near.replies.len() >= 4 {
                                Failure::new("busy", "Too many LAN discovery requests")
                            } else {
                                let node = self.node.clone();
                                near.replies.spawn_local(async move {
                                    let result = node
                                        .discover_lan_with_status(Duration::from_millis(millis.min(2000)))
                                        .await
                                        .map_err(core_error)
                                        .and_then(|devices| serde_json::to_value(devices)
                                            .map_err(|error| Failure::new("internal", &error.to_string())));
                                    (id, result)
                                });
                                continue;
                            };
                            ServerMessage::Reply { id, result: Err(error) }
                        }
                        Some(ClientMessage::Call { id, command: Command::NearDial(request) }) => {
                            let result = if self.node.service_owns_kvm() && matches!(&request.destination, kd_core::near::Dial::Kvm(_)) {
                                Err(kvm_failure(kd_core::kvm::Error::Unsupported))
                            } else {
                                near.attachment.as_ref().ok_or_else(near_denied).and_then(|attachment| {
                                    if near.dials.len() >= 16 { return Err(Failure::new("busy", "Too many near sessions")); }
                                    let request_id = request.id;
                                    let dial = attachment.dial(request);
                                    near.dials.spawn_local(async move { (request_id, dial.await) });
                                    Ok(serde_json::Value::Null)
                                })
                            };
                            ServerMessage::Reply { id, result }
                        }
                        Some(ClientMessage::Call { id, command: Command::NearSecondScreen { session, side } }) => {
                            let result = if near.attachment.is_some() { self.second_screen(&session, side).await } else { Err(near_denied()) };
                            ServerMessage::Reply { id, result }
                        }
                        Some(ClientMessage::Call { id, command: Command::NearKvm { operation } }) => {
                            let error = match &kvm.0 {
                                Some(service) if near.replies.len() < 8 => {
                                    let service = service.clone();
                                    near.replies.spawn_local(async move {
                                        (id, service.call(&operation).await.map(|()| serde_json::Value::Null).map_err(kvm_failure))
                                    });
                                    continue;
                                }
                                Some(_) => Failure::new("busy", "Too many near requests"),
                                None => kvm_failure(kd_core::kvm::Error::Unsupported),
                            };
                            ServerMessage::Reply { id, result: Err(error) }
                        }
                        Some(ClientMessage::Call { id, command: Command::NearKvmCandidates { devices } }) => {
                            let result = kvm.0.as_ref().ok_or_else(|| kvm_failure(kd_core::kvm::Error::Unsupported)).map(|service| {
                                service.set_panel_devices(devices);
                                serde_json::Value::Null
                            });
                            ServerMessage::Reply { id, result }
                        }
                        #[cfg(target_os = "macos")]
                        Some(ClientMessage::Call { id, command: Command::NearPlaybackWindow { session, title } }) => {
                            let result = match (title, peer.console_pid, near.attachment.as_ref()) {
                                (None, _, _) => { playback_windows.remove(&session); Ok(serde_json::Value::Null) }
                                (Some(title), Some(pid), Some(attachment)) if attachment.owns_companion(&session) => {
                                    match playback_windows.entry(session) {
                                        std::collections::hash_map::Entry::Occupied(_) => Ok(serde_json::Value::Null),
                                        std::collections::hash_map::Entry::Vacant(entry) => {
                                            exclude_playback_window(pid, title).await.map(|window| {
                                                entry.insert(window);
                                                serde_json::Value::Null
                                            })
                                        }
                                    }
                                }
                                _ => Err(near_denied()),
                            };
                            ServerMessage::Reply { id, result }
                        }
                        #[cfg(any(windows, test))]
                        Some(ClientMessage::Call { id, command: Command::DisplayLease(request) }) => {
                            let result = match &mut displays {
                                Some(displays) => displays.call(request, &valid).await,
                                None => Err(crate::display_lease::denied()),
                            };
                            ServerMessage::Reply { id, result }
                        }
                        Some(ClientMessage::Call { id, command }) => {
                            let result = match permitted(&command) {
                                Ok(()) => self.call(command, peer.console_login, fraud_warnings_supported).await,
                                Err(error) => Err(error),
                            };
                            ServerMessage::Reply { id, result }
                        }
                        _ => break,
                    }
                }
                event = events.recv(), if live_events => {
                    match event {
                        Ok(PanelEvent::Rejection(_)) if !host_rejections => continue,
                        Ok(PanelEvent::GroupChat { desktop_id, .. })
                            if !group_chat || desktop_id != peer.console_login.unwrap_or_default() => continue,
                        Ok(event) => ServerMessage::Event(event),
                        Err(_) => break,
                    }
                }
                offer = async {
                    match &mut near.attachment {
                        Some(near) => near.next().await,
                        None => std::future::pending().await,
                    }
                } => match offer {
                    Some(offer) => ServerMessage::Event(PanelEvent::NearOffer(Box::new(offer))),
                    None => { near.attachment = None; continue; }
                },
                result = near.dials.join_next(), if !near.dials.is_empty() => match result {
                    Some(Ok((id, Err(error)))) => ServerMessage::Event(PanelEvent::NearDialFailed {
                        id, cast_status: kd_core::cast::status(&error) as i32,
                    }),
                    _ => continue,
                },
                result = near.replies.join_next(), if !near.replies.is_empty() => match result {
                    Some(Ok((id, result))) => ServerMessage::Reply { id, result },
                    _ => continue,
                },
                state = states.changed() => {
                    if state.is_err() { break; }
                    state_message(&mut states)
                }
                _ = tick.tick() => {
                    if !valid() { break; }
                    #[cfg(target_os = "macos")]
                    playback_windows.retain(|id, _| near.attachment.as_ref().is_some_and(|attachment| attachment.owns_companion(id)));
                    #[cfg(any(windows, test))]
                    if let Some(displays) = &mut displays { displays.revoke_if_disabled().await; }
                    continue;
                }
            };
            if !valid() {
                break;
            }
            // Session metadata must reach the app before its first live message.
            if matches!(response, ServerMessage::Event(_)) && states.has_changed().unwrap_or(false)
            {
                let state = state_message(&mut states);
                tokio::time::timeout(Duration::from_secs(3), wire::write(&mut writer, &state))
                    .await
                    .map_err(|_| io::Error::from(io::ErrorKind::TimedOut))??;
                if !valid() {
                    break;
                }
            }
            tokio::time::timeout(Duration::from_secs(3), wire::write(&mut writer, &response))
                .await
                .map_err(|_| io::Error::from(io::ErrorKind::TimedOut))??;
        }
        Ok(())
    }

    async fn second_screen(
        &self,
        id: &str,
        side: Option<i32>,
    ) -> Result<serde_json::Value, Failure> {
        let session = self
            .node
            .second_screen_sessions()
            .borrow()
            .iter()
            .find(|session| session.id == id)
            .cloned()
            .ok_or_else(|| {
                Failure::new("secondScreenRejected", "The second screen already ended")
            })?;
        if let Some(side) = side {
            let side = kd_core::second_screen::Side::try_from(side)
                .map_err(|_| Failure::new("invalid_argument", "Invalid display side"))?;
            session.set_side(side).await.map_err(core_error)?;
        } else {
            session.stop().await;
        }
        serde_json::to_value(session.summary())
            .map_err(|error| Failure::new("internal", &error.to_string()))
    }

    #[cfg(any(windows, test))]
    fn display_leases(&self, session: u32) -> Option<crate::display_lease::Leases> {
        #[cfg(test)]
        if let Some(backend) = self.test_displays.borrow_mut().take() {
            let host = self.host.clone();
            return Some(crate::display_lease::Leases::new(backend, move || {
                host.second_screen_policy_status()
            }));
        }
        #[cfg(windows)]
        {
            let host = self.host.clone();
            Some(crate::display_lease::Leases::new(
                Box::new(kd_core::second_screen::console_backend(session)),
                move || host.second_screen_policy_status(),
            ))
        }
        #[cfg(not(windows))]
        {
            let _ = session;
            None
        }
    }

    #[cfg(test)]
    pub(crate) fn test_display_backend(&self, backend: Box<dyn kd_core::second_screen::Backend>) {
        self.test_displays.replace(Some(backend));
    }
}

fn switch_failure(error: SwitchError) -> Failure {
    Failure::new(error.code(), &error.to_string())
}

fn near_denied() -> Failure {
    Failure::new(
        "permission_denied",
        "Near sessions require the current console application",
    )
}

fn kvm_failure(error: kd_core::kvm::Error) -> Failure {
    Failure::new(error.code(), &error.to_string())
}

#[cfg(target_os = "macos")]
async fn exclude_playback_window(
    pid: u32,
    title: String,
) -> Result<kd_core::internal::kd_capture::AnnotationWindow, Failure> {
    use kd_core::internal::kd_capture;
    let refused = || {
        Failure::new(
            "secondScreenRejected",
            "The companion playback window is unavailable",
        )
    };
    if title.is_empty() || title.len() > 256 {
        return Err(refused());
    }
    tokio::task::spawn_blocking(move || {
        let windows = kd_capture::macos_all_desktop_windows().map_err(|_| refused())?;
        let mut matches = windows
            .into_iter()
            .filter(|window| window.owner.pid == pid && window.title == title);
        let window = matches
            .next()
            .filter(|_| matches.next().is_none())
            .ok_or_else(refused)?;
        let id = u32::try_from(window.id).map_err(|_| refused())?;
        let guard = kd_capture::reserve_second_screen_window(id);
        guard.exclude().map_err(|_| refused())?;
        Ok(guard)
    })
    .await
    .map_err(|_| refused())?
}

fn to_json(value: impl serde::Serialize) -> Result<serde_json::Value, Failure> {
    serde_json::to_value(value).map_err(|_| switch_failure(SwitchError::ConnectionFailed))
}

fn update_camera_permission(session: &mut Session) {
    let camera = Permission::Camera as i32;
    session
        .max_permissions
        .retain(|permission| *permission != camera);
    if session.permissions.contains(&camera) {
        session.max_permissions.push(camera);
    }
}

/// Executes camera actions for an in-process SDK bridge or its authenticated local panel.
pub async fn camera_action(
    action: wire::CameraAction,
    feature: Option<kd_core::FeatureHandle>,
) -> Result<serde_json::Value, Failure> {
    use wire::CameraAction::*;
    let camera = feature.and_then(|features| features.camera());
    if matches!(action, State) {
        return Ok(serde_json::json!(camera.map(|camera| camera.state())));
    }
    let result = async {
        let camera = camera.ok_or(kd_core::CameraError::Unavailable)?;
        match action {
            State => unreachable!(),
            List => return Ok(serde_json::json!(camera.list().await?)),
            Open { device_id } => camera.open(device_id).await?,
            Switch { device_id } => camera.switch(device_id).await?,
            Close => camera.close().await?,
            Answer { id, allow } => camera.answer(id, allow)?,
        }
        Ok(serde_json::Value::Null)
    }
    .await;
    result.map_err(|error: kd_core::CameraError| Failure::new(error.code(), &error.to_string()))
}

/// Encodes the existing permission enum without adding a second permission model.
pub fn encode(permissions: &[Permission]) -> Vec<i32> {
    permissions
        .iter()
        .map(|permission| *permission as i32)
        .collect()
}
/// Rejects unknown values at the local protocol trust boundary.
pub fn decode(permissions: &[i32]) -> Result<Vec<Permission>, Failure> {
    permissions
        .iter()
        .map(|value| {
            Permission::try_from(*value)
                .map_err(|_| Failure::new("invalid_argument", "Unknown permission"))
        })
        .collect()
}
/// Executes the same voice action for a local panel and an in-process bridge.
pub async fn voice_action(
    action: wire::VoiceAction,
    feature: Option<kd_core::FeatureHandle>,
) -> Result<serde_json::Value, Failure> {
    use kd_core::internal::kd_session::Error;
    use wire::VoiceAction::*;
    let voice = feature.and_then(|features| features.voice());
    let result: kd_core::internal::kd_session::Result<serde_json::Value> = async {
        if matches!(action, State) {
            return Ok(serde_json::json!(voice.as_ref().map(|voice| voice.state())));
        }
        let voice = voice.ok_or(Error::Unsupported("voice calls"))?;
        match action {
            State => unreachable!(),
            Call => return Ok(serde_json::json!(voice.call().await?)),
            Answer { id } => voice.answer(id).await?,
            Reject { id } => voice.reject(id).await?,
            HangUp { id } => voice.hang_up(id).await?,
            Mute { id, muted } => voice.set_muted(id, muted).await?,
            MicrophonePermission => {
                return Ok(serde_json::json!(voice.microphone_permission().await?));
            }
            RequestMicrophone => return Ok(serde_json::json!(voice.request_microphone().await?)),
        }
        Ok(serde_json::Value::Null)
    }
    .await;
    result.map_err(|error| {
        let code = match error {
            Error::Assistance(kd_assist::Error::MicrophonePermission) => {
                "microphone_permission_denied"
            }
            Error::Assistance(kd_assist::Error::VoiceBusy) => "voice_busy",
            Error::Unavailable => "unavailable",
            Error::Unsupported(_) => "unsupported",
            Error::PermissionDenied => "permission_denied",
            Error::Closed => "closed",
            Error::Timeout => "timeout",
            Error::QueueFull => "rate_limited",
            _ => "voice_media_error",
        };
        Failure::new(code, &error.to_string())
    })
}

fn core_error(error: kd_core::Error) -> Failure {
    use kd_core::internal::kd_session;
    let code = match &error {
        kd_core::Error::Settings { code, .. } => code,
        kd_core::Error::Session(kd_session::Error::PermissionDenied) => "permission_denied",
        kd_core::Error::Session(kd_session::Error::RateLimited) => "rate_limited",
        kd_core::Error::Session(kd_session::Error::SecondScreen(
            kd_core::second_screen::Status::DisplayFailed,
        )) => "secondScreenDisplayFailed",
        kd_core::Error::Session(kd_session::Error::Protocol(_)) => "invalid_argument",
        kd_core::Error::Session(kd_session::Error::Unavailable) => "unavailable",
        kd_core::Error::Session(kd_session::Error::NoActiveGroupVoice) => "no_active_group_voice",
        kd_core::Error::Session(kd_session::Error::Assistance(
            kd_assist::Error::MicrophonePermission,
        )) => "microphone_permission_denied",
        kd_core::Error::Session(kd_session::Error::Assistance(kd_assist::Error::VoiceBusy)) => {
            "voice_busy"
        }
        kd_core::Error::Session(kd_session::Error::Closed) => "closed",
        kd_core::Error::Closed => "closed",
        _ => "network",
    };
    Failure {
        code: code.into(),
        message: error.to_string(),
    }
}

/// A private Unix listener whose accepted connections are retired when dropped.
#[cfg(unix)]
pub struct LocalListener {
    task: tokio::task::JoinHandle<()>,
    stop: Option<tokio::sync::oneshot::Sender<()>>,
    path: std::path::PathBuf,
}
#[cfg(unix)]
impl LocalListener {
    /// Releases panel connections before handing the host state to another process.
    pub async fn shutdown(mut self) {
        if let Some(stop) = self.stop.take() {
            let _ = stop.send(());
        }
        let _ = (&mut self.task).await;
    }
}
#[cfg(unix)]
impl Drop for LocalListener {
    fn drop(&mut self) {
        self.task.abort();
        let _ = std::fs::remove_file(&self.path);
    }
}
#[cfg(unix)]
pub(crate) fn bind_unix(
    path: &std::path::Path,
    owner: u32,
    mode: u32,
) -> io::Result<tokio::net::UnixListener> {
    use std::os::unix::fs::{FileTypeExt, MetadataExt, PermissionsExt};
    match std::fs::symlink_metadata(path) {
        Ok(metadata) => {
            if !metadata.file_type().is_socket() || metadata.uid() != owner {
                return Err(io::Error::from(io::ErrorKind::PermissionDenied));
            }
            std::fs::remove_file(path)?;
        }
        Err(error) if error.kind() == io::ErrorKind::NotFound => {}
        Err(error) => return Err(error),
    }
    let listener = tokio::net::UnixListener::bind(path)?;
    if let Err(error) = std::fs::set_permissions(path, std::fs::Permissions::from_mode(mode)) {
        let _ = std::fs::remove_file(path);
        return Err(error);
    }
    Ok(listener)
}

/// Binds a 0600 socket in an existing private directory and validates every peer UID.
#[cfg(unix)]
pub fn listen_unix(
    path: &std::path::Path,
    panel: Rc<Panel>,
    authorized: impl Fn() -> bool + Clone + 'static,
) -> io::Result<LocalListener> {
    use std::os::unix::fs::{MetadataExt, PermissionsExt};
    let parent = std::fs::symlink_metadata(
        path.parent()
            .ok_or_else(|| io::Error::from(io::ErrorKind::InvalidInput))?,
    )?;
    if !parent.is_dir() || parent.permissions().mode() & 0o077 != 0 {
        return Err(io::Error::from(io::ErrorKind::PermissionDenied));
    }
    let uid = parent.uid();
    let listener = bind_unix(path, uid, 0o600)?;
    let (stop, mut stopped) = tokio::sync::oneshot::channel();
    let task = tokio::task::spawn_local(async move {
        let mut connections = tokio::task::JoinSet::new();
        loop {
            tokio::select! {
                _ = &mut stopped => break,
                accepted = listener.accept() => {
                    let Ok((stream, _)) = accepted else { break; };
                    let Ok(peer) = stream.peer_cred() else { continue; };
                    if peer.uid() != uid || !authorized() { continue; }
                    let panel = panel.clone(); let authorized = authorized.clone();
                    connections.spawn_local(async move {
                        let _ = panel.serve_peer(stream, PanelPeer {
                            session: None,
                            console_login: None,
                            interactive: true,
                            settings_read_only: false,
                            near_console: true,
                            #[cfg(target_os = "macos")]
                            console_pid: peer.pid().and_then(|pid| u32::try_from(pid).ok()),
                            #[cfg(test)]
                            display_console: None,
                        }, authorized, |_| Ok(())).await;
                    });
                }
                _ = connections.join_next(), if !connections.is_empty() => {}
            }
        }
        connections.shutdown().await;
    });
    Ok(LocalListener {
        task,
        stop: Some(stop),
        path: path.into(),
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::control_client::Client;

    #[tokio::test]
    async fn authorized_windows_sessions_hold_independent_panel_leases() {
        tokio::task::LocalSet::new()
            .run_until(async {
                let directory = tempfile::tempdir().unwrap();
                let node = Node::new(kd_core::NodeConfig {
                    data_dir: Some(directory.path().into()),
                    server: Some(String::new()),
                    listen: "127.0.0.1:0".parse().unwrap(),
                    ..Default::default()
                })
                .unwrap();
                let host = Rc::new(
                    node.host(kd_core::HostConfig {
                        pattern: true,
                        ..Default::default()
                    })
                    .await
                    .unwrap(),
                );
                let panel = Panel::start(&node, host.clone(), false, false, Rc::new(Deny)).unwrap();
                let open = |session| {
                    let (server, client) = tokio::io::duplex(4096);
                    let task = tokio::task::spawn_local(panel.clone().serve_panel(
                        server,
                        Some(session),
                        None,
                        || true,
                    ));
                    (task, client)
                };
                let (console_task, console) = open(1);
                let (console, _) = Client::from_stream(console).await.unwrap();
                let (rdp_task, rdp) = open(2);
                let (rdp, mut states) = Client::from_stream(rdp).await.unwrap();
                let (duplicate, client) = open(1);
                assert!(Client::from_stream(client).await.is_err());
                assert_eq!(
                    duplicate.await.unwrap().unwrap_err().kind(),
                    io::ErrorKind::PermissionDenied
                );

                drop(console);
                console_task.await.unwrap().unwrap();
                let password = rdp.call(Command::RefreshPassword).await.unwrap();
                states
                    .wait_for(|state| password.as_str() == Some(state.one_time_password.as_str()))
                    .await
                    .unwrap();
                drop(rdp);
                rdp_task.await.unwrap().unwrap();
                host.shutdown().await.unwrap();
            })
            .await;
    }
}
