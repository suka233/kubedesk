//! Structured agent operations, local consent, activity arbitration, and audit.

use async_trait::async_trait;
use kd_proto::v1::{self as wire, AgentStatus, Permission};
use kd_session::runtime::{AgentCall, AgentCallOrigin, AgentReply};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::{
    collections::HashMap,
    io::Write,
    path::PathBuf,
    rc::Rc,
    sync::{
        Arc, Mutex,
        atomic::{AtomicBool, AtomicU64, Ordering},
    },
    time::{Duration, SystemTime},
};
use tokio::sync::{broadcast, mpsc, oneshot};

#[cfg(any(target_os = "linux", target_os = "macos", target_os = "windows"))]
mod desktop;
mod exec;
#[cfg(any(target_os = "linux", target_os = "macos", target_os = "windows"))]
pub use desktop::DesktopAgent;
pub use exec::{ExecOptions, ExecResult, execute};

/// Local agent policy, applied in addition to every session grant.
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub struct AgentPolicy {
    /// Explicit opt-in; ordinary desktop hosts do not expose agent access.
    pub enabled: bool,
    /// Methods available to an authenticated agent.
    pub methods: Vec<String>,
    /// Methods requiring an individual local human decision.
    pub confirm: Vec<String>,
    /// Allows control-level actions while coordinate input is paused.
    pub controls_while_paused: bool,
    /// Includes method results in the local audit. Default records metadata only.
    pub retain_output: bool,
    /// Allows a separately confirmed SYSTEM command when no user is logged in.
    pub allow_no_user: bool,
}
impl Default for AgentPolicy {
    fn default() -> Self {
        Self {
            enabled: false,
            methods: [
                "exec",
                "screenshot",
                "list_windows",
                "ui_tree",
                "ui_find",
                "ui_action",
                "mouse",
                "keyboard",
                "type_text",
                "upload",
                "download",
                "list_dir",
                "stat",
                "mkdir",
                "terminal",
                "port_forward_open",
                "port_forward_close",
            ]
            .into_iter()
            .map(String::from)
            .collect(),
            confirm: [
                "exec",
                "terminal",
                "upload",
                "mkdir",
                "port_forward_open",
                "ui_action",
            ]
            .into_iter()
            .map(String::from)
            .collect(),
            controls_while_paused: true,
            retain_output: false,
            allow_no_user: false,
        }
    }
}

/// Host-local agent status and approval events. Render Started until Stopped.
#[derive(Clone, Debug)]
pub enum AgentEvent {
    /// Show the persistent agent indicator and a local stop control.
    Started {
        /// Session carrying the agent.
        session_id: String,
    },
    /// Remove this session's indicator.
    Stopped {
        /// Session that ended.
        session_id: String,
    },
    /// Local activity or failed/uncertain monitoring latched coordinate input off.
    Paused {
        /// Session awaiting a local hand-back.
        session_id: String,
    },
    /// A local hand-back succeeded and coordinate operations may resume.
    Resumed {
        /// Session whose backend accepted the hand-back.
        session_id: String,
    },
    /// A single operation awaits a human decision. Default and timeout deny.
    Confirmation {
        /// Local approval identifier, separate from network request IDs.
        approval_id: u64,
        /// Session requesting the operation.
        session_id: String,
        /// Method to approve once.
        method: String,
        /// Exact arguments for a reviewable decision.
        params: Value,
        /// Core time when consent was requested.
        requested_at: SystemTime,
        /// Deadline after which the core refuses the action.
        expires_at: SystemTime,
    },
    /// A pending prompt expired or its operation/session was cancelled.
    ConfirmationClosed {
        /// Original local confirmation identifier.
        approval_id: u64,
    },
    /// A completed call recorded in the local audit log, without arguments or output.
    Activity {
        /// Authenticated session identifier.
        session_id: String,
        /// Authenticated controller name (or device ID if unnamed).
        peer_name: String,
        /// Structured method name.
        method: String,
        /// Whether policy and local consent allowed the operation.
        allowed: bool,
        /// Actual audit outcome.
        status: AgentStatus,
        /// Time recorded by the core.
        at: SystemTime,
    },
}

/// Native resources stay on their owning LocalSet thread.
#[async_trait(?Send)]
pub trait AgentBackend {
    /// Advances for newly observed local activity, including while already paused.
    fn activity_generation(&self) -> u64 {
        0
    }
    /// Whether default execution would inherit an elevated host process token.
    fn requires_privileged_consent(&self) -> bool {
        false
    }
    /// Executes one authorized method; network identity and policy checks are upstream.
    async fn call(&mut self, method: &str, params: Value) -> AgentReply;
    /// Keeps the collaboration reservation through native coordinate input.
    async fn coordinate_call(
        &mut self,
        method: &str,
        params: Value,
        permit: kd_session::runtime::AgentInputPermit,
    ) -> AgentReply {
        let _permit = permit;
        self.call(method, params).await
    }
    /// Polls hardware state and releases held input when human activity is observed.
    fn paused(&mut self) -> bool;
    /// Called only following a local human confirmation.
    fn resume(&mut self) -> bool;
}
/// Creates one backend per authenticated agent session.
pub type AgentBackendFactory = Rc<dyn Fn() -> crate::Result<Box<dyn AgentBackend>>>;

struct PendingAction {
    reply: oneshot::Sender<bool>,
    deadline: tokio::time::Instant,
}

pub(crate) struct Registry {
    pub events: broadcast::Sender<AgentEvent>,
    pub enabled: AtomicBool,
    pub retired: tokio::sync::watch::Sender<u64>,
    next: AtomicU64,
    approvals: Mutex<HashMap<u64, PendingAction>>,
    paused: AtomicBool,
    activity: Mutex<HashMap<String, (u64, bool)>>,
}
impl Registry {
    pub fn new() -> Arc<Self> {
        Arc::new(Self {
            events: broadcast::channel(64).0,
            enabled: AtomicBool::new(true),
            retired: tokio::sync::watch::channel(0).0,
            next: AtomicU64::new(1),
            approvals: Mutex::new(HashMap::new()),
            paused: AtomicBool::new(false),
            activity: Mutex::new(HashMap::new()),
        })
    }
    pub fn confirm(&self, id: u64, allow: bool) -> bool {
        let reply = self
            .approvals
            .lock()
            .expect("agent approvals poisoned")
            .remove(&id);
        let Some(pending) = reply else {
            return false;
        };
        if pending.deadline > tokio::time::Instant::now() && pending.reply.send(allow).is_ok() {
            return true;
        }
        let _ = self
            .events
            .send(AgentEvent::ConfirmationClosed { approval_id: id });
        false
    }
    async fn approval(&self, session_id: &str, method: &str, params: &Value) -> bool {
        struct Pending<'a>(&'a Registry, u64);
        impl Drop for Pending<'_> {
            fn drop(&mut self) {
                if self
                    .0
                    .approvals
                    .lock()
                    .expect("agent approvals poisoned")
                    .remove(&self.1)
                    .is_some()
                {
                    let _ = self.0.events.send(AgentEvent::ConfirmationClosed {
                        approval_id: self.1,
                    });
                }
            }
        }
        let id = self.next.fetch_add(1, Ordering::Relaxed);
        let (reply, receive) = oneshot::channel();
        let deadline = tokio::time::Instant::now() + Duration::from_secs(45);
        let requested_at = SystemTime::now();
        self.approvals
            .lock()
            .expect("agent approvals poisoned")
            .insert(id, PendingAction { reply, deadline });
        let _pending = Pending(self, id);
        let sent = self.events.send(AgentEvent::Confirmation {
            approval_id: id,
            session_id: session_id.into(),
            method: method.into(),
            params: params.clone(),
            requested_at,
            expires_at: requested_at + Duration::from_secs(45),
        });
        sent.is_ok()
            && tokio::time::timeout_at(deadline, receive)
                .await
                .is_ok_and(|v| v.unwrap_or(false))
    }
}

/// Maps server-issued session scopes to the existing permission model.
pub(crate) fn scope_allows(scopes: &[String], permission: Permission) -> bool {
    let scope = match permission {
        Permission::View => "view",
        Permission::Input => "input",
        Permission::ClipboardRead | Permission::ClipboardWrite => "clipboard",
        Permission::FileRead | Permission::FileWrite => "file",
        Permission::Terminal => "terminal",
        Permission::Tunnel => "tunnel",
        Permission::Agent => "agent",
        Permission::Chat => return true,
        _ => return false,
    };
    scopes.iter().any(|v| v == scope)
}

pub(crate) fn valid_authorization(
    auth: &wire::AgentAuthorization,
    device_id: Option<&str>,
) -> bool {
    !auth.token_id.is_empty()
        && auth.token_id.len() <= 128
        && auth
            .scopes
            .iter()
            .any(|s| s == "sessions:create" || s == "admin")
        && (auth.expires_at_ms == 0 || auth.expires_at_ms > epoch_ms())
        && (auth.device_ids.is_empty()
            || device_id.is_some_and(|id| auth.device_ids.iter().any(|v| v == id)))
}

pub(crate) struct CoordinateControl {
    pub access: kd_session::runtime::AgentCollaboration,
    pub desktop: Rc<dyn Fn() -> Option<u64>>,
}

pub(crate) struct Service {
    pub collaboration: Option<CoordinateControl>,
    pub id: String,
    pub peer_name: String,
    pub policy: AgentPolicy,
    pub backend: AgentBackendFactory,
    pub registry: Arc<Registry>,
    pub control: Option<Arc<kd_rendezvous::ControlConnection>>,
    pub audit_path: PathBuf,
    pub authorization: Option<wire::AgentAuthorization>,
    pub grants: Vec<Permission>,
    pub path: String,
    pub effective: tokio::sync::watch::Receiver<crate::policy::EffectivePolicy>,
}
impl Service {
    fn permits(&self, needed: Permission) -> bool {
        let effective = self.effective.borrow();
        self.grants.contains(&needed)
            && effective.permissions.contains(&needed)
            && effective.permissions.contains(&Permission::Agent)
    }
    fn paused(&self, backend: &mut dyn AgentBackend) -> bool {
        let local = backend.paused();
        let generation = backend.activity_generation();
        let mut sources = self
            .registry
            .activity
            .lock()
            .expect("agent activity poisoned");
        let previous = sources
            .entry(self.id.clone())
            .or_insert((generation, false));
        if local && (generation != previous.0 || !previous.1) {
            self.registry.paused.store(true, Ordering::Release);
        }
        *previous = (generation, local);
        local || self.registry.paused.load(Ordering::Acquire)
    }
    async fn audit(&self, request: &AgentCall, stage: &str, detail: Value) -> crate::Result<()> {
        let at = SystemTime::now();
        let record = json!({"at_ms": at.duration_since(SystemTime::UNIX_EPOCH).unwrap_or_default().as_millis(), "session_id":self.id,"token_id":self.authorization.as_ref().map(|a| &a.token_id),"request_id":request.request_id,"method":request.method,"stage":stage,"detail":detail});
        let mut options = std::fs::OpenOptions::new();
        options.create(true).append(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            options.mode(0o600);
        }
        let mut file = options.open(&self.audit_path)?;
        writeln!(file, "{record}")?;
        file.sync_data()?;
        if stage != "requested" {
            let status = match stage {
                "ok" => AgentStatus::Ok,
                "denied" => AgentStatus::Denied,
                "paused" => AgentStatus::Paused,
                "unsupported" => AgentStatus::Unsupported,
                _ => AgentStatus::Failed,
            };
            let _ = self.registry.events.send(AgentEvent::Activity {
                session_id: self.id.clone(),
                peer_name: self.peer_name.clone(),
                method: request.method.clone(),
                allowed: detail["allowed"]
                    .as_bool()
                    .unwrap_or(status == AgentStatus::Ok),
                status,
                at,
            });
        }
        if let Some(control) = &self.control {
            control
                .report_session(wire::SessionReport {
                    session_id: self.id.clone(),
                    path: self.path.clone(),
                    agent_action: Some(wire::AgentAudit {
                        request_id: request.request_id,
                        method: request.method.clone(),
                        stage: stage.into(),
                        detail_json: detail.to_string(),
                    }),
                    ..Default::default()
                })
                .await?;
        }
        Ok(())
    }
    async fn perform(
        &self,
        backend: &mut dyn AgentBackend,
        method: &str,
        params: &Value,
        execute: bool,
    ) -> AgentReply {
        let denied = |message| AgentReply::error(AgentStatus::Denied, message);
        if self.registry.events.receiver_count() == 0 {
            return denied("local agent indicator is unavailable");
        }
        if !self.registry.enabled.load(Ordering::Acquire) || self.authorization.is_none() {
            return denied("a server-verified agent token is required");
        }
        if self
            .authorization
            .as_ref()
            .is_some_and(|v| v.expires_at_ms != 0 && v.expires_at_ms <= epoch_ms())
        {
            return denied("agent token expired");
        }
        if !self.policy.methods.iter().any(|v| v == method)
            && !matches!(method, "agent.status" | "agent.resume")
        {
            return denied("method is disabled by local policy");
        }
        let needed = match method {
            "screenshot" | "list_windows" | "ui_tree" | "ui_find" => Permission::View,
            "mouse" | "keyboard" | "type_text" | "ui_action" => Permission::Input,
            "upload" | "remove" | "mkdir" | "rename" => Permission::FileWrite,
            "download" | "list_dir" | "stat" => Permission::FileRead,
            "port_forward_open" | "port_forward_close" => Permission::Tunnel,
            "terminal" => Permission::Terminal,
            _ => Permission::Agent,
        };
        if !self.permits(needed) {
            return denied("method permission denied");
        }
        if method == "agent.status" {
            return AgentReply::ok(json!({"paused":self.paused(backend)}));
        }
        if method == "agent.resume" {
            if !self.registry.approval(&self.id, method, params).await {
                return denied("local hand-back was not confirmed");
            }
            if !self.permits(needed) {
                return denied("agent permission revoked while awaiting hand-back");
            }
            // The confirmation gesture itself is real input. Wait for its key
            // or button release to settle before handing control back.
            let deadline = tokio::time::Instant::now() + Duration::from_secs(2);
            let mut quiet_since = tokio::time::Instant::now();
            let mut generation = backend.activity_generation();
            let settled = loop {
                self.paused(backend);
                let current = backend.activity_generation();
                if current != generation {
                    generation = current;
                    quiet_since = tokio::time::Instant::now();
                }
                if quiet_since.elapsed() >= Duration::from_millis(200) {
                    break true;
                }
                if tokio::time::Instant::now() >= deadline {
                    break false;
                }
                tokio::time::sleep(Duration::from_millis(20)).await;
            };
            if !self.permits(needed) {
                return denied("agent permission revoked while settling hand-back");
            }
            let resumed = settled && backend.resume();
            if resumed {
                self.registry
                    .activity
                    .lock()
                    .expect("agent activity poisoned")
                    .insert(self.id.clone(), (backend.activity_generation(), false));
                self.registry.paused.store(false, Ordering::Release);
                let _ = self.registry.events.send(AgentEvent::Resumed {
                    session_id: self.id.clone(),
                });
            }
            return AgentReply::ok(json!({"resumed":resumed}));
        }
        if self.paused(backend)
            && (matches!(method, "mouse" | "keyboard" | "type_text")
                || method == "ui_action" && !self.policy.controls_while_paused)
        {
            return AgentReply::error(AgentStatus::Paused, "已暂停：等待被控端的人确认交还控制权");
        }
        let elevated = matches!(method, "exec" | "terminal")
            && (backend.requires_privileged_consent()
                || method == "exec"
                    && params
                        .get("identity")
                        .and_then(Value::as_str)
                        .is_some_and(|v| v != "user"));
        if (elevated || self.policy.confirm.iter().any(|v| v == method))
            && !self.registry.approval(&self.id, method, params).await
        {
            return denied("local confirmation refused or timed out");
        }
        if !self.permits(needed) {
            return denied("method permission revoked while awaiting confirmation");
        }
        if self.paused(backend)
            && (matches!(method, "mouse" | "keyboard" | "type_text")
                || method == "ui_action" && !self.policy.controls_while_paused)
        {
            return AgentReply::error(AgentStatus::Paused, "已暂停：等待被控端的人确认交还控制权");
        }
        if !execute || matches!(method, "port_forward_open" | "port_forward_close") {
            return AgentReply::ok(json!({"authorized":true}));
        }
        let input_permit = if matches!(method, "mouse" | "keyboard" | "type_text")
            && let Some(collaboration) = &self.collaboration
        {
            match (collaboration.desktop)()
                .and_then(|id| collaboration.access.coordinate_input(id).ok())
            {
                Some(permit) => Some(permit),
                None => {
                    return AgentReply::error(
                        AgentStatus::Paused,
                        "the current operator is using this desktop",
                    );
                }
            }
        } else {
            None
        };
        if let Some(permit) = input_permit {
            backend
                .coordinate_call(method, params.clone(), permit)
                .await
        } else {
            backend.call(method, params.clone()).await
        }
    }
    pub async fn run(self, mut requests: mpsc::Receiver<AgentCall>) {
        let mut backend = match (self.backend)() {
            Ok(backend) => backend,
            Err(error) => {
                tracing::warn!(%error,"agent backend unavailable");
                return;
            }
        };
        if self
            .registry
            .events
            .send(AgentEvent::Started {
                session_id: self.id.clone(),
            })
            .is_err()
        {
            return;
        }
        let mut tick = tokio::time::interval(Duration::from_millis(20));
        let mut was_paused = false;
        loop {
            tokio::select! {
                _ = tick.tick() => {
                    let paused = self.paused(&mut *backend);
                    if paused && !was_paused { let _ = self.registry.events.send(AgentEvent::Paused { session_id: self.id.clone() }); }
                    was_paused = paused;
                }
                request = requests.recv() => {
                    let Some(mut request) = request else { break; };
                    if let AgentCallOrigin::Completed(success) = request.origin {
                        let result=self.audit(&request,if success {"ok"} else {"failed"},json!({"source":"feature_service","allowed":true})).await;
                        let reply=if result.is_ok() {AgentReply::ok(json!({}))} else {AgentReply::error(AgentStatus::Failed,"completion audit unavailable")};
                        let _=request.reply.send(reply);continue;
                    }
                    let summary=match request.method.as_str() {
                        "exec"=>json!({"program":request.params["argv"][0],"argc":request.params["argv"].as_array().map(Vec::len),"identity":request.params["identity"],"timeout_ms":request.params["timeout_ms"]}),
                        "type_text"=>json!({"utf8_bytes":request.params["text"].as_str().map(str::len)}),
                        "ui_action"=>json!({"element_id":request.params["element_id"],"action":request.params["action"]}),
                        _=>request.params.clone(),
                    };
                    let (reply, allowed) = if let Err(error) = self.audit(&request, "requested", summary).await {
                        (AgentReply::error(AgentStatus::Denied, format!("audit unavailable: {error}")), false)
                    } else {
                        let result = self.perform(&mut *backend, &request.method, &request.params, matches!(request.origin,AgentCallOrigin::Control));
                        tokio::pin!(result);
                        tokio::select! {
                            reply = &mut result => {
                                let allowed = !matches!(reply.status, AgentStatus::Denied | AgentStatus::Paused | AgentStatus::Unspecified);
                                (reply, allowed)
                            },
                            _ = request.reply.closed() => (AgentReply::error(AgentStatus::Failed,"request cancelled"), false),
                        }
                    };
                    let stage = match reply.status { AgentStatus::Ok => "ok", AgentStatus::Denied => "denied", AgentStatus::Paused => "paused", AgentStatus::Unsupported => "unsupported", _ => "failed" };
                    // Output retention is local and explicit. Server audit remains metadata-only.
                    let detail = json!({"error":reply.error,"allowed":allowed});
                    if self.policy.retain_output {
                        let retained=(||->std::io::Result<()> {
                            let mut options=std::fs::OpenOptions::new();options.create(true).append(true);
                            #[cfg(unix)] {use std::os::unix::fs::OpenOptionsExt;options.mode(0o600);}
                            let mut file=options.open(self.audit_path.with_file_name("agent-output.jsonl"))?;
                            writeln!(file,"{}",json!({"at_ms":epoch_ms(),"session_id":self.id,"request_id":request.request_id,"method":request.method,"result":reply.result}))?;file.sync_data()
                        })();
                        if let Err(error)=retained {tracing::error!(%error,"agent output retention failed");}
                    }
                    let audit = if matches!(request.origin,AgentCallOrigin::Authorize) && reply.status==AgentStatus::Ok {Ok(())} else {self.audit(&request, stage, detail).await};
                    let reply = if audit.is_err() { AgentReply::error(AgentStatus::Failed,"action finished; completion audit unavailable") } else { reply };
                    let _ = request.reply.send(reply);
                }
            }
        }
    }
}
impl Drop for Service {
    fn drop(&mut self) {
        self.registry
            .activity
            .lock()
            .expect("agent activity poisoned")
            .remove(&self.id);
        let _ = self.registry.events.send(AgentEvent::Stopped {
            session_id: self.id.clone(),
        });
    }
}
pub(crate) struct AgentTask(pub tokio::task::JoinHandle<()>);
impl Drop for AgentTask {
    fn drop(&mut self) {
        self.0.abort();
    }
}

pub(crate) fn default_backend(
    factory: crate::ResourceFactory,
    pattern: bool,
) -> crate::Result<Box<dyn AgentBackend>> {
    #[cfg(any(target_os = "macos", target_os = "windows", target_os = "linux"))]
    {
        Ok(Box::new(if pattern {
            DesktopAgent::headless(factory)
        } else {
            DesktopAgent::new(factory)
        }))
    }
    #[cfg(not(any(target_os = "macos", target_os = "windows", target_os = "linux")))]
    {
        let _ = (factory, pattern);
        Err(crate::Error::Configuration(
            "agent desktop backend unavailable".into(),
        ))
    }
}
pub(crate) fn epoch_ms() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap_or_default()
        .as_millis()
        .min(i64::MAX as u128) as i64
}

#[cfg(test)]
mod tests {
    use super::*;
    struct Backend {
        paused: bool,
        actions: usize,
        generation: u64,
        privileged: bool,
    }
    #[async_trait(?Send)]
    impl AgentBackend for Backend {
        fn requires_privileged_consent(&self) -> bool {
            self.privileged
        }
        fn activity_generation(&self) -> u64 {
            self.generation
        }
        async fn call(&mut self, _: &str, _: Value) -> AgentReply {
            self.actions += 1;
            AgentReply::ok(json!({}))
        }
        fn paused(&mut self) -> bool {
            self.paused
        }
        fn resume(&mut self) -> bool {
            self.paused = false;
            true
        }
    }
    fn service() -> (Service, broadcast::Receiver<AgentEvent>) {
        let registry = Registry::new();
        let events = registry.events.subscribe();
        let grants = vec![Permission::Agent, Permission::View, Permission::Input];
        let mut policy = crate::policy::EffectivePolicy::local(&crate::HostPolicy::default());
        policy.permissions = grants.clone();
        (
            Service {
                collaboration: None,
                id: "example-session".into(),
                peer_name: "Example controller".into(),
                policy: AgentPolicy {
                    enabled: true,
                    confirm: Vec::new(),
                    ..Default::default()
                },
                backend: Rc::new(|| unreachable!()),
                registry,
                control: None,
                audit_path: "agent-audit.jsonl".into(),
                authorization: Some(wire::AgentAuthorization {
                    token_id: "example-token".into(),
                    scopes: vec!["sessions:create".into()],
                    ..Default::default()
                }),
                grants,
                path: "direct".into(),
                effective: tokio::sync::watch::channel(policy).1,
            },
            events,
        )
    }
    #[test]
    fn a_reply_racing_a_cancelled_receiver_still_publishes_closure() {
        let registry = Registry::new();
        let mut events = registry.events.subscribe();
        let (send, receive) = oneshot::channel();
        registry.approvals.lock().unwrap().insert(
            1,
            PendingAction {
                reply: send,
                deadline: tokio::time::Instant::now() + Duration::from_secs(45),
            },
        );
        drop(receive);
        assert!(!registry.confirm(1, true));
        assert!(matches!(
            events.try_recv().unwrap(),
            AgentEvent::ConfirmationClosed { approval_id: 1 }
        ));
    }

    #[tokio::test(start_paused = true)]
    async fn expired_confirmation_is_rejected_before_the_timeout_task_is_polled() {
        let registry = Registry::new();
        let mut events = registry.events.subscribe();
        let (reply, receive) = oneshot::channel();
        registry.approvals.lock().unwrap().insert(
            1,
            PendingAction {
                reply,
                deadline: tokio::time::Instant::now(),
            },
        );
        assert!(!registry.confirm(1, true));
        assert!(receive.await.is_err());
        assert!(matches!(
            events.try_recv().unwrap(),
            AgentEvent::ConfirmationClosed { approval_id: 1 }
        ));
        assert!(!registry.confirm(1, true));
    }

    #[tokio::test(start_paused = true)]
    async fn confirmations_close_at_the_core_deadline_and_on_cancellation() {
        let registry = Registry::new();
        let mut events = registry.events.subscribe();
        for cancel in [false, true] {
            let copy = registry.clone();
            let task =
                tokio::spawn(
                    async move { copy.approval("example-session", "exec", &json!({})).await },
                );
            let AgentEvent::Confirmation {
                approval_id,
                requested_at,
                expires_at,
                ..
            } = events.recv().await.unwrap()
            else {
                panic!("confirmation expected");
            };
            assert_eq!(
                expires_at.duration_since(requested_at).unwrap(),
                Duration::from_secs(45)
            );
            if cancel {
                task.abort();
                assert!(task.await.unwrap_err().is_cancelled());
            } else {
                tokio::time::advance(Duration::from_secs(44)).await;
                assert!(!task.is_finished());
                assert!(events.try_recv().is_err());
                tokio::time::advance(Duration::from_secs(1)).await;
                assert!(!task.await.unwrap());
            }
            assert!(
                matches!(events.recv().await.unwrap(), AgentEvent::ConfirmationClosed { approval_id: id } if id == approval_id)
            );
            assert!(!registry.confirm(approval_id, true));
        }
    }

    #[tokio::test]
    async fn audit_events_report_real_outcomes_without_arguments_or_output() {
        let root = tempfile::tempdir().unwrap();
        let (mut service, mut events) = service();
        service.audit_path = root.path().join("audit.jsonl");
        let request = AgentCall {
            origin: AgentCallOrigin::Control,
            request_id: 1,
            method: "mouse".into(),
            params: json!({}),
            reply: oneshot::channel().0,
        };
        service
            .audit(&request, "requested", json!({}))
            .await
            .unwrap();
        assert!(events.try_recv().is_err());
        for stage in ["ok", "denied", "paused", "failed"] {
            service.audit(&request, stage, json!({})).await.unwrap();
            let AgentEvent::Activity {
                session_id,
                peer_name,
                method,
                allowed,
                status,
                at,
            } = events.recv().await.unwrap()
            else {
                panic!("activity expected");
            };
            assert_eq!(session_id, service.id);
            assert_eq!(peer_name, "Example controller");
            assert_eq!(method, "mouse");
            assert_eq!(allowed, stage == "ok");
            assert_eq!(status == AgentStatus::Ok, allowed);
            assert!(at <= SystemTime::now());
        }
    }

    #[tokio::test]
    async fn pause_is_latched_and_only_a_local_confirmation_hands_back_control() {
        let (service, mut events) = service();
        let mut backend = Backend {
            paused: true,
            actions: 0,
            generation: 0,
            privileged: false,
        };
        assert_eq!(
            service
                .perform(&mut backend, "mouse", &json!({}), true)
                .await
                .status,
            AgentStatus::Paused
        );
        assert_eq!(
            service
                .perform(&mut backend, "agent.status", &json!({}), true)
                .await
                .result["paused"],
            true
        );
        let params = json!({});
        let result = {
            let resume = service.perform(&mut backend, "agent.resume", &params, true);
            tokio::pin!(resume);
            loop {
                tokio::select! {
                    result=&mut resume=>break result,
                    event=events.recv()=>if let AgentEvent::Confirmation {approval_id,..}=event.unwrap(){service.registry.confirm(approval_id,false);}
                }
            }
        };
        assert_eq!(result.status, AgentStatus::Denied);
        assert!(backend.paused);
        assert_eq!(backend.actions, 0);
    }
    #[tokio::test]
    async fn privileged_identity_always_requires_review_and_missing_indicator_denies_actions() {
        let (service, mut events) = service();
        let mut backend = Backend {
            paused: false,
            actions: 0,
            generation: 0,
            privileged: false,
        };
        let params = json!({"identity":"system","argv":["example-command"]});
        let result = {
            let action = service.perform(&mut backend, "exec", &params, true);
            tokio::pin!(action);
            loop {
                tokio::select! {
                    result=&mut action=>break result,
                    event=events.recv()=>if let AgentEvent::Confirmation {approval_id,method,..}=event.unwrap(){assert_eq!(method,"exec");service.registry.confirm(approval_id,false);}
                }
            }
        };
        assert_eq!(result.status, AgentStatus::Denied);
        drop(events);
        assert_eq!(
            service
                .perform(&mut backend, "exec", &json!({}), true)
                .await
                .status,
            AgentStatus::Denied
        );
        assert_eq!(backend.actions, 0);
    }
    #[tokio::test]
    async fn old_session_pause_does_not_repause_a_confirmed_handoff_but_new_input_does() {
        let (first, mut events) = service();
        let (mut second, _unused) = service();
        second.id = "another-session".into();
        second.registry = first.registry.clone();
        let mut old = Backend {
            paused: true,
            actions: 0,
            generation: 1,
            privileged: false,
        };
        let mut resumed = Backend {
            paused: false,
            actions: 0,
            generation: 0,
            privileged: false,
        };
        assert!(first.paused(&mut old));
        assert!(second.paused(&mut resumed));
        let params = json!({});
        {
            let resume = second.perform(&mut resumed, "agent.resume", &params, true);
            tokio::pin!(resume);
            loop {
                tokio::select! {
                    reply = &mut resume => { assert_eq!(reply.result["resumed"], true); break; }
                    event = events.recv() => if let AgentEvent::Confirmation { approval_id, .. } = event.unwrap() {
                        assert!(first.registry.confirm(approval_id, true));
                    }
                }
            }
        }
        assert!(first.paused(&mut old));
        assert!(!first.registry.paused.load(Ordering::Acquire));
        assert!(!second.paused(&mut resumed));
        old.generation += 1;
        assert!(first.paused(&mut old));
        assert!(second.paused(&mut resumed));
    }
    #[tokio::test]
    async fn permission_revocation_during_confirmation_prevents_the_action() {
        let (mut service, mut events) = service();
        service.policy.confirm.push("ui_action".into());
        let (policy, effective) = tokio::sync::watch::channel(service.effective.borrow().clone());
        service.effective = effective;
        let mut backend = Backend {
            paused: false,
            actions: 0,
            generation: 0,
            privileged: false,
        };
        let params = json!({"element_id":{"generation":1,"index":0},"action":"invoke"});
        let result = {
            let action = service.perform(&mut backend, "ui_action", &params, true);
            tokio::pin!(action);
            loop {
                tokio::select! {
                    result = &mut action => break result,
                    event = events.recv() => if let AgentEvent::Confirmation { approval_id, .. } = event.unwrap() {
                        policy.send_modify(|p| p.permissions.retain(|v| *v != Permission::Input));
                        assert!(service.registry.confirm(approval_id, true));
                    }
                }
            }
        };
        assert_eq!(result.status, AgentStatus::Denied);
        assert_eq!(backend.actions, 0);
    }
    #[tokio::test]
    async fn elevated_host_cannot_skip_terminal_consent() {
        let (mut service, mut events) = service();
        service.grants.push(Permission::Terminal);
        let mut effective = service.effective.borrow().clone();
        effective.permissions.push(Permission::Terminal);
        service.effective = tokio::sync::watch::channel(effective).1;
        let mut backend = Backend {
            paused: false,
            actions: 0,
            generation: 0,
            privileged: true,
        };
        let params = json!({"shell":"example-command"});
        let result = {
            let action = service.perform(&mut backend, "terminal", &params, false);
            tokio::pin!(action);
            loop {
                tokio::select! {
                    result = &mut action => break result,
                    event = events.recv() => if let AgentEvent::Confirmation { approval_id, method, .. } = event.unwrap() {
                        assert_eq!(method, "terminal");
                        assert!(service.registry.confirm(approval_id, false));
                    }
                }
            }
        };
        assert_eq!(result.status, AgentStatus::Denied);
        assert_eq!(backend.actions, 0);
    }
    #[tokio::test]
    async fn handback_waits_for_the_confirmation_gesture_to_settle() {
        struct Release {
            polls: u64,
            last: tokio::time::Instant,
        }
        #[async_trait(?Send)]
        impl AgentBackend for Release {
            fn activity_generation(&self) -> u64 {
                u64::from(self.polls >= 2)
            }
            fn paused(&mut self) -> bool {
                self.polls += 1;
                if self.polls == 2 {
                    self.last = tokio::time::Instant::now();
                }
                true
            }
            fn resume(&mut self) -> bool {
                assert!(self.last.elapsed() >= Duration::from_millis(200));
                true
            }
            async fn call(&mut self, _: &str, _: Value) -> AgentReply {
                unreachable!()
            }
        }
        let (service, mut events) = service();
        let mut backend = Release {
            polls: 0,
            last: tokio::time::Instant::now(),
        };
        let params = json!({});
        let resume = service.perform(&mut backend, "agent.resume", &params, true);
        tokio::pin!(resume);
        loop {
            tokio::select! {
                reply = &mut resume => { assert_eq!(reply.result["resumed"], true); break; }
                event = events.recv() => if let AgentEvent::Confirmation { approval_id, .. } = event.unwrap() {
                    assert!(service.registry.confirm(approval_id, true));
                }
            }
        }
    }
    #[test]
    fn scopes_are_explicit_and_do_not_turn_view_into_input_or_agent() {
        let scopes = vec!["view".into()];
        assert!(scope_allows(&scopes, Permission::View));
        assert!(!scope_allows(&scopes, Permission::Input));
        assert!(!scope_allows(&scopes, Permission::Agent));
        assert!(!AgentPolicy::default().enabled);
    }
}
