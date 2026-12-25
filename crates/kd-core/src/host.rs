#[cfg(target_os = "macos")]
mod activity;

use std::{
    cell::{Cell, RefCell},
    collections::HashMap,
    net::IpAddr,
    rc::Rc,
    sync::{
        Arc, Mutex, OnceLock,
        atomic::{AtomicBool, AtomicU64, AtomicUsize, Ordering},
    },
    time::{Duration, SystemTime},
};

use async_trait::async_trait;
use futures::future::LocalBoxFuture;
use kd_crypto::{PasswordVerifier, PublicIdentity};
use kd_proto::v1::{AuthStatus, DesktopUnavailable, PasswordKind};
use kd_rendezvous::{ControlConnection, ControlStatus, Event, ReconnectBackoff};
use kd_session::{
    HostSession, Role,
    core::ApprovalDecision,
    runtime::{
        CollaborationHost, HostCollaborationHandle, HostDelegate, Resumption, SWITCH_PERMISSIONS,
        SessionEnd, SessionInfo, SessionTraffic, WindowsDesktop, WindowsSessionHost,
        default_windows_session, windows_console_user,
    },
};
use tokio::{
    sync::{broadcast, oneshot, watch},
    task::{JoinHandle, JoinSet},
};
use zeroize::Zeroizing;

use crate::{
    Approval, ApprovalMode, ApprovalRequest, ConnectionPath, Error, Node, PeerInfo, Permission,
    ResourceFactory, Result, SessionPath, WindowsSessionCandidate, WindowsSessionSelection,
    control_switch::{Claim, LocalSwitchIssuer, SwitchError, SwitchResponder, Tickets},
    native_resources,
    node::ClearRetryReason,
    pattern_resources,
    race::{self, Attempt, Candidate},
    state::PasswordRecord,
};

#[cfg(all(target_os = "macos", feature = "screen", feature = "input"))]
mod virtual_display;

#[cfg(all(windows, feature = "screen", feature = "input"))]
mod windows_virtual_display;

#[cfg(all(feature = "input", any(windows, target_os = "macos")))]
mod local_input;

/// Returns confirmed physical input activity in the process's interactive desktop.
#[cfg(all(feature = "input", windows))]
pub fn windows_local_input_activity() -> watch::Receiver<Option<tokio::time::Instant>> {
    local_input::activity()
}

/// Options for a hosted desktop. Capture and input start only after authorization.
pub struct HostConfig {
    /// Optional custom registration ID.
    pub id: Option<String>,
    /// Installs and persists a fixed password verifier.
    pub password: Option<String>,
    /// Generates and refreshes a one-time password, reported through events.
    pub one_time: bool,
    /// Local approval policy, additionally required when a password is configured.
    pub approval: Approval,
    /// Whether the local administrator fixed the approval mode.
    pub approval_mode_managed: bool,
    /// Selects synthetic capture and no-op input instead of desktop access.
    pub pattern: bool,
    /// Replaces all platform factories; called on the host task's thread.
    pub resources: Option<ResourceFactory>,
    /// Session directories and resources from an installed Windows service.
    pub windows_sessions: Option<Rc<dyn WindowsSessionProvider>>,
    /// Locally configured permission, filesystem and tunnel limits.
    pub policy: crate::HostPolicy,
    /// Explicit administrator-owned host settings.
    pub security_overrides: crate::HostSecurityOverrides,
    /// Optional clipboard adapter; None opens the system clipboard on demand.
    pub clipboard: Option<Arc<dyn kd_clipboard::Clipboard>>,
    /// Application-owned system/audio backends; native services otherwise open on demand.
    pub assistance: kd_session::runtime::FeatureOptions,
    /// Workspace provider pinned to a Windows interactive login.
    #[cfg(all(feature = "workspace", target_os = "windows"))]
    pub workspace_provider: Option<Arc<dyn crate::workspace::Provider>>,
    /// Agent access, per-action confirmation and result-retention policy.
    #[cfg(feature = "agent")]
    pub agent: crate::AgentPolicy,
    /// Allows local runtime opt-in within this host's agent policy ceiling.
    #[cfg(feature = "agent")]
    pub agent_control: bool,
    /// Optional service/session-specific agent backend.
    #[cfg(feature = "agent")]
    pub agent_backend: Option<crate::AgentBackendFactory>,
}

/// The console state used by a privileged desktop service.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ServiceDesktopAccess {
    /// The console user can approve new requests.
    Interactive,
    /// Only connections automatically authorized by fixed password can enter.
    Locked,
    /// Capture and input are unavailable in the current console state.
    Unavailable(DesktopUnavailable),
}

/// A service-owned desktop attachment. The epoch changes when its helper is replaced.
pub struct ServiceDesktop {
    /// Reports the current helper epoch and access policy.
    pub state: Rc<dyn Fn() -> (u64, ServiceDesktopAccess)>,
    /// Opens this epoch's resources after authentication and local approval.
    pub open: Rc<dyn Fn(u64) -> LocalBoxFuture<'static, Result<ServiceDesktopResources>>>,
}

/// Resources pinned to the helper that opened an approved service session.
pub struct ServiceDesktopResources {
    /// Capture, input and encoders for this session.
    pub desktop: kd_session::runtime::HostResources,
    /// Opens the clipboard on the helper's graphical desktop.
    pub clipboard: Option<kd_session::runtime::ClipboardFactory>,
    /// Routes audio exclusively to this service's helper.
    #[cfg(feature = "audio")]
    pub audio: Arc<dyn kd_session::runtime::AudioBackend>,
    /// Whether the helper belongs to a user session that can capture audio.
    #[cfg(feature = "audio")]
    pub audio_available: bool,
}

impl Default for HostConfig {
    fn default() -> Self {
        Self {
            id: None,
            password: None,
            one_time: false,
            approval: Approval::Prompt,
            approval_mode_managed: false,
            pattern: false,
            resources: None,
            windows_sessions: None,
            policy: crate::HostPolicy::default(),
            security_overrides: Default::default(),
            clipboard: None,
            assistance: Default::default(),
            #[cfg(all(feature = "workspace", target_os = "windows"))]
            workspace_provider: None,
            #[cfg(feature = "agent")]
            agent: crate::AgentPolicy::default(),
            #[cfg(feature = "agent")]
            agent_control: false,
            #[cfg(feature = "agent")]
            agent_backend: None,
        }
    }
}

/// Binds local approval and desktop resources to one Windows login.
#[async_trait(?Send)]
pub trait WindowsSessionProvider {
    /// Whether the attached desktops can start independent display captures.
    fn supports_multiple_displays(&self) -> bool {
        false
    }

    /// Whether the provider starts desktop helpers with relative input support.
    fn supports_relative_mouse(&self) -> bool {
        false
    }

    /// Formats the console helper has successfully probed, when it is ready.
    fn encoder_codecs(&self) -> Option<Vec<kd_codec::CodecKind>> {
        None
    }

    /// Enumerates Windows console and RDP sessions.
    fn candidates(&self) -> kd_session::Result<Vec<WindowsSessionCandidate>>;
    /// Shows a local approval request in this exact login.
    async fn confirm(&self, candidate: &WindowsSessionCandidate, request: ApprovalRequest) -> bool;
    /// Prepares the selected login's resources for one remote connection.
    async fn resources(
        &self,
        candidate: &WindowsSessionCandidate,
        session_id: &str,
        events: broadcast::Sender<HostEvent>,
    ) -> kd_session::Result<WindowsDesktop>;
}

/// Host lifecycle and authorization events. Handle broadcast lag explicitly.
#[derive(Clone, Debug)]
pub enum HostEvent {
    /// Host preferences or their authoritative server policy changed.
    SecurityChanged(crate::HostSecuritySettings),
    /// An authenticated controller awaits a local authorization decision.
    ConnectionRequest(ApprovalRequest),
    /// A connection request was answered, timed out, or withdrawn.
    ConnectionRequestClosed {
        /// The identifier from the original request.
        request_id: u64,
    },
    /// An incoming session's role-switch request or outcome.
    ControlSwitch(crate::SwitchEvent),
    /// Capture and input are starting for an authorized session.
    SessionStarted {
        /// Server session ID, or a local ID for an offline connection.
        session_id: String,
        /// Proven controller identity.
        peer: PeerInfo,
        /// Selected transport path.
        path: SessionPath,
        /// Encrypted application bytes sent so far by the host.
        bytes_sent: u64,
        /// Encrypted application bytes received so far by the host.
        bytes_received: u64,
        /// Permissions actually granted after authentication.
        permissions: Vec<Permission>,
        /// Controller operating system from its encrypted Hello.
        controller_platform: crate::Platform,
        /// The local approval actually used for this session.
        approval: crate::SessionApproval,
    },
    /// Live path changes and cumulative byte totals for an incoming session.
    SessionTraffic {
        /// Session carrying the traffic.
        session_id: String,
        /// Current selected transport path.
        path: SessionPath,
        /// Encrypted application bytes sent by the host.
        bytes_sent: u64,
        /// Encrypted application bytes received by the host.
        bytes_received: u64,
    },
    /// Capture stopped and input was released.
    SessionEnded {
        /// Session that finished.
        session_id: String,
        /// Controller device ID.
        peer_id: String,
        /// Authenticated close or disconnect diagnostic for existing SDK consumers.
        reason: String,
        /// Stable machine-readable reason for the host panel.
        reason_code: &'static str,
        /// Display name of the controller that disconnected this one, if one did.
        disconnected_by: Option<String>,
    },
    /// An incoming attempt was refused without opening a session.
    Rejected(HostRejection),
    /// Text received over an authorized Chat channel.
    Chat {
        /// Session carrying the message.
        session_id: String,
        /// Peer text.
        text: String,
    },
    /// A voice call on a hosted session changed phase or microphone state.
    #[cfg(feature = "audio")]
    Voice {
        /// Authenticated session carrying the call.
        session_id: String,
        /// Current voice state.
        state: crate::VoiceState,
    },
    /// Local camera consent or viewing status for an incoming session.
    #[cfg(feature = "screen")]
    Camera {
        /// Authenticated controller session.
        session_id: String,
        /// Current per-open camera state.
        state: crate::CameraState,
    },
    /// A throttled authorized controller activity burst.
    Activity {
        /// Incoming session carrying the activity.
        session_id: String,
        /// Feature being used by the controller.
        kind: crate::ActivityKind,
        /// Local observation time.
        at: std::time::SystemTime,
    },
    /// An incoming session's whiteboard state changed.
    Annotation {
        /// Incoming session whose whiteboard state changed.
        session_id: String,
        /// Current annotation state for this controller.
        status: crate::AnnotationStatus,
    },
    /// A session changed a window's placement or restored it.
    WorkspaceAdjusted {
        /// Logical session responsible for the change.
        session_id: String,
        /// Window that will be restored when the session releases it.
        window: Option<WorkspaceAdjustment>,
    },
    /// An experimental remote virtual display was created or removed.
    VirtualDisplay {
        /// Incoming session that owns the display.
        session_id: String,
        /// The active display, or None once it was removed.
        display: Option<crate::RemoteVirtualDisplay>,
    },
    /// The window match shown on the local host panel changed.
    MatchWindow {
        /// Incoming session that owns the match.
        session_id: String,
        /// The active display, if any.
        display: Option<crate::MatchedDisplay>,
    },
    /// The app view shown on the local host panel changed.
    AppView {
        /// Incoming session that owns the application display.
        session_id: String,
        /// Active application display and size, if any.
        display: Option<crate::AppViewDisplay>,
    },
    /// A newly generated one-time password; never included in logs automatically.
    OneTimePassword(String),
    /// A connection attempt or control operation failed.
    Error(String),
    /// Server control is reconnecting.
    Offline,
    /// Server registration has been restored.
    Online,
}

/// Window information for the host's local session panel.
#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
pub struct WorkspaceAdjustment {
    /// Session-scoped window ID.
    pub window_id: u64,
    /// Current window title, when available.
    pub title: String,
    /// Application display name.
    pub app_name: String,
    /// The window is currently on an experimental virtual display.
    #[serde(default)]
    pub virtual_display: bool,
}

/// Local observation of a refused incoming attempt.
#[derive(Clone, Debug)]
pub struct HostRejection {
    /// Coarse refusal category without credentials or authentication diagnostics.
    pub reason: HostRejectionReason,
    /// Trusted source, when available.
    pub source: Option<IpAddr>,
    /// Time when the host refused the attempt.
    pub at: SystemTime,
}

/// Refusal categories reported to the local host panel.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum HostRejectionReason {
    /// The source was outside the local allowlist, or its address was unavailable.
    IpNotAllowed,
    /// All incoming connection slots were occupied.
    ConnectionLimit,
    /// Host confirmation was declined or a policy refused the request.
    PermissionDenied,
    /// The host did not confirm the request before the approval deadline.
    ApprovalTimeout,
    /// Authentication failed, without further details.
    AuthenticationFailed,
}

impl HostRejectionReason {
    /// Returns the stable code for this category.
    pub fn code(self) -> &'static str {
        match self {
            Self::IpNotAllowed => "ip_not_allowed",
            Self::ConnectionLimit => "connection_limit",
            Self::PermissionDenied => "permission_denied",
            Self::ApprovalTimeout => "approval_timeout",
            Self::AuthenticationFailed => "authentication_failed",
        }
    }
}

struct PendingDecision {
    reply: oneshot::Sender<Option<Vec<Permission>>>,
    permissions: Vec<Permission>,
    deadline: tokio::time::Instant,
}
type Approvals = Arc<Mutex<HashMap<u64, PendingDecision>>>;
type ActiveSessions = Arc<Mutex<HashMap<String, watch::Sender<Directive>>>>;

/// Ends an active session for the local user, or for the named controller. It cannot be
/// continued from now on, even if its connection is lost before it closes.
fn disconnect(
    resumable: &crate::resume::Registry,
    active: &ActiveSessions,
    session_id: &str,
    by: Option<String>,
) -> bool {
    let reason = kd_proto::v1::CloseReason::DisconnectedByHost;
    resumable.end(session_id, crate::resume::ending(reason, by.clone()));
    active
        .lock()
        .expect("active sessions poisoned")
        .get(session_id)
        .is_some_and(|sender| {
            sender.send_modify(|value| {
                value.terminate = Some(reason);
                value.disconnected_by = by;
            });
            true
        })
}

static NEXT_APPROVAL_REQUEST: AtomicU64 = AtomicU64::new(1);

/// Controls a running host. Drop cancels; `stop` closes sessions gracefully.
pub struct HostHandle {
    collaboration: HostCollaborationHandle,
    security: watch::Sender<crate::HostSecuritySettings>,
    effective: watch::Sender<crate::policy::EffectivePolicy>,
    force_confirmation: Arc<AtomicBool>,
    approval: watch::Sender<Approval>,
    #[cfg(feature = "agent")]
    agent: Arc<crate::agent::Registry>,
    node: Arc<Node>,
    id: Arc<OnceLock<String>>,
    server_status: watch::Receiver<HostServerStatus>,
    events: broadcast::Receiver<HostEvent>,
    approvals: Approvals,
    stopped: watch::Sender<bool>,
    event_sender: broadcast::Sender<HostEvent>,
    password_length: Arc<AtomicUsize>,
    active: ActiveSessions,
    disconnect: watch::Sender<(u64, kd_proto::v1::CloseReason)>,
    task: Mutex<Option<JoinHandle<()>>>,
    features: Arc<Mutex<HashMap<String, crate::FeatureHandle>>>,
    annotation: Option<crate::AnnotationHost>,
    switch_responder: SwitchResponder,
    switch_tickets: Arc<Tickets>,
    switch_requires_console: bool,
    limits: Vec<Permission>,
}

/// Server registration state for a host or controller.
#[derive(Clone, Debug)]
pub enum HostServerStatus {
    /// No server connection is configured for this host.
    Offline,
    /// An attempt is in progress or waiting for its retry deadline.
    Connecting {
        /// Next attempt, absent while an attempt is in progress.
        retry_at: Option<tokio::time::Instant>,
    },
    /// The node is registered.
    Online,
    /// Automatic registration has stopped.
    Error {
        /// Stable application error code.
        code: &'static str,
        /// Diagnostic explaining the failure.
        message: String,
    },
}

impl HostServerStatus {
    /// The next scheduled attempt as UTC epoch milliseconds for an application bridge.
    pub fn retry_at_ms(&self) -> Option<i64> {
        let Self::Connecting {
            retry_at: Some(when),
        } = self
        else {
            return None;
        };
        let delay = when.saturating_duration_since(tokio::time::Instant::now());
        let at = std::time::SystemTime::now().checked_add(delay)?;
        i64::try_from(at.duration_since(std::time::UNIX_EPOCH).ok()?.as_millis()).ok()
    }
}

impl From<ControlStatus> for HostServerStatus {
    fn from(status: ControlStatus) -> Self {
        match status {
            ControlStatus::Connected(_) => Self::Online,
            ControlStatus::Connecting { retry_at } => Self::Connecting { retry_at },
            ControlStatus::Error(error) => Self::Error {
                code: error.permanent_code().unwrap_or("network"),
                message: error.to_string(),
            },
        }
    }
}

impl HostHandle {
    /// Lists collaboration rooms and controls their local handoff.
    pub fn collaboration(&self) -> HostCollaborationHandle {
        self.collaboration.clone()
    }

    /// Role-switch consent and viewer routing for a desktop that owns this host.
    pub fn switch_responder(&self) -> SwitchResponder {
        self.switch_responder.clone()
    }

    /// Authorization for an explicit local request to reverse an outgoing session.
    pub fn switch_issuer(&self) -> LocalSwitchIssuer {
        LocalSwitchIssuer {
            node: self.node.clone(),
            tickets: self.switch_tickets.clone(),
            approval: self.approval.clone(),
            effective: self.effective.clone(),
            stopped: self.stopped.subscribe(),
            console: self
                .switch_requires_console
                .then(|| self.switch_responder.clone()),
        }
    }

    /// Current host preferences including authoritative policy metadata.
    pub fn host_security(&self) -> crate::HostSecuritySettings {
        self.security.borrow().with_policy(&self.effective.borrow())
    }

    /// Returns the current service policy for a locally requested second screen.
    pub fn second_screen_policy_status(&self) -> crate::second_screen::Status {
        use crate::second_screen::Status;
        if !self.effective.borrow().second_screen {
            Status::PolicyDenied
        } else if !self.security.borrow().allow_remote_virtual_displays {
            Status::DisabledInSettings
        } else {
            Status::Success
        }
    }
    /// Validates, persists and applies editable host preferences.
    pub fn set_host_security(&self, mut settings: crate::HostSecuritySettings) -> Result<()> {
        self.node.require_settings_unlocked()?;
        settings.validate()?;
        let current = self.security.borrow().clone();
        {
            let policy = self.effective.borrow();
            current.with_policy(&policy).check_managed(&settings)?;
            if !policy.fraud_warnings {
                settings.fraud_warnings = current.fraud_warnings;
            }
        }
        settings.managed = current.managed;
        settings.server_idle_disconnect_minutes = 0;
        let mut stored = settings.clone();
        self.node.state.update_and_publish(
            |state| {
                macro_rules! preserve {
                    ($field:ident, $name:literal) => {
                        if stored.managed.contains($name) {
                            stored.$field = state.host_security.$field.to_owned();
                        }
                    };
                }
                preserve!(idle_disconnect_minutes, "idleDisconnectMinutes");
                preserve!(ip_allowlist, "ipAllowlist");
                preserve!(lock_on_session_end, "lockOnSessionEnd");
                preserve!(keep_awake, "keepAwake");
                preserve!(auto_record, "autoRecord");
                preserve!(recording_directory, "recordingDirectory");
                preserve!(workspace_virtual_display, "workspaceVirtualDisplay");
                preserve!(allow_remote_virtual_displays, "allowRemoteVirtualDisplays");
                preserve!(allow_unattended_camera, "allowUnattendedCamera");
                stored.managed.clear();
                state.host_security = stored;
            },
            || {
                self.security.send_replace(settings);
                let _ = self
                    .event_sender
                    .send(HostEvent::SecurityChanged(self.host_security()));
            },
        )
    }
    /// Whether a settings PIN exists in the hosting process.
    pub fn has_settings_pin(&self) -> bool {
        self.node.has_settings_pin()
    }
    /// Whether protected settings require PIN verification.
    pub fn settings_locked(&self) -> bool {
        self.node.settings_locked()
    }
    /// Current PIN authorization and its deadline in the hosting process.
    pub fn settings_lock_state(&self) -> crate::SettingsLockState {
        self.node.settings_lock_state()
    }
    /// Verifies the local settings PIN.
    pub fn unlock_settings(&self, pin: &str) -> Result<()> {
        self.node.unlock_settings(pin)
    }
    /// Ends temporary local authorization.
    pub fn lock_settings(&self) {
        self.node.lock_settings();
    }
    /// Sets or removes the settings PIN after local authorization.
    pub fn set_settings_pin(&self, pin: Option<&str>) -> Result<()> {
        self.node.set_settings_pin(pin)
    }
    /// Checks local authorization for protected application operations.
    pub fn require_settings_unlocked(&self) -> Result<()> {
        self.node.require_settings_unlocked()
    }
    /// Changes this host's registration without overwriting another identity.
    pub async fn set_device_id(&self, id: &str) -> Result<String> {
        self.node.require_settings_unlocked()?;
        if self.security.borrow().managed.contains("deviceId") {
            return Err(crate::host_security::failure("managed", "deviceId"));
        }
        kd_proto::validate_device_id(id).map_err(|_| {
            crate::host_security::failure("invalid_argument", "deviceId is invalid")
        })?;
        if self.node.server.is_none() {
            return Err(crate::host_security::failure(
                "offline",
                "A server is required to register deviceId",
            ));
        }
        self.node
            .register_host(Some(id.into()))
            .await
            .map_err(|error| match error {
                Error::Rendezvous(kd_rendezvous::Error::RegistrationRejected(
                    kd_proto::v1::RegisterStatus::IdTaken,
                )) => crate::host_security::failure("id_taken", "deviceId is already registered"),
                error => error,
            })
    }
    /// Stores and publishes the device's display name without restarting the host.
    pub async fn set_device_name(&self, name: &str) -> Result<String> {
        self.node.set_device_name(name).await
    }
    /// Current device name stored in local settings.
    pub fn device_name(&self) -> String {
        self.node.name()
    }
    /// Current incoming connection preference.
    pub fn approval_mode(&self) -> ApprovalMode {
        match *self.approval.borrow() {
            Approval::Mode(mode) => mode,
            Approval::Auto => ApprovalMode::PasswordDirect,
            Approval::Prompt | Approval::Deny => ApprovalMode::AlwaysConfirm,
        }
    }
    /// Saves an authorized approval preference and applies it to subsequent requests.
    pub fn set_approval_mode(&self, mode: ApprovalMode) -> Result<()> {
        if self.security.borrow().managed.contains("approvalMode")
            || self.effective.borrow().require_approval
        {
            return if self.approval_mode() == mode {
                Ok(())
            } else {
                Err(crate::host_security::failure("managed", "approvalMode"))
            };
        }
        self.node.set_approval_mode(mode)?;
        if !matches!(*self.approval.borrow(), Approval::Deny) {
            self.approval.send_replace(Approval::Mode(mode));
            self.node
                .policy
                .lock()
                .expect("auth policy poisoned")
                .allow_passwordless_approval = true;
        }
        Ok(())
    }
    /// Narrows this host to human approval, including after an unattended password is cleared.
    pub fn require_confirmation(&self) {
        self.force_confirmation.store(true, Ordering::Release);
    }
    /// Stops only when no authenticated or authenticating session exists.
    pub async fn stop_if_idle(&mut self) -> Result<()> {
        self.shutdown_if_idle().await
    }
    /// Shared command-handle variant of `stop_if_idle`.
    pub async fn shutdown_if_idle(&self) -> Result<()> {
        {
            let active = self.active.lock().expect("active sessions poisoned");
            if !active.is_empty() {
                return Err(Error::Configuration(
                    "end active sessions before installing an update".into(),
                ));
            }
            self.stopped.send_replace(true);
        }
        self.shutdown().await
    }
    /// Subscribes without borrowing the command handle while awaiting events.
    pub fn subscribe(&self) -> broadcast::Receiver<HostEvent> {
        self.event_sender.subscribe()
    }
    /// Current allowed subset for a pending approval; None means it has expired.
    pub fn approval_permissions(&self, id: u64) -> Option<Vec<Permission>> {
        self.approvals
            .lock()
            .expect("approval registry poisoned")
            .get(&id)
            .filter(|pending| pending.deadline > tokio::time::Instant::now())
            .map(|pending| pending.permissions.clone())
    }
    /// Current feature controls for one authenticated incoming session.
    pub fn features(&self, session_id: &str) -> Option<crate::FeatureHandle> {
        self.features
            .lock()
            .expect("host features poisoned")
            .get(session_id)
            .cloned()
    }
    /// Subscribes to persistent agent indicators, pauses and per-action consent.
    #[cfg(feature = "agent")]
    pub fn agent_events(&self) -> broadcast::Receiver<crate::AgentEvent> {
        self.agent.events.subscribe()
    }
    /// Resolves one local agent confirmation. This is never exposed remotely.
    #[cfg(feature = "agent")]
    pub fn confirm_agent_action(&self, id: u64, allow: bool) -> bool {
        self.agent.confirm(id, allow)
    }
    /// Changes local agent opt-in within the configured ceiling; disabling closes agent sessions.
    #[cfg(feature = "agent")]
    pub fn set_agent_enabled(&self, enabled: bool) -> Result<()> {
        self.node.require_settings_unlocked()?;
        if enabled && !self.limits.contains(&Permission::Agent) {
            return Err(kd_session::Error::PermissionDenied.into());
        }
        self.agent.enabled.store(enabled, Ordering::Release);
        if !enabled {
            self.agent
                .retired
                .send_modify(|generation| *generation = generation.wrapping_add(1));
        }
        Ok(())
    }
    /// Registered ID, or None for offline hosting.
    pub fn id(&self) -> Option<&str> {
        self.id.get().map(String::as_str)
    }
    /// Watches registration, reconnect deadlines and errors.
    pub fn server_status(&self) -> watch::Receiver<HostServerStatus> {
        self.server_status.clone()
    }
    /// Advertises only identity hints on the LAN, or withdraws the advertisement.
    #[cfg(feature = "assist")]
    pub fn set_lan_discovery(&self, enabled: bool) -> Result<()> {
        self.node.update_lan_advertisement(Some(enabled))
    }

    /// Sets the LAN advertisement without waiting for socket setup on the session thread.
    #[cfg(feature = "assist")]
    pub async fn set_lan_discovery_async(&self, enabled: bool) -> Result<()> {
        let node = self.node.clone();
        tokio::task::spawn_blocking(move || node.update_lan_advertisement(Some(enabled)))
            .await
            .map_err(std::io::Error::other)?
    }
    /// Next host event; a lag error means the application must refresh its state.
    pub async fn next_event(
        &mut self,
    ) -> std::result::Result<HostEvent, broadcast::error::RecvError> {
        self.events.recv().await
    }
    /// Resolves a pending request. Stale requests return false.
    pub fn approve(&self, request_id: u64, allow: bool) -> bool {
        self.approve_permissions(
            request_id,
            allow.then(|| self.approval_permissions(request_id).unwrap_or_default()),
        )
    }
    /// Resolves an approval with an explicit grant subset, or refuses it with None.
    pub fn approve_permissions(&self, request_id: u64, grants: Option<Vec<Permission>>) -> bool {
        let mut approvals = self.approvals.lock().expect("approval registry poisoned");
        let Some(pending) = approvals.get(&request_id) else {
            return false;
        };
        if pending.deadline <= tokio::time::Instant::now() {
            approvals.remove(&request_id);
            return false;
        }
        let grants = grants.map(|grants| {
            grants
                .into_iter()
                .filter(|grant| pending.permissions.contains(grant))
                .collect()
        });
        approvals
            .remove(&request_id)
            .is_some_and(|pending| pending.reply.send(grants).is_ok())
    }
    /// Returns whether a fixed verifier is installed in authoritative core state.
    pub fn has_fixed_password(&self) -> bool {
        self.node
            .policy
            .lock()
            .expect("auth policy poisoned")
            .fixed_password
            .is_some()
    }
    /// Replaces the one-time verifier without interrupting active sessions.
    pub fn refresh_one_time_password(&self) -> Result<String> {
        self.node.resumable.revoke_all();
        refresh_password(
            &self.node,
            &self.event_sender,
            self.password_length.load(Ordering::Relaxed),
        )
    }
    /// Sets the OTP length (6 through 32) and immediately rotates the verifier.
    pub fn set_one_time_password_length(&self, length: usize) -> Result<String> {
        let password = refresh_password(&self.node, &self.event_sender, length)?;
        self.password_length.store(length, Ordering::Relaxed);
        Ok(password)
    }
    /// Disconnects only the specified real host session. False means it is no longer active.
    pub fn disconnect_session(&self, session_id: &str) -> bool {
        disconnect(&self.node.resumable, &self.active, session_id, None)
    }

    /// Queues removal of the virtual display owned by this incoming session.
    pub fn remove_virtual_display(&self, session_id: &str, display_id: u64) -> bool {
        let active = self.active.lock().expect("active sessions poisoned");
        if let Some(session) = active.get(session_id) {
            session.send_modify(|directive| directive.remove_virtual_display = Some(display_id));
            true
        } else {
            false
        }
    }

    /// Queues restoration of the desktop for the incoming session's window match.
    pub fn end_match_window(&self, session_id: &str) -> bool {
        let active = self.active.lock().expect("active sessions poisoned");
        if let Some(session) = active.get(session_id) {
            session.send_modify(|directive| {
                directive.end_match_window = directive.end_match_window.wrapping_add(1)
            });
            true
        } else {
            false
        }
    }

    /// Queues restoration of the windows for an incoming session's remote application.
    pub fn end_app_view(&self, session_id: &str) -> bool {
        self.active
            .lock()
            .expect("active sessions poisoned")
            .get(session_id)
            .is_some_and(|session| {
                session.send_modify(|directive| {
                    directive.end_app_view = directive.end_app_view.wrapping_add(1)
                });
                true
            })
    }
    /// Closes current sessions while continuing to accept new invitations.
    pub fn disconnect_all(&self) {
        self.disconnect_all_with_reason(kd_proto::v1::CloseReason::DisconnectedByHost);
    }
    /// Ends incoming sessions for an explicit local lifecycle or policy reason.
    pub fn disconnect_all_with_reason(&self, reason: kd_proto::v1::CloseReason) {
        self.node.resumable.end_all(reason);
        self.disconnect.send_modify(|(generation, current)| {
            *generation = generation.wrapping_add(1);
            *current = reason;
        });
    }
    /// Installs or clears the persisted fixed password, preserving rolling quotas.
    pub fn set_password(&self, password: Option<String>) -> Result<()> {
        self.node.set_password(password)
    }
    /// Sends text to one currently authorized host session.
    pub async fn send_chat(&self, session_id: &str, text: impl Into<String>) -> Result<()> {
        let handle = self
            .features
            .lock()
            .expect("host features poisoned")
            .get(session_id)
            .cloned()
            .ok_or(Error::Closed)?;
        Ok(handle.send_chat(text).await?)
    }
    /// Accesses live group chat across hosted desktops.
    pub fn group_chat(&self) -> crate::HostGroupChat {
        self.collaboration.group_chat()
    }
    /// Replaces one active session's local grants, bounded by host policy and the original request.
    pub fn set_session_permissions(
        &self,
        session_id: &str,
        #[allow(unused_mut)] mut permissions: Vec<Permission>,
    ) -> Result<()> {
        #[cfg(feature = "screen")]
        let keep_camera = {
            let keep = permissions.contains(&Permission::Camera);
            permissions.retain(|permission| *permission != Permission::Camera);
            keep
        };
        if permissions.iter().any(|p| !self.limits.contains(p)) {
            return Err(kd_session::Error::PermissionDenied.into());
        }
        let sessions = self.active.lock().expect("active sessions poisoned");
        let sender = sessions.get(session_id).ok_or(Error::Closed)?;
        if sender
            .borrow()
            .ceiling
            .as_ref()
            .is_none_or(|ceiling| permissions.iter().any(|p| !ceiling.contains(p)))
        {
            return Err(kd_session::Error::PermissionDenied.into());
        }
        #[cfg(feature = "screen")]
        {
            let features = self.features(session_id);
            if keep_camera
                && features
                    .as_ref()
                    .is_none_or(|features| !features.permissions().contains(&Permission::Camera))
            {
                return Err(kd_session::Error::PermissionDenied.into());
            }
            if !keep_camera && let Some(camera) = features.and_then(|features| features.camera()) {
                camera.revoke();
            }
        }
        sender.send_modify(|directive| directive.permissions = Some(permissions));
        Ok(())
    }
    /// Latest whiteboard state for an incoming session.
    pub fn annotation_status(&self, session_id: &str) -> Option<crate::AnnotationStatus> {
        self.features(session_id)?
            .host_annotation()
            .map(|state| *state.borrow())
    }
    /// Clears the host whiteboard for every controller.
    pub fn clear_annotations(&self) -> Result<()> {
        Ok(self
            .annotation
            .as_ref()
            .ok_or(kd_session::Error::Unsupported("desktop annotations"))?
            .clear()?)
    }
    /// Clears the host whiteboard and closes annotation for current sessions.
    pub fn close_annotations(&self) -> Result<()> {
        Ok(self
            .annotation
            .as_ref()
            .ok_or(kd_session::Error::Unsupported("desktop annotations"))?
            .close()?)
    }
    /// Latest per-session permissions, including server restrictions.
    pub fn session_permissions(&self, session_id: &str) -> Result<Vec<Permission>> {
        self.features
            .lock()
            .expect("host features poisoned")
            .get(session_id)
            .map(|features| features.permissions())
            .ok_or(Error::Closed)
    }
    /// Stops accepting invitations and awaits encrypted Close and platform cleanup.
    pub async fn stop(&mut self) -> Result<()> {
        self.shutdown().await
    }
    /// Stops hosting through a shared command handle and awaits resource cleanup.
    pub async fn shutdown(&self) -> Result<()> {
        self.switch_responder.set_available(false);
        self.switch_tickets.clear();
        #[cfg(feature = "assist")]
        self.node
            .lan
            .lock()
            .expect("discovery poisoned")
            .advertisement
            .take();
        self.stopped.send_replace(true);
        let task = self.task.lock().expect("host task poisoned").take();
        if let Some(task) = task {
            task.await
                .map_err(|error| Error::Connection(error.to_string()))?;
        }
        Ok(())
    }
}
impl Drop for HostHandle {
    fn drop(&mut self) {
        #[cfg(feature = "assist")]
        self.node
            .lan
            .lock()
            .expect("discovery poisoned")
            .advertisement
            .take();
        self.switch_responder.set_available(false);
        self.switch_tickets.clear();
        self.stopped.send_replace(true);
        if let Some(task) = self.task.get_mut().expect("host task poisoned").take() {
            task.abort();
        }
    }
}

struct Hosting {
    active: Arc<AtomicBool>,
    resumable: Arc<crate::resume::Registry>,
}
impl Drop for Hosting {
    fn drop(&mut self) {
        self.resumable
            .end_all(kd_proto::v1::CloseReason::HostShutdown);
        self.active.store(false, Ordering::SeqCst);
    }
}

impl Node {
    /// Registers and serves invitations on the current LocalSet and owner thread.
    pub async fn host(self: &Arc<Self>, config: HostConfig) -> Result<HostHandle> {
        Ok(self.start_host(config, true, 12).await?.0)
    }

    /// Starts a host and returns its initial OTP, when enabled.
    /// Passing `use_server = false` serves direct connections only.
    pub async fn start_host(
        self: &Arc<Self>,
        config: HostConfig,
        use_server: bool,
        otp_length: usize,
    ) -> Result<(HostHandle, Option<String>)> {
        self.start_host_using(
            config,
            use_server,
            false,
            otp_length,
            None,
            Default::default(),
        )
        .await
    }

    /// Falls back to direct hosting on a registration failure and retries in place.
    pub async fn start_host_retrying(
        self: &Arc<Self>,
        config: HostConfig,
        otp_length: usize,
    ) -> Result<(HostHandle, Option<String>)> {
        self.start_host_using(config, true, true, otp_length, None, Default::default())
            .await
    }

    /// Hosts an installed service while its console helper comes and goes.
    pub async fn start_service_host(
        self: &Arc<Self>,
        config: HostConfig,
        desktop: ServiceDesktop,
        otp_length: usize,
    ) -> Result<HostHandle> {
        Ok(self
            .start_host_using(
                config,
                true,
                true,
                otp_length,
                Some(desktop),
                Default::default(),
            )
            .await?
            .0)
    }

    /// Starts a host using caller-provided virtual displays or physical screen selection.
    pub async fn host_with_second_screen(
        self: &Arc<Self>,
        config: HostConfig,
        second_screen: crate::second_screen::HostOptions,
    ) -> Result<HostHandle> {
        Ok(self
            .start_host_using(config, true, false, 12, None, second_screen)
            .await?
            .0)
    }

    async fn start_host_using(
        self: &Arc<Self>,
        mut config: HostConfig,
        use_server: bool,
        retry_server: bool,
        otp_length: usize,
        desktop: Option<ServiceDesktop>,
        second_screen: crate::second_screen::HostOptions,
    ) -> Result<(HostHandle, Option<String>)> {
        let started = std::time::Instant::now();
        if config.policy.idle_disconnect_minutes > 1440 {
            return Err(crate::host_security::failure(
                "invalid_argument",
                "idleDisconnectMinutes must be 0 through 1440",
            ));
        }
        #[cfg(feature = "screen")]
        if !config.pattern
            && desktop.is_none()
            && config.resources.is_none()
            && config.assistance.availability.is_none()
            && config.assistance.camera.is_none()
            && crate::NativeCamera::supported()
        {
            config.assistance.camera = Some(Arc::new(crate::NativeCamera));
        }
        let camera_ms = started.elapsed().as_millis() as u64;
        #[cfg(feature = "agent")]
        if config.agent.enabled || config.agent_control {
            if !config.policy.permissions.contains(&Permission::Agent) {
                config.policy.permissions.push(Permission::Agent);
            }
        } else {
            config
                .policy
                .permissions
                .retain(|p| *p != Permission::Agent);
        }
        if self.hosting.swap(true, Ordering::SeqCst) {
            return Err(Error::AlreadyHosting);
        }
        let hosting = Hosting {
            active: self.hosting.clone(),
            resumable: self.resumable.clone(),
        };
        #[cfg(feature = "screen")]
        kd_codec::start_probes();
        let workspace_started = std::time::Instant::now();
        #[cfg(all(feature = "workspace", any(target_os = "macos", target_os = "windows")))]
        let workspace =
            if !config.pattern && config.resources.is_none() && config.windows_sessions.is_none() {
                crate::workspace::Registry::open_local(self.data_dir()).await
            } else {
                None
            };
        let workspace_ms = workspace_started.elapsed().as_millis() as u64;
        if let Some(id) = &config.id {
            kd_proto::validate_device_id(id)
                .map_err(|error| Error::Configuration(error.to_string()))?;
        }
        if let Some(password) = config.password.take() {
            let node = self.clone();
            tokio::task::spawn_blocking(move || node.set_password(Some(password)))
                .await
                .map_err(std::io::Error::other)??;
        }
        #[cfg(all(windows, feature = "screen"))]
        tokio::task::spawn_blocking(|| {
            use kd_session::runtime::{EncoderFactory, RegistryEncoderFactory};
            RegistryEncoderFactory.available();
        })
        .await
        .map_err(|_| kd_session::Error::Closed)?;
        #[cfg(all(windows, feature = "screen", feature = "input"))]
        if !config.pattern && (config.resources.is_none() || config.windows_sessions.is_some()) {
            let _ = tokio::task::spawn_blocking(kd_capture::windows::virtual_display::probe).await;
        }
        tracing::info!(
            stage = "host_local",
            camera_ms,
            workspace_ms,
            elapsed_ms = started.elapsed().as_millis() as u64,
            "local host prepared"
        );
        let id = Arc::new(OnceLock::new());
        let mut registration = None;
        let mut retry = None;
        let mut initial_policy = crate::policy::EffectivePolicy::local(&config.policy);
        if use_server && self.server.is_some() {
            match HostRegistration::connect(self, config.id.clone(), &config.policy, false).await {
                Ok(connected) => {
                    let _ = id.set(connected.id.clone());
                    initial_policy = connected.policy.clone();
                    registration = Some(connected);
                }
                Err(error) if retry_server => {
                    tracing::debug!(%error, "server registration unavailable, serving locally");
                    retry = Some((config.id.clone(), error));
                }
                Err(error) => return Err(error),
            }
        }
        let status = if registration.is_some() {
            HostServerStatus::Online
        } else if retry.is_some() {
            HostServerStatus::Connecting { retry_at: None }
        } else {
            HostServerStatus::Offline
        };
        let (status, server_status) = watch::channel(status);
        let mut security = self
            .state
            .lock()
            .expect("state poisoned")
            .settings
            .host_security
            .clone();
        config.security_overrides.apply(&mut security);
        if config.id.is_some() {
            security.managed.insert("deviceId".into());
        }
        if config.approval_mode_managed {
            security.managed.insert("approvalMode".into());
        }
        security.validate()?;
        let security = watch::channel(security).0;
        let (events, received) = broadcast::channel(64);
        {
            let mut policy = self.policy.lock().expect("auth policy poisoned");
            policy.require_local_approval = true;
            policy.require_all = true;
            policy.allow_passwordless_approval = matches!(config.approval, Approval::Mode(_));
            if !config.one_time {
                policy.one_time_password = None;
            }
            if config
                .policy
                .permissions
                .iter()
                .any(|permission| !crate::available_permissions().contains(permission))
            {
                return Err(kd_session::Error::Unsupported("requested host permission").into());
            }
            policy.permissions = initial_policy.permissions.clone();
            policy.allow_password_auth = initial_policy.allow_password_auth;
        }
        let password_length = Arc::new(AtomicUsize::new(otp_length));
        let initial_password = if config.one_time {
            let started = std::time::Instant::now();
            let (password, verifier) =
                tokio::task::spawn_blocking(move || generate_password(otp_length))
                    .await
                    .map_err(|error| Error::Connection(error.to_string()))??;
            let password = install_password(self, &events, password, verifier);
            tracing::info!(
                stage = "host_otp",
                elapsed_ms = started.elapsed().as_millis() as u64,
                "initial one-time password ready"
            );
            Some(password)
        } else {
            None
        };
        let (collaboration, collaboration_handle) = CollaborationHost::new();
        #[cfg(all(feature = "input", any(windows, target_os = "macos")))]
        if config.resources.is_none() && !config.pattern && config.windows_sessions.is_none() {
            collaboration.set_local_activity(0, local_input::activity());
        }
        let active = ActiveSessions::default();
        let (resumable, sessions) = (self.resumable.clone(), active.clone());
        collaboration.on_disconnect(move |id, by| disconnect(&resumable, &sessions, id, Some(by)));
        let approvals = Arc::new(Mutex::new(HashMap::new()));
        self.cast_policy.send_replace(initial_policy.clone());
        let effective = watch::channel(initial_policy).0;
        let features = Arc::new(Mutex::new(HashMap::new()));
        let limits = config.policy.permissions.clone();
        let annotation = if limits.contains(&Permission::Annotation) {
            config.assistance.annotation.take().or_else(|| {
                if config.pattern || config.resources.is_some() || config.windows_sessions.is_some()
                {
                    return None;
                }
                match crate::AnnotationHost::native() {
                    Ok(host) => Some(host),
                    Err(kd_assist::Error::Unsupported(_)) if cfg!(target_os = "linux") => {
                        Some(crate::AnnotationHost::shared_only())
                    }
                    Err(kd_assist::Error::Unsupported(_)) => None,
                    Err(error) => {
                        tracing::warn!(%error, "annotation overlay unavailable");
                        None
                    }
                }
            })
        } else {
            None
        };
        #[cfg(feature = "agent")]
        let agent = crate::agent::Registry::new();
        #[cfg(feature = "agent")]
        agent.enabled.store(config.agent.enabled, Ordering::Release);
        let force_confirmation = Arc::new(AtomicBool::new(false));
        let approval = watch::channel(config.approval).0;
        let switch_responder = SwitchResponder::default();
        let switch_tickets = Arc::new(Tickets::default());
        let switch_requires_console = config.windows_sessions.is_some();
        #[cfg(feature = "assist")]
        let keep_awake = {
            let (desired, updates) = watch::channel(false);
            tokio::spawn(crate::host_security::manage_keep_awake(
                updates,
                events.clone(),
            ));
            desired
        };
        let delegate = Rc::new(Callbacks {
            force_confirmation: force_confirmation.clone(),
            node: self.clone(),
            approval: approval.clone(),
            events: events.clone(),
            approvals: approvals.clone(),
            switch_responder: switch_responder.clone(),
            switch_tickets: switch_tickets.clone(),
            security: security.clone(),
            #[cfg(feature = "assist")]
            presence: std::cell::RefCell::new(Default::default()),
            #[cfg(feature = "assist")]
            keep_awake,
            effective: effective.clone(),
            local: config.policy,
            clipboard: config.clipboard,
            second_screen_backend: second_screen.backend,
            second_screen_physical: second_screen.physical_screen,
            #[cfg(any(feature = "audio", feature = "assist", feature = "screen"))]
            assistance: config.assistance,
            collaboration,
            default_resources: desktop.is_none() && config.resources.is_none(),
            service_desktop: desktop,
            windows_sessions: config.windows_sessions,
            #[cfg(all(feature = "workspace", any(target_os = "macos", target_os = "windows")))]
            workspace,
            #[cfg(all(feature = "workspace", target_os = "windows"))]
            workspace_provider: config.workspace_provider,
            features: features.clone(),
            annotation: annotation.clone(),
            password_length: password_length.clone(),
            active: active.clone(),
            #[cfg(feature = "agent")]
            agent: agent.clone(),
            #[cfg(feature = "agent")]
            agent_policy: config.agent,
            pattern: config.pattern,
            #[cfg(feature = "agent")]
            agent_backend: config.agent_backend,
        });
        let resources = config.resources.unwrap_or_else(|| {
            if config.pattern {
                Rc::new(pattern_resources)
            } else {
                #[cfg(all(target_os = "linux", any(feature = "screen", feature = "input")))]
                if crate::resources::uses_portal() {
                    let data_dir = self.data_dir();
                    return Rc::new(move || crate::resources::native_wayland_resources(&data_dir));
                }
                Rc::new(native_resources)
            }
        });
        let (stopped, stop) = watch::channel(false);
        let (disconnect, disconnected) =
            watch::channel((0, kd_proto::v1::CloseReason::DisconnectedByHost));
        let node = self.clone();
        let server = HostServer {
            registration,
            retry,
            id: id.clone(),
            status,
        };
        let task = tokio::task::spawn_local(async move {
            let _hosting = hosting;
            serve(node, server, delegate, resources, stop, disconnected).await;
        });
        let handle = HostHandle {
            collaboration: collaboration_handle,
            security,
            effective,
            force_confirmation,
            approval,
            #[cfg(feature = "agent")]
            agent,
            node: self.clone(),
            id,
            server_status,
            events: received,
            approvals,
            stopped,
            disconnect,
            task: Mutex::new(Some(task)),
            features,
            annotation,
            event_sender: events,
            password_length,
            active,
            limits,
            switch_responder,
            switch_tickets,
            switch_requires_console,
        };
        Ok((handle, initial_password))
    }

    /// Installs or clears the authoritative fixed verifier, including when not hosting.
    pub fn set_password(&self, password: Option<String>) -> Result<()> {
        self.require_settings_unlocked()?;
        let password = password.map(Zeroizing::new);
        let verifier = kd_session::runtime::in_runtime_operation(
            kd_session::runtime::RuntimeOperation::LocalState,
            || {
                password
                    .as_ref()
                    .map(|password| PasswordVerifier::new(password.as_bytes()))
                    .transpose()
            },
        )?;
        let set_at = verifier.as_ref().map(|_| SystemTime::now());
        let record = verifier.as_ref().map(|verifier| {
            let mut record = PasswordRecord::from_verifier(verifier);
            record.set_at = set_at;
            record
        });
        self.state.update_and_publish(
            |settings| settings.fixed_password = record,
            || {
                let mut policy = self.policy.lock().expect("auth policy poisoned");
                policy.fixed_password = verifier;
                policy.fixed_password_set_at = set_at;
                policy.limiter.password_refreshed();
                self.resumable.revoke_all();
            },
        )
    }
}

#[cfg(feature = "assist")]
#[derive(Default)]
pub(crate) struct LanAdvertisement {
    enabled: bool,
    advertisement: Option<crate::Advertisement>,
}

#[cfg(feature = "assist")]
impl Node {
    pub(crate) fn update_lan_advertisement(&self, enabled: Option<bool>) -> Result<()> {
        let mut lan = self.lan.lock().expect("discovery poisoned");
        if let Some(enabled) = enabled {
            lan.enabled = enabled;
        }
        let accepts_casts = self.cast.receiving() || self.near_cast_ready();
        lan.advertisement.take();
        if (lan.enabled || accepts_casts || self.near_kvm_ready())
            && self.proxy().is_none()
            && !self.near_uses_service()
        {
            lan.advertisement = Some(kd_assist::lan::advertise_with_status(
                &self.session_id(),
                &self.name(),
                &self.fingerprint(),
                self.local_addr()?.port(),
                crate::cast::platform_name(crate::node::platform()),
                accepts_casts,
            )?);
        }
        Ok(())
    }
}

struct Callbacks {
    collaboration: CollaborationHost,
    security: watch::Sender<crate::HostSecuritySettings>,
    #[cfg(feature = "assist")]
    presence: std::cell::RefCell<crate::host_security::SessionPresence>,
    #[cfg(feature = "assist")]
    keep_awake: watch::Sender<bool>,
    force_confirmation: Arc<AtomicBool>,
    #[cfg(feature = "agent")]
    agent: Arc<crate::agent::Registry>,
    #[cfg(feature = "agent")]
    agent_policy: crate::AgentPolicy,
    pattern: bool,
    #[cfg(feature = "agent")]
    agent_backend: Option<crate::AgentBackendFactory>,
    node: Arc<Node>,
    approval: watch::Sender<Approval>,
    events: broadcast::Sender<HostEvent>,
    approvals: Approvals,
    switch_responder: SwitchResponder,
    switch_tickets: Arc<Tickets>,
    effective: watch::Sender<crate::policy::EffectivePolicy>,
    local: crate::HostPolicy,
    clipboard: Option<Arc<dyn kd_clipboard::Clipboard>>,
    default_resources: bool,
    second_screen_backend: Option<crate::second_screen::BackendRef>,
    second_screen_physical: Option<crate::second_screen::PhysicalScreenProvider>,
    service_desktop: Option<ServiceDesktop>,
    windows_sessions: Option<Rc<dyn WindowsSessionProvider>>,
    #[cfg(all(feature = "workspace", any(target_os = "macos", target_os = "windows")))]
    workspace: Option<Arc<crate::workspace::Registry>>,
    #[cfg(all(feature = "workspace", target_os = "windows"))]
    workspace_provider: Option<Arc<dyn crate::workspace::Provider>>,
    #[cfg(any(feature = "audio", feature = "assist", feature = "screen"))]
    assistance: kd_session::runtime::FeatureOptions,
    password_length: Arc<AtomicUsize>,
    active: ActiveSessions,
    features: Arc<Mutex<HashMap<String, crate::FeatureHandle>>>,
    annotation: Option<crate::AnnotationHost>,
}

impl Callbacks {
    fn approval_for(
        &self,
        peer: &PeerInfo,
        password: Option<PasswordKind>,
        fixed_password_set_at: Option<SystemTime>,
        requires_confirmation: bool,
    ) -> (Approval, bool) {
        let policy = self.effective.borrow();
        let first_contact =
            peer.first_use && policy.fraud_warnings && self.security.borrow().fraud_warnings;
        let approval = *self.approval.borrow();
        let recent_fixed_password = first_contact
            && matches!(approval, Approval::Mode(_))
            && password == Some(PasswordKind::Fixed)
            && fixed_password_is_recent(fixed_password_set_at, SystemTime::now());
        let mode = approval_decision(
            approval,
            password,
            requires_confirmation
                || policy.require_approval
                || self.force_confirmation.load(Ordering::Acquire)
                || recent_fixed_password,
        );
        (mode, first_contact && matches!(mode, Approval::Prompt))
    }

    async fn prompt(
        &self,
        peer: &PeerInfo,
        first_contact: bool,
        permissions: Vec<Permission>,
        cast: Option<crate::cast::OfferInfo>,
    ) -> Option<Vec<Permission>> {
        let id = NEXT_APPROVAL_REQUEST.fetch_add(1, Ordering::Relaxed);
        let (reply, receive) = oneshot::channel();
        let (lifetime_signal, lifetime) = watch::channel(());
        let timeout = self
            .node
            .policy
            .lock()
            .expect("auth policy poisoned")
            .approval_timeout
            .min(std::time::Duration::from_secs(45));
        self.approvals.lock().expect("approvals poisoned").insert(
            id,
            PendingDecision {
                reply,
                permissions: permissions.clone(),
                deadline: tokio::time::Instant::now() + timeout,
            },
        );
        let _pending = PendingApproval {
            id,
            shared: self,
            _lifetime: lifetime_signal,
        };
        let _ = self
            .events
            .send(HostEvent::ConnectionRequest(ApprovalRequest {
                request_id: id,
                peer: peer.clone(),
                first_contact,
                requested_permissions: permissions,
                online_participants: self.collaboration.participants(0),
                expires_at: SystemTime::now() + timeout,
                cast,
                lifetime,
            }));
        tokio::time::timeout(timeout, receive)
            .await
            .ok()
            .and_then(|result| result.ok())
            .flatten()
    }

    fn reject(&self, reason: HostRejectionReason, source: Option<IpAddr>) {
        let _ = self.events.send(HostEvent::Rejected(HostRejection {
            reason,
            source,
            at: SystemTime::now(),
        }));
    }

    #[cfg(feature = "assist")]
    fn update_presence(&self) {
        let desired = self
            .presence
            .borrow()
            .keep_awake(self.security.borrow().keep_awake);
        self.keep_awake.send_replace(desired);
    }
}

struct Delegate {
    #[cfg(all(target_os = "linux", any(feature = "screen", feature = "input")))]
    portal_view_only: bool,
    #[cfg(feature = "agent")]
    agent_generation: u64,
    #[cfg(feature = "agent")]
    scopes: Option<Vec<String>>,
    agent_verified: bool,
    shared: Rc<Callbacks>,
    peer: PeerInfo,
    path: SessionPath,
    traffic: SessionTraffic,
    session_id: String,
    scope_permissions: Option<Vec<Permission>>,
    controller_platform: Cell<crate::Platform>,
    approval: Cell<crate::SessionApproval>,
    password: Cell<(Option<PasswordKind>, Option<SystemTime>)>,
    resumed: RefCell<Option<crate::resume::Claimed>>,
    windows: Option<Rc<WindowsConnection>>,
    service_desktop: Option<(u64, ServiceDesktopAccess)>,
    switch_claim: Cell<Option<[u8; 32]>>,
    switch_abort: watch::Sender<bool>,
    session_end: watch::Receiver<SessionEnd>,
}

struct WindowsConnection {
    shared: Rc<Callbacks>,
    provider: Rc<dyn WindowsSessionProvider>,
    peer: PeerInfo,
    session_id: String,
    force_confirmation: bool,
    password: Cell<(Option<PasswordKind>, Option<SystemTime>)>,
    approved: Rc<Cell<Option<u64>>>,
    selected_console: watch::Sender<Option<u64>>,
    #[cfg(all(windows, feature = "screen", feature = "input"))]
    virtual_console: watch::Sender<Option<u32>>,
    switch_login: Cell<Option<u64>>,
    #[cfg(feature = "assist")]
    system: std::cell::RefCell<Option<Arc<dyn kd_session::runtime::SystemBackend>>>,
}

impl WindowsConnection {
    async fn confirm(
        &self,
        candidate: &WindowsSessionCandidate,
        permissions: Vec<Permission>,
        first_contact: bool,
    ) -> bool {
        let timeout = self
            .shared
            .node
            .policy
            .lock()
            .expect("auth policy poisoned")
            .approval_timeout
            .min(std::time::Duration::from_secs(45));
        let (_lifetime, lifetime) = watch::channel(());
        let request = ApprovalRequest {
            request_id: NEXT_APPROVAL_REQUEST.fetch_add(1, Ordering::Relaxed),
            peer: self.peer.clone(),
            first_contact,
            requested_permissions: permissions,
            online_participants: self.shared.collaboration.participants(candidate.key),
            expires_at: SystemTime::now() + timeout,
            cast: None,
            lifetime,
        };
        let allow = tokio::time::timeout(timeout, self.provider.confirm(candidate, request))
            .await
            .unwrap_or(false);
        if allow {
            self.approved.set(Some(candidate.key));
        }
        allow
    }
}

#[async_trait(?Send)]
impl WindowsSessionHost for WindowsConnection {
    fn candidates(&self) -> kd_session::Result<Vec<WindowsSessionCandidate>> {
        let mut candidates = self.provider.candidates()?;
        if let Some(login) = self.switch_login.get() {
            candidates
                .retain(|candidate| candidate.key == login && windows_console_user(candidate));
        }
        Ok(candidates)
    }

    async fn activate(
        &self,
        candidate: &WindowsSessionCandidate,
        permissions: Vec<Permission>,
    ) -> std::result::Result<WindowsDesktop, WindowsSessionSelection> {
        let (password, fixed_password_set_at) = self.password.get();
        let (mode, first_contact) = self.shared.approval_for(
            &self.peer,
            password,
            fixed_password_set_at,
            self.force_confirmation,
        );
        if matches!(mode, Approval::Deny) {
            return Err(WindowsSessionSelection::Denied);
        }
        if let Some(login) = self.switch_login.get() {
            if candidate.key != login || !windows_console_user(candidate) {
                return Err(WindowsSessionSelection::Denied);
            }
        } else if matches!(mode, Approval::Prompt)
            && self.approved.get() != Some(candidate.key)
            && !self.confirm(candidate, permissions, first_contact).await
        {
            return Err(WindowsSessionSelection::Denied);
        }
        self.provider.resources(candidate, &self.session_id, self.shared.events.clone()).await.map_err(|error| {
            tracing::debug!(%error, session = candidate.id, "Windows desktop could not be attached");
            WindowsSessionSelection::Unavailable
        })
    }

    fn current_desktop(&self, candidate: Option<&WindowsSessionCandidate>) {
        #[cfg(all(windows, feature = "screen", feature = "input"))]
        self.virtual_console.send_if_modified(|current| {
            let console = candidate
                .filter(|candidate| windows_console_user(candidate))
                .map(|candidate| candidate.id);
            let changed = *current != console;
            *current = console;
            changed
        });
        let login = candidate
            .filter(|candidate| windows_console_user(candidate))
            .map(|candidate| candidate.key);
        self.selected_console.send_if_modified(|previous| {
            let changed = *previous != login;
            *previous = login;
            changed
        });
    }

    #[cfg(feature = "assist")]
    fn current_system(&self, system: Option<Arc<dyn kd_session::runtime::SystemBackend>>) {
        self.system.replace(system);
    }
}

struct PendingApproval<'a> {
    id: u64,
    shared: &'a Callbacks,
    _lifetime: watch::Sender<()>,
}
impl Drop for PendingApproval<'_> {
    fn drop(&mut self) {
        self.shared
            .approvals
            .lock()
            .expect("approvals poisoned")
            .remove(&self.id);
        let _ = self.shared.events.send(HostEvent::ConnectionRequestClosed {
            request_id: self.id,
        });
    }
}

fn fixed_password_is_recent(set_at: Option<SystemTime>, now: SystemTime) -> bool {
    let day = Duration::from_secs(24 * 60 * 60);
    set_at.is_some_and(|at| now.duration_since(at).unwrap_or_default() < day)
}

fn approval_decision(
    approval: Approval,
    password: Option<PasswordKind>,
    requires_confirmation: bool,
) -> Approval {
    match approval {
        Approval::Deny => Approval::Deny,
        _ if requires_confirmation => Approval::Prompt,
        Approval::Mode(ApprovalMode::FixedPasswordDirect)
            if password == Some(PasswordKind::Fixed) =>
        {
            Approval::Auto
        }
        Approval::Mode(ApprovalMode::PasswordDirect) if password.is_some() => Approval::Auto,
        Approval::Mode(_) => Approval::Prompt,
        approval => approval,
    }
}

impl Delegate {
    fn service_desktop_changed(&self) -> bool {
        self.shared
            .service_desktop
            .as_ref()
            .is_some_and(|desktop| Some((desktop.state)()) != self.service_desktop)
    }

    #[cfg(feature = "assist")]
    fn elevation_resume(&self) -> Option<&kd_session::runtime::ElevationResume> {
        if self.agent_verified
            || self.scope_permissions.is_some()
            || matches!(*self.shared.approval.borrow(), Approval::Deny)
        {
            return None;
        }
        match self.shared.assistance.elevation.as_ref()? {
            kd_session::runtime::HostElevation::Administrator(resume) => resume.as_deref(),
            _ => None,
        }
    }

    fn approval_for(&self, request: &kd_session::runtime::ApprovalRequest) -> (Approval, bool) {
        self.shared.approval_for(
            &self.peer,
            request.password_kind,
            request.fixed_password_set_at,
            self.scope_permissions.is_some() && !self.agent_verified,
        )
    }

    fn rest_on_password(&self, password: (Option<PasswordKind>, Option<SystemTime>)) {
        self.password.set(password);
        if let Some(windows) = &self.windows {
            windows.password.set(password);
        }
    }

    /// Whether port forwarding is all that is asked for, and is not allowed here. There
    /// is nothing to confirm then. Other sessions still open without what is not allowed.
    fn forwarding_refused(&self, request: &kd_session::runtime::ApprovalRequest) -> bool {
        request.requested_permissions == [Permission::Tunnel]
            && !self
                .shared
                .effective
                .borrow()
                .permissions
                .contains(&Permission::Tunnel)
    }

    fn desktop_refusal(
        &self,
        approval: Approval,
        password: Option<PasswordKind>,
    ) -> Option<DesktopUnavailable> {
        let state = (self.shared.service_desktop.as_ref()?.state)();
        match state.1 {
            ServiceDesktopAccess::Unavailable(reason) => Some(reason),
            ServiceDesktopAccess::Locked
                if !matches!(approval, Approval::Auto) || password != Some(PasswordKind::Fixed) =>
            {
                Some(DesktopUnavailable::ConfirmationUnavailable)
            }
            _ if Some(state) != self.service_desktop => Some(DesktopUnavailable::HelperPending),
            _ => None,
        }
    }
}

#[async_trait(?Send)]
impl HostDelegate for Delegate {
    fn requires_confirmation(&self, request: &kd_session::runtime::ApprovalRequest) -> bool {
        #[cfg(feature = "assist")]
        if request.requested_permissions.contains(&Permission::Input)
            && self
                .elevation_resume()
                .is_some_and(|resume| resume.allows(self.peer.public_key))
        {
            return false;
        }
        let approval = self.approval_for(request).0;
        matches!(approval, Approval::Prompt)
            && !self.forwarding_refused(request)
            && self
                .desktop_refusal(approval, request.password_kind)
                .is_none()
    }

    async fn resume(
        &self,
        lost: &[u8],
        requested: &[Permission],
    ) -> kd_session::Result<Resumption> {
        use crate::resume::Claim;
        use kd_proto::v1::CloseReason;
        if self.agent_verified || self.scope_permissions.is_some() {
            return Ok(Resumption::Unavailable(CloseReason::Unspecified));
        }
        let registry = &self.shared.node.resumable;
        let claim = match registry.claim(self.peer.public_key, lost).await? {
            Claim::Held(claim) => claim,
            Claim::Unavailable(reason) => return Ok(Resumption::Unavailable(reason)),
            Claim::Refused(end) => return Ok(Resumption::Refused(end)),
        };
        // A lock screen does not end a running session, so it does not keep one from continuing.
        let desktop = self
            .shared
            .service_desktop
            .as_ref()
            .map(|desktop| (desktop.state)());
        if let Some((_, ServiceDesktopAccess::Unavailable(reason))) = desktop {
            return Err(kd_session::Error::DesktopUnavailable(reason));
        }
        if desktop != self.service_desktop {
            return Err(kd_session::Error::DesktopUnavailable(
                DesktopUnavailable::HelperPending,
            ));
        }
        let held = claim.authorization();
        let (kind, set_at) = held.password;
        let still_allowed = match self.shared.approval_for(&self.peer, kind, set_at, false).0 {
            Approval::Auto => true,
            Approval::Prompt => {
                held.approval == crate::SessionApproval::User
                    && held.desktop == desktop.map(|(epoch, _)| epoch)
            }
            Approval::Deny | Approval::Mode(_) => false,
        };
        let allowed = self.shared.effective.borrow().permissions.clone();
        // Someone asking for more than before has to be authorized for it.
        let extended = lost.is_empty()
            && requested.iter().any(|permission| {
                allowed.contains(permission) && !held.permissions.contains(permission)
            });
        if !still_allowed || extended {
            return Ok(Resumption::Unavailable(if lost.is_empty() {
                CloseReason::Unspecified
            } else {
                CloseReason::AuthFailed
            }));
        }
        let grants: Vec<_> = held
            .permissions
            .iter()
            .copied()
            .filter(|permission| requested.contains(permission) && allowed.contains(permission))
            .collect();
        tracing::info!(session_id = %self.session_id, peer = %self.peer.id, ?grants, "continuing a session after its connection was lost");
        self.approval.set(held.approval);
        self.rest_on_password(held.password);
        if let Some(windows) = &self.windows {
            windows.approved.set(held.login);
        }
        self.resumed.replace(Some(claim));
        Ok(Resumption::Granted(grants))
    }

    async fn approve(&self, request: kd_session::runtime::ApprovalRequest) -> ApprovalDecision {
        #[cfg(feature = "agent")]
        if self.agent_verified
            && (!self.shared.agent.enabled.load(Ordering::Acquire)
                || !self
                    .shared
                    .effective
                    .borrow()
                    .permissions
                    .contains(&Permission::Agent)
                || !request.requested_permissions.contains(&Permission::Agent)
                || !self
                    .scopes
                    .as_ref()
                    .is_some_and(|s| crate::agent::scope_allows(s, Permission::Agent)))
        {
            return ApprovalDecision::Deny;
        }
        let (mode, first_contact) = self.approval_for(&request);
        let password = request.password_kind;
        if !matches!(mode, Approval::Deny) && self.forwarding_refused(&request) {
            return ApprovalDecision::NotPermitted;
        }
        if !matches!(mode, Approval::Deny)
            && let Some(reason) = self.desktop_refusal(mode, password)
        {
            return ApprovalDecision::DesktopUnavailable(reason);
        }
        self.rest_on_password((request.password_kind, request.fixed_password_set_at));
        let requested: Vec<_> = request
            .requested_permissions
            .into_iter()
            .filter(|permission| {
                self.shared
                    .effective
                    .borrow()
                    .permissions
                    .contains(permission)
            })
            .filter(|p| {
                #[cfg(all(target_os = "linux", any(feature = "screen", feature = "input")))]
                if self.portal_view_only && *p == Permission::Input {
                    return false;
                }
                #[cfg(feature = "agent")]
                if self.agent_verified {
                    return matches!(
                        p,
                        Permission::Agent
                            | Permission::View
                            | Permission::Input
                            | Permission::FileRead
                            | Permission::FileWrite
                            | Permission::Tunnel
                            | Permission::Terminal
                    ) && self
                        .scopes
                        .as_ref()
                        .is_none_or(|scopes| crate::agent::scope_allows(scopes, *p))
                        && (*p != Permission::Agent
                            || self.agent_verified
                                && self.shared.agent.enabled.load(Ordering::Acquire));
                }
                *p != Permission::Agent
            })
            .collect();
        #[cfg(feature = "assist")]
        if let Some(grants) = self
            .elevation_resume()
            .and_then(|resume| resume.take(self.peer.public_key, &requested))
        {
            self.approval.set(crate::SessionApproval::User);
            return ApprovalDecision::Allow(grants);
        }
        let grants = match mode {
            Approval::Auto => Some(requested.clone()),
            Approval::Deny => None,
            Approval::Mode(_) => unreachable!("resolved local approval mode"),
            Approval::Prompt if self.windows.is_some() => {
                let windows = self.windows.as_ref().expect("Windows approval");
                if let Ok(candidates) = windows.provider.candidates() {
                    let candidate = request
                        .windows_session_hint
                        .as_ref()
                        .and_then(|hint| hint.resolve(&candidates).ok())
                        .or_else(|| default_windows_session(&candidates));
                    match candidate {
                        Some(candidate)
                            if windows
                                .confirm(candidate, requested.clone(), first_contact)
                                .await =>
                        {
                            Some(requested.clone())
                        }
                        _ => None,
                    }
                } else {
                    None
                }
            }
            Approval::Prompt => {
                self.shared
                    .prompt(&self.peer, first_contact, requested.clone(), None)
                    .await
            }
        };
        if !matches!(mode, Approval::Deny)
            && let Some(reason) = self.desktop_refusal(mode, password)
        {
            return ApprovalDecision::DesktopUnavailable(reason);
        }
        #[cfg(feature = "agent")]
        if self.agent_verified
            && (!self.shared.agent.enabled.load(Ordering::Acquire)
                || self.agent_generation != *self.shared.agent.retired.borrow())
        {
            return ApprovalDecision::Deny;
        }
        match grants {
            Some(grants) => {
                let grants: Vec<_> = grants
                    .into_iter()
                    .filter(|grant| {
                        requested.contains(grant)
                            && self.shared.effective.borrow().permissions.contains(grant)
                            && self
                                .scope_permissions
                                .as_ref()
                                .is_none_or(|scopes| scopes.contains(grant))
                    })
                    .collect();
                tracing::info!(session_id = %self.session_id, peer = %self.peer.id, ?requested, ?grants, ?mode, "connection approved");
                if matches!(mode, Approval::Prompt) {
                    self.approval.set(crate::SessionApproval::User);
                }
                if self.agent_verified && !grants.contains(&Permission::Agent) {
                    ApprovalDecision::Deny
                } else {
                    ApprovalDecision::Allow(grants)
                }
            }
            None => ApprovalDecision::Deny,
        }
    }
    async fn one_time_password_used(&self) {
        if let Err(error) = refresh_password(
            &self.shared.node,
            &self.shared.events,
            self.shared.password_length.load(Ordering::Relaxed),
        ) {
            let _ = self.shared.events.send(HostEvent::Error(error.to_string()));
        }
    }
    fn redeem_switch_credential(
        &self,
        peer: PublicIdentity,
        credential: &[u8],
    ) -> kd_session::Result<()> {
        if self.scope_permissions.is_some()
            || matches!(*self.shared.approval.borrow(), Approval::Deny)
            || !SWITCH_PERMISSIONS
                .iter()
                .all(|p| self.shared.effective.borrow().permissions.contains(p))
        {
            return Err(kd_session::Error::Authentication(AuthStatus::Denied));
        }
        let console_login = if let Some(windows) = &self.windows {
            let login = self
                .shared
                .switch_responder
                .console_login()
                .filter(|login| {
                    windows.provider.candidates().is_ok_and(|candidates| {
                        candidates.iter().any(|candidate| {
                            candidate.key == *login && windows_console_user(candidate)
                        })
                    })
                })
                .ok_or(kd_session::Error::Authentication(AuthStatus::Denied))?;
            Some(login)
        } else {
            None
        };
        let digest = self
            .shared
            .switch_tickets
            .redeem(
                credential,
                peer,
                console_login,
                Claim {
                    session_id: self.session_id.clone(),
                    started: false,
                    end: self.session_end.clone(),
                    abort: self.switch_abort.clone(),
                },
            )
            .map_err(|error| {
                kd_session::Error::Authentication(match error {
                    SwitchError::CredentialExpired => AuthStatus::TimedOut,
                    _ => AuthStatus::InvalidCredentials,
                })
            })?;
        if let Some(windows) = &self.windows {
            windows.switch_login.set(console_login);
        }
        self.switch_claim.set(Some(digest));
        Ok(())
    }

    async fn session_started(&self, _: &SessionInfo, permissions: &[Permission]) {
        if let Some(digest) = self.switch_claim.get() {
            self.shared.switch_tickets.started(digest);
        }
        #[cfg(feature = "assist")]
        {
            self.shared
                .presence
                .borrow_mut()
                .start(&self.session_id, permissions.contains(&Permission::Input));
            self.shared.update_presence();
        }
        let _ = self.shared.events.send(HostEvent::SessionStarted {
            session_id: self.session_id.clone(),
            peer: self.peer.clone(),
            path: self.path,
            bytes_sent: self.traffic.bytes_sent(),
            bytes_received: self.traffic.bytes_received(),
            permissions: permissions.to_vec(),
            controller_platform: self.controller_platform.get(),
            approval: self.approval.get(),
        });
    }
    async fn session_ended(&self, end: &SessionEnd) {
        #[cfg(feature = "assist")]
        {
            let lock = self.shared.presence.borrow_mut().end(&self.session_id);
            self.shared.update_presence();
            let system = self.windows.as_ref().map_or_else(
                || Some(self.shared.assistance.system.clone()),
                |windows| windows.system.borrow().clone(),
            );
            if lock
                && self.shared.security.borrow().lock_on_session_end
                && let Some(system) = system
                && let Err(error) = tokio::task::spawn_blocking(move || {
                    system.power(kd_assist::system::PowerAction::Lock)
                })
                .await
                .map_err(std::io::Error::other)
                .and_then(|result| result.map_err(std::io::Error::other))
            {
                tracing::warn!(session_id = %self.session_id, %error, "could not lock desktop after session ended");
                let _ = self.shared.events.send(HostEvent::Error(error.to_string()));
            }
        }
        let _ = self.shared.events.send(HostEvent::SessionEnded {
            session_id: self.session_id.clone(),
            peer_id: self.peer.id.clone(),
            reason: format!("{end:?}"),
            reason_code: end.code(),
            disconnected_by: match end {
                SessionEnd::DisconnectedBy(name) => Some(name.clone()),
                _ => None,
            },
        });
    }
}

fn refresh_password(
    node: &Node,
    events: &broadcast::Sender<HostEvent>,
    length: usize,
) -> Result<String> {
    let (password, verifier) = generate_password(length)?;
    Ok(install_password(node, events, password, verifier))
}

fn generate_password(length: usize) -> Result<(Zeroizing<String>, PasswordVerifier)> {
    if !(6..=32).contains(&length) {
        return Err(Error::Configuration(
            "one-time password length must be 6 through 32".into(),
        ));
    }
    let mut random = Zeroizing::new(vec![0; length]);
    getrandom::getrandom(random.as_mut()).map_err(|_| kd_crypto::Error::RandomUnavailable)?;
    let alphabet = b"ABCDEFGHJKLMNPQRSTUVWXYZ23456789";
    let password = Zeroizing::new(
        random
            .iter()
            .map(|byte| alphabet[usize::from(byte & 31)] as char)
            .collect::<String>(),
    );
    let verifier = PasswordVerifier::new(password.as_bytes())?;
    Ok((password, verifier))
}

fn install_password(
    node: &Node,
    events: &broadcast::Sender<HostEvent>,
    password: Zeroizing<String>,
    verifier: PasswordVerifier,
) -> String {
    node.policy
        .lock()
        .expect("auth policy poisoned")
        .refresh_one_time_password(verifier);
    let password = password.to_string();
    let _ = events.send(HostEvent::OneTimePassword(password.clone()));
    password
}

#[derive(Clone, Default)]
struct Directive {
    terminate: Option<kd_proto::v1::CloseReason>,
    disconnected_by: Option<String>,
    permissions: Option<Vec<Permission>>,
    ceiling: Option<Vec<Permission>>,
    remove_virtual_display: Option<u64>,
    end_match_window: u64,
    end_app_view: u64,
}

async fn terminated(mut directive: watch::Receiver<Directive>) -> kd_proto::v1::CloseReason {
    loop {
        if let Some(reason) = directive.borrow_and_update().terminate {
            return reason;
        }
        if directive.changed().await.is_err() {
            return kd_proto::v1::CloseReason::HostShutdown;
        }
    }
}

struct HostRegistration {
    id: String,
    control: Arc<ControlConnection>,
    invitations: broadcast::Receiver<Event>,
    policy: crate::policy::EffectivePolicy,
}

impl HostRegistration {
    async fn connect(
        node: &Node,
        id: Option<String>,
        policy: &crate::HostPolicy,
        fresh_discovery: bool,
    ) -> Result<Self> {
        let (control, invitations, id) = node.register_control(id, fresh_discovery).await?;
        let policy = control
            .policy()
            .await
            .and_then(|update| {
                policy
                    .apply_server(&update.policy_json)
                    .map_err(|_| kd_rendezvous::Error::Protocol("invalid server host policy"))
            })
            .inspect_err(|error| node.connection_failures.report("registration", error))?;
        node.connection_failures.clear();
        Ok(Self {
            id,
            control,
            invitations,
            policy,
        })
    }
}

struct HostServer {
    registration: Option<HostRegistration>,
    retry: Option<(Option<String>, Error)>,
    id: Arc<OnceLock<String>>,
    status: watch::Sender<HostServerStatus>,
}

async fn retry_host_registration(
    node: &Node,
    retry: Option<(Option<String>, Error)>,
    policy: &crate::HostPolicy,
    status: &watch::Sender<HostServerStatus>,
) -> HostRegistration {
    let Some((id, error)) = retry else {
        return std::future::pending().await;
    };
    retry_registration(node, error, status, async || {
        HostRegistration::connect(node, id.clone(), policy, true).await
    })
    .await
}

pub(crate) async fn retry_registration<T>(
    node: &Node,
    mut error: Error,
    status: &watch::Sender<HostServerStatus>,
    mut connect: impl AsyncFnMut() -> Result<T>,
) -> T {
    let mut backoff = ReconnectBackoff::default();
    loop {
        let code = match &error {
            Error::Rendezvous(error) => error.permanent_code(),
            Error::Crypto(kd_crypto::Error::InvalidIdentity) => Some("server_key_mismatch"),
            Error::Configuration(_) => Some("invalid_argument"),
            Error::Settings { code, .. } => Some(*code),
            _ => None,
        };
        let reason = match &error {
            Error::Rendezvous(error) => error.registration_retry_reason(),
            _ => None,
        };
        let waiting_for_policy =
            matches!(error, Error::Rendezvous(ref cause) if cause.wait_for_policy());
        node.reconnect
            .wait(
                &mut backoff,
                code.is_none(),
                waiting_for_policy,
                |retry_at| {
                    let update = if let Some(code) = code {
                        tracing::info!(code, %error, "automatic server registration stopped");
                        HostServerStatus::Error {
                            code,
                            message: error.to_string(),
                        }
                    } else {
                        HostServerStatus::Connecting { retry_at }
                    };
                    node.publish_registration_status(status, update, reason);
                },
            )
            .await;
        node.publish_registration_status(
            status,
            HostServerStatus::Connecting { retry_at: None },
            reason,
        );
        tracing::debug!("retrying server registration");
        match connect().await {
            Ok(registration) => return registration,
            Err(cause) => {
                tracing::debug!(%cause, "server registration retry failed");
                error = cause;
            }
        }
    }
}

fn apply_policy(node: &Node, delegate: &Callbacks, effective: crate::policy::EffectivePolicy) {
    if *delegate.effective.borrow() == effective {
        return;
    }
    let sending_changed = node.cast_policy.borrow().cast_send != effective.cast_send;
    node.cast_policy.send_replace(effective.clone());
    if sending_changed {
        node.cast.codes.notify();
    }
    {
        let mut policy = node.policy.lock().expect("auth policy poisoned");
        policy.permissions = effective.permissions.clone();
        policy.allow_password_auth = effective.allow_password_auth;
    }
    let settings = delegate.security.borrow().with_policy(&effective);
    delegate.effective.send_replace(effective);
    let _ = delegate.events.send(HostEvent::SecurityChanged(settings));
}

async fn serve(
    node: Arc<Node>,
    server: HostServer,
    delegate: Rc<Callbacks>,
    resources: ResourceFactory,
    mut stopped: watch::Receiver<bool>,
    mut disconnected: watch::Receiver<(u64, kd_proto::v1::CloseReason)>,
) {
    let _clear_reason = ClearRetryReason(&node);
    let collaboration = delegate.collaboration.clone();
    let mut collaboration_tasks = JoinSet::new();
    collaboration_tasks.spawn_local(async move { collaboration.run().await });
    let mut sessions = JoinSet::new();
    let mut active: HashMap<String, watch::Sender<Directive>> = HashMap::new();
    let mut direct = node.direct.lock().await;
    let (desktop, mut delegated) = tokio::sync::mpsc::channel(16);
    *node.near.incoming.lock().expect("near host queue poisoned") = Some(desktop);
    let mut next_offline = 1u64;
    let mut awaiting_registration = server.retry.is_some();
    let (mut control, mut invitations) = server.registration.map_or((None, None), |registration| {
        (Some(registration.control), Some(registration.invitations))
    });
    let mut control_status = control
        .as_ref()
        .map(|control| control.status_with_retry_reason());
    let retry = retry_host_registration(&node, server.retry, &delegate.local, &server.status);
    tokio::pin!(retry);
    loop {
        tokio::select! {
            biased;
            _ = stopped.changed() => break,
            _ = disconnected.changed() => {
                let reason = disconnected.borrow_and_update().1;
                for session in active.values() { session.send_modify(|directive| directive.terminate = Some(reason)); }
            },
            registration = &mut retry, if awaiting_registration => {
                awaiting_registration = false;
                let _ = server.id.set(registration.id);
                apply_policy(&node, &delegate, registration.policy);
                control_status = Some(registration.control.status_with_retry_reason());
                control = Some(registration.control);
                invitations = Some(registration.invitations);
                tracing::info!("server registration recovered");
                node.publish_registration_status(&server.status, HostServerStatus::Online, None);
                let _ = delegate.events.send(HostEvent::Online);
            },
            update = async {
                let Some(status) = control_status.as_mut() else { return std::future::pending().await; };
                status.changed().await.ok()?;
                Some(status.borrow_and_update().clone())
            } => {
                let (status, reason) = if let Some((status, reason)) = update {
                    (status.into(), reason)
                } else {
                    control_status = None;
                    (HostServerStatus::Offline, None)
                };
                node.publish_registration_status(&server.status, status, reason);
            },
            event = async { match &mut invitations { Some(events) => events.recv().await, None => std::future::pending().await } } => match event {
                Ok(Event::IncomingConnection(incoming)) if sessions.len() < 16 => {
                    let node = node.clone(); let control = control.clone().expect("invitation requires control");
                    let delegate = delegate.clone(); let resources = resources.clone(); let stop = stopped.clone();
                    let session_id = incoming.session_id.clone();
                    let (directive, commands) = watch::channel(Directive::default());
                    active.insert(session_id.clone(), directive);
                    sessions.spawn_local(async move {
                        let result = async {
                            let hosted = node.track_hosted_session((!session_id.is_empty()).then(|| session_id.clone()));
                            let key = PublicIdentity::from_bytes(incoming.controller_public_key.as_slice().try_into().map_err(|_| Error::Connection("invalid controller key".into()))?)?;
                            let token = incoming.token.as_slice().try_into().map_err(|_| Error::Connection("invalid session token".into()))?;
                            let scope = node.server.as_deref().unwrap_or_default();
                            let interfaces = node.read_interface_snapshot().await;
                            let attempt = Attempt { role: Role::Device, token, peer_key: key, peer_id: &incoming.controller_id, candidates: &incoming.controller_candidates, interfaces: &interfaces, control: &control, path: ConnectionPath::Auto, scope, session_id: &session_id };
                            let candidate = tokio::select! { result = race::race(&node, attempt) => result?, _ = terminated(commands.clone()) => return Ok(()) };
                            run_host(&node, candidate, scope, delegate.clone(), resources, stop, commands, session_id.clone(), hosted, Some(control.clone()), Some(incoming), false)
                                .await
                                .inspect_err(|error| log_host_session_error(&session_id, error))
                        }.await;
                        if let Err(Error::SessionResumed { recovery_id }) = &result {
                            let recovery = node.recoveries.lock().expect("recovery registry poisoned").get(recovery_id).cloned();
                            if let Some(recovery) = recovery {
                                let replaced = recovery.server_id.lock().expect("server session ID poisoned").replace(session_id.clone());
                                let replaced = replaced.filter(|id| *id != recovery.logical_id);
                                report_next_relay(&control, session_id.clone(), replaced).await;
                            }
                        } else if let Err(error) = result { let _ = delegate.events.send(HostEvent::Error(error.to_string())); }
                        (session_id, ())
                    });
                }
                Ok(Event::IncomingConnection(incoming)) => {
                    delegate.reject(HostRejectionReason::ConnectionLimit, incoming.controller_source_ip.parse().ok());
                }
                Ok(Event::PolicyUpdate(policy)) => {
                    let effective = match crate::policy::EffectivePolicy::server(&policy.policy_json, &delegate.local) {
                        Ok(policy) => policy,
                        Err(error) => { let _ = delegate.events.send(HostEvent::Error(format!("invalid server policy: {error}"))); crate::policy::EffectivePolicy { permissions: Vec::new(), require_approval: true, allow_password_auth: false, fraud_warnings: true, recording_required: true, idle_disconnect_minutes: 1, server_idle_disconnect_minutes: 1, cast_send: false, cast_receive: false, second_screen: false, kvm: false } }
                    };
                    apply_policy(&node, &delegate, effective);
                }
                Ok(Event::TerminateSession(request)) => {
                    let logical_id = node.recoveries.lock().expect("recovery registry poisoned").values().find(|entry| entry.server_id.lock().expect("server session ID poisoned").as_deref() == Some(&request.session_id)).map(|entry| entry.logical_id.clone());
                    let session_id = logical_id.as_deref().unwrap_or(&request.session_id);
                    node.resumable.end(session_id, crate::resume::ending(kd_proto::v1::CloseReason::EndedByPolicy, None));
                    if let Some(session) = active.get(session_id) { session.send_modify(|directive| directive.terminate = Some(kd_proto::v1::CloseReason::EndedByPolicy)); }
                },
                Ok(Event::Disconnected) => { let _ = delegate.events.send(HostEvent::Offline); }
                Ok(Event::Reconnected) => {
                    if let Err(error) = node.register_host(None).await {
                        tracing::debug!(%error, "could not refresh registration addresses");
                    }
                    if control.as_ref().is_some_and(|control| control.transport_kind().is_some()) {
                        let _ = delegate.events.send(HostEvent::Online);
                    }
                }
                Err(broadcast::error::RecvError::Lagged(count)) => {
                    let _ = delegate.events.send(HostEvent::Error(format!("missed {count} server events; closing sessions")));
                    node.resumable.end_all(kd_proto::v1::CloseReason::EndedByPolicy);
                    for session in active.values() { session.send_modify(|directive| directive.terminate = Some(kd_proto::v1::CloseReason::EndedByPolicy)); }
                }
                Err(broadcast::error::RecvError::Closed) => invitations = None,
            },
            link = direct.recv(), if node.endpoint.is_some() => if let Some(link) = link {
                if sessions.len() >= 16 {
                    delegate.reject(HostRejectionReason::ConnectionLimit, kd_transport::Link::metrics(&link).peer_addr.map(|addr| addr.ip()));
                    kd_transport::Link::close(&link, "host connection limit reached");
                    continue;
                }
                let node = node.clone(); let delegate = delegate.clone(); let resources = resources.clone(); let stop = stopped.clone();
                let session_id = format!("offline-{next_offline}"); next_offline += 1;
                let (directive, commands) = watch::channel(Directive::default()); active.insert(session_id.clone(), directive);
                let local_policy = awaiting_registration;
                sessions.spawn_local(async move {
                    let result = async {
                        let key = PublicIdentity::from_bytes(link.peer_public_key())?;
                        let interfaces = node.read_interface_snapshot().await;
                        let mut candidate = race::handshake(&node, Box::new(link), Role::Device, "", Some(key), "direct-host", Some(&interfaces)).await?;
                        race::await_selection(&mut candidate).await?;
                        let local_id = race::local_session_id(&candidate.session);
                        let hosted = node.track_hosted_session(None);
                        run_host(&node, candidate, "direct-host", delegate.clone(), resources, stop, commands, local_id.clone(), hosted, None, None, local_policy)
                            .await
                            .inspect_err(|error| log_host_session_error(&local_id, error))
                    }.await;
                    if let Err(error) = result && !matches!(error, Error::SessionResumed { .. }) { let _ = delegate.events.send(HostEvent::Error(error.to_string())); }
                    (session_id, ())
                });
            },
            Some(incoming) = delegated.recv(), if sessions.len() < 16 => {
                let node = node.clone(); let delegate = delegate.clone(); let resources = resources.clone();
                let stop = stopped.clone();
                let session_id = incoming.session_id;
                let (directive, commands) = watch::channel(Directive::default());
                active.insert(session_id.clone(), directive);
                sessions.spawn_local(async move {
                    let scope = if incoming.registered { node.server_address().unwrap_or_default() } else { "direct-host" };
                    let hosted = node.track_hosted_session(None);
                    if let Err(error) = run_host(&node, incoming.candidate, scope, delegate, resources, stop, commands, session_id.clone(), hosted, None, None, false).await {
                        log_host_session_error(&session_id, &error);
                    }
                    (session_id, ())
                });
            },
            Some(result) = sessions.join_next(), if !sessions.is_empty() => if let Ok((id, ())) = result { active.remove(&id); },
        }
    }
    let drain = async { while sessions.join_next().await.is_some() {} };
    let _ = tokio::time::timeout(std::time::Duration::from_secs(5), drain).await;
    sessions.abort_all();
    while sessions.join_next().await.is_some() {}
}

fn log_host_session_error(session_id: &str, error: &Error) {
    if !matches!(error, Error::SessionResumed { .. }) {
        tracing::warn!(%session_id, %error, "host session failed");
    }
}

struct HostSessionEndLog<'a> {
    session_id: Option<&'a str>,
    state: watch::Receiver<SessionEnd>,
}

impl HostSessionEndLog<'_> {
    fn finish(&mut self, reason_if_open: &'static str) {
        if let Some(session_id) = self.session_id.take() {
            let reason = match &*self.state.borrow() {
                SessionEnd::Open => reason_if_open,
                end => end.code(),
            };
            tracing::info!(%session_id, %reason, "host session ended");
        }
    }
}

impl Drop for HostSessionEndLog<'_> {
    fn drop(&mut self) {
        self.finish("cancelled");
    }
}

struct ActiveRegistration {
    id: String,
    active: ActiveSessions,
}
impl Drop for ActiveRegistration {
    fn drop(&mut self) {
        self.active
            .lock()
            .expect("active sessions poisoned")
            .remove(&self.id);
    }
}

struct FeatureRegistration {
    id: String,
    features: Arc<Mutex<HashMap<String, crate::FeatureHandle>>>,
}
impl Drop for FeatureRegistration {
    fn drop(&mut self) {
        self.features
            .lock()
            .expect("host features poisoned")
            .remove(&self.id);
    }
}

pub(crate) async fn report_session_start(
    control: Option<&kd_rendezvous::ControlConnection>,
    report: kd_proto::v1::SessionReport,
) {
    let Some(control) = control else { return };
    let mut status = control.status();
    let connected = |status: &kd_rendezvous::ControlStatus| {
        matches!(status, kd_rendezvous::ControlStatus::Connected(_))
    };
    let was_connected = connected(&status.borrow_and_update());
    if was_connected {
        match control.report_session(report.clone()).await {
            Ok(()) => return,
            Err(error) => tracing::debug!(%error, "session start report deferred"),
        }
    }
    if status.changed().await.is_ok()
        && status.wait_for(connected).await.is_ok()
        && let Err(error) = control.report_session(report).await
    {
        tracing::debug!(%error, "session start report unavailable after reconnect");
    }
}

/// Confirms the record of a relay that continues a session, which the server would otherwise
/// drop as unused. It takes over from the last record, but the first one stays open.
async fn report_next_relay(
    control: &kd_rendezvous::ControlConnection,
    session_id: String,
    replaced: Option<String>,
) {
    let next = [(session_id, false)];
    for (session_id, ended) in next.into_iter().chain(replaced.map(|id| (id, true))) {
        let report = kd_proto::v1::SessionReport {
            session_id,
            ended,
            path: "relay".into(),
            ..Default::default()
        };
        if let Err(error) = control.report_session(report).await {
            tracing::debug!(%error, "relay report unavailable");
        }
    }
}

struct IncomingCastDelegate<'a> {
    callbacks: &'a Callbacks,
    peer: &'a PeerInfo,
    session_id: &'a str,
    epoch: u64,
    server_identity: bool,
    scoped: bool,
    slot: RefCell<Option<crate::cast::CastReservation>>,
    replacement: RefCell<Option<String>>,
    delegated_display: Option<crate::second_screen::PhysicalScreen>,
    companion: RefCell<
        Option<(
            crate::second_screen::PhysicalScreen,
            Option<kd_session::runtime::SecondScreenChannel>,
        )>,
    >,
}

#[async_trait(?Send)]
impl kd_session::runtime::CastReceiver for IncomingCastDelegate<'_> {
    fn authorize(
        &self,
        request: &kd_proto::v1::CastRequest,
    ) -> kd_session::Result<kd_session::runtime::CastAuthorization> {
        use kd_proto::v1::CastStatus;
        use kd_session::runtime::CastAuthorization;
        let node = &self.callbacks.node;
        if let Some(setup) = &request.second_screen {
            if self.scoped || !node.cast_policy().second_screen {
                return Err(kd_session::Error::Cast(CastStatus::PolicyDenied));
            }
            if !setup.parent_token.is_empty() {
                let companion = if let Some(display) = self.delegated_display {
                    (display, None)
                } else {
                    crate::second_screen::redeem_companion(node, setup, self.peer)
                        .map(|(display, parent)| (display, Some(parent)))
                        .ok_or(kd_session::Error::Cast(CastStatus::Rejected))?
                };
                self.companion.replace(Some(companion));
                return Ok(CastAuthorization::Trusted);
            }
        }
        if self.scoped || !node.cast_policy().cast_receive {
            return Err(kd_session::Error::Cast(CastStatus::PolicyDenied));
        }
        let receiving = node.cast_receiving();
        if !receiving || self.epoch != node.cast_epoch() {
            return Err(kd_session::Error::Cast(if request.with_code {
                CastStatus::CodeExpired
            } else if receiving {
                CastStatus::Busy
            } else {
                CastStatus::ReceiveDisabled
            }));
        }
        Ok(if node.cast_current_id().is_some() {
            CastAuthorization::Confirm
        } else if request.with_code {
            CastAuthorization::Code(node.cast.codes.clone())
        } else if node.cast_trusts(self.peer, self.server_identity) {
            CastAuthorization::Trusted
        } else {
            CastAuthorization::Confirm
        })
    }

    async fn confirm(&self, request: &kd_proto::v1::CastRequest) -> kd_session::Result<bool> {
        let node = &self.callbacks.node;
        let previous = node.cast_current_id();
        let mut changes = node.cast_changes();
        let mut policy = node.cast_policy.subscribe();
        let decision = self.callbacks.prompt(
            self.peer,
            self.peer.first_use,
            vec![Permission::View],
            Some(crate::cast::OfferInfo {
                request: request.clone(),
                replaces_current: previous.is_some(),
            }),
        );
        tokio::select! {
            biased;
            _ = policy.wait_for(|policy| !policy.cast_receive || request.second_screen.is_some() && !policy.second_screen) => {
                Err(kd_session::Error::Cast(kd_proto::v1::CastStatus::PolicyDenied))
            }
            result = decision => {
                if result.is_none_or(|grants| !grants.contains(&Permission::View)) || self.epoch != node.cast_epoch() {
                    return Ok(false);
                }
                self.replacement.replace(previous);
                Ok(true)
            }
            _ = async {
                while self.epoch == node.cast_epoch() {
                    if changes.changed().await.is_err() { break; }
                }
            } => Ok(false),
        }
    }

    async fn accept(&self, can_replace: bool) -> kd_session::Result<crate::cast::Screen> {
        let node = &self.callbacks.node;
        if let Some((physical, parent)) = self.companion.borrow().as_ref() {
            if !node.cast_policy().second_screen
                || parent.as_ref().is_some_and(|parent| {
                    *parent.ended().borrow() != SessionEnd::Open
                        || !crate::second_screen::full_grants(&parent.permissions().borrow())
                })
            {
                return Err(kd_session::Error::Cast(kd_proto::v1::CastStatus::Rejected));
            }
            return Ok(physical.screen);
        }
        if !node.cast_policy().cast_receive {
            return Err(kd_session::Error::Cast(
                kd_proto::v1::CastStatus::PolicyDenied,
            ));
        }
        let mut reservation = {
            let replacement = self.replacement.borrow();
            let previous = if can_replace {
                replacement.as_deref()
            } else {
                None
            };
            node.reserve_cast(self.session_id, self.epoch, previous)?
        };
        let mut predecessor = reservation.predecessor.take();
        let stopped = reservation.stopped.clone();
        let screen = reservation.screen;
        self.slot.replace(Some(reservation));
        if let Some(previous) = &mut predecessor {
            let _ = tokio::time::timeout(std::time::Duration::from_secs(5), previous.changed())
                .await
                .map_err(|_| kd_session::Error::Cast(kd_proto::v1::CastStatus::Busy))?;
        }
        if stopped.borrow().is_some() {
            return Err(kd_session::Error::Cast(kd_proto::v1::CastStatus::Busy));
        }
        if can_replace {
            node.remember_cast_peer(self.peer);
        }
        Ok(screen)
    }
}

impl Drop for IncomingCastDelegate<'_> {
    fn drop(&mut self) {
        self.callbacks.node.finish_cast(self.session_id);
    }
}

#[allow(clippy::too_many_arguments)]
async fn serve_near_desktop(
    node: &Arc<Node>,
    mut candidate: Candidate,
    hello: kd_proto::v1::Hello,
    session_id: &str,
    registered: bool,
    scoped: bool,
    mut policy: watch::Receiver<crate::policy::EffectivePolicy>,
    mut stopped: watch::Receiver<bool>,
    directive: watch::Receiver<Directive>,
) -> Result<()> {
    use kd_proto::v1::{CastStatus, CloseReason, NearStatus};
    if scoped
        || candidate.kvm != hello.kvm
        || hello.cast == hello.kvm
        || !crate::near::verified(&candidate.session)
    {
        return crate::near::reject(&candidate.session, NearStatus::PolicyDenied).await;
    }
    if node.near_desktop_lifetime().is_none() {
        return crate::near::reject(&candidate.session, NearStatus::AppClosed).await;
    }
    let (request, physical, parent) = if candidate.kvm {
        (None, None, None)
    } else {
        crate::near::send_hello(&candidate.session, true, NearStatus::Unspecified).await?;
        let request = tokio::time::timeout(
            Duration::from_secs(8),
            candidate.session.take_near_cast_request(),
        )
        .await
        .map_err(|_| kd_session::Error::Timeout)??;
        if request.second_screen.is_some() != hello.second_screen {
            candidate.session.refuse_cast(CastStatus::Unsupported).await;
            return Ok(());
        }
        let (physical, parent) = if let Some(setup) = request
            .second_screen
            .as_ref()
            .filter(|setup| !setup.parent_token.is_empty())
        {
            let peer = PeerInfo::from(candidate.session.info());
            let Some((physical, parent)) =
                crate::second_screen::redeem_companion(node, setup, &peer)
            else {
                candidate.session.refuse_cast(CastStatus::Rejected).await;
                return Ok(());
            };
            (Some(physical), Some(parent))
        } else {
            (None, None)
        };
        (Some(request), physical, parent)
    };
    let kvm = candidate.kvm;
    let second_screen = hello.second_screen;
    let companion = parent.is_some();
    let allowed = |policy: &crate::policy::EffectivePolicy| {
        if kvm {
            policy.kvm && policy.permissions.contains(&Permission::Input)
        } else {
            (companion || policy.cast_receive) && (!second_screen || policy.second_screen)
        }
    };
    if !allowed(&policy.borrow()) {
        if kvm {
            return crate::near::reject(&candidate.session, NearStatus::PolicyDenied).await;
        }
        candidate
            .session
            .refuse_cast(CastStatus::PolicyDenied)
            .await;
        return Ok(());
    }
    let mut desktop = match node
        .open_desktop_near(&candidate, &hello, session_id, registered, physical)
        .await
    {
        Ok(accepted) => accepted,
        Err(_) if kvm => {
            return crate::near::reject(&candidate.session, NearStatus::AppClosed).await;
        }
        Err(_) => {
            candidate.session.refuse_cast(CastStatus::AppClosed).await;
            return Ok(());
        }
    };
    let channels = crate::near::channels(&hello);
    let stop = async {
        tokio::select! {
            _ = desktop.retired.wait_for(|closed| *closed) => CloseReason::HostShutdown,
            _ = crate::second_screen::optional_parent_ended(parent.as_ref()) => CloseReason::Normal,
            _ = stopped.changed() => CloseReason::HostShutdown,
            _ = policy.wait_for(|policy| !allowed(policy)) => CloseReason::EndedByPolicy,
            reason = terminated(directive) => reason,
        }
    };
    Box::pin(crate::near::forward(
        node,
        &mut candidate,
        &desktop.session,
        Some((hello, request)),
        channels,
        registered.then_some(session_id),
        stop,
    ))
    .await
}

#[allow(clippy::too_many_arguments)]
async fn run_host(
    node: &Arc<Node>,
    mut candidate: Candidate,
    scope: &str,
    callbacks: Rc<Callbacks>,
    resource_factory: ResourceFactory,
    mut stopped: watch::Receiver<bool>,
    directive: watch::Receiver<Directive>,
    session_id: String,
    hosted: crate::node::HostedSession,
    control: Option<Arc<kd_rendezvous::ControlConnection>>,
    invitation: Option<kd_proto::v1::IncomingConnection>,
    local_policy: bool,
) -> Result<()> {
    // The public registry is keyed by the handshake/server ID, including offline sessions.
    let mut end_log = HostSessionEndLog {
        session_id: Some(&session_id),
        state: candidate.session.ended(),
    };
    #[cfg(feature = "agent")]
    let mut agent_retired = callbacks.agent.retired.subscribe();
    #[cfg(feature = "agent")]
    let agent_generation = *agent_retired.borrow();
    let _update_lease = node
        .session_lease()
        .inspect_err(|_| end_log.finish("internal_error"))?;
    let directive_sender = watch::Sender::new(directive.borrow().clone());
    {
        let mut active = callbacks.active.lock().expect("active sessions poisoned");
        if *stopped.borrow() {
            end_log.finish("host_shutdown");
            return Err(Error::Closed);
        }
        active.insert(session_id.clone(), directive_sender.clone());
    }
    let _active = ActiveRegistration {
        id: session_id.clone(),
        active: callbacks.active.clone(),
    };
    let source_ip = if candidate.path.direct_route().is_some() {
        candidate.source_ip
    } else {
        invitation
            .as_ref()
            .and_then(|incoming| incoming.controller_source_ip.parse().ok())
    };
    if !candidate.desktop_handoff && node.near_desktop_identity().is_some() {
        candidate
            .session
            .close(kd_proto::v1::CloseReason::PermissionDenied)
            .await?;
        return Ok(());
    }
    if !candidate.desktop_handoff && !callbacks.security.borrow().allows(source_ip) {
        callbacks.reject(HostRejectionReason::IpNotAllowed, source_ip);
        candidate
            .session
            .close(kd_proto::v1::CloseReason::PermissionDenied)
            .await?;
        candidate.session.shutdown().await;
        end_log.finish("permission_denied");
        return Err(kd_session::Error::PermissionDenied.into());
    }
    let mut desktop_lifetime = None;
    let service_kvm = candidate.kvm && node.service_owns_kvm();
    if service_kvm {
        let policy = callbacks.effective.borrow();
        let scoped = invitation
            .as_ref()
            .is_some_and(|request| request.server_authorized);
        if scoped
            || !crate::near::verified(&candidate.session)
            || !policy.kvm
            || !policy.permissions.contains(&Permission::Input)
        {
            drop(policy);
            return crate::near::reject(&candidate.session, kd_proto::v1::NearStatus::PolicyDenied)
                .await;
        }
    } else if node.near_service() {
        let hello =
            tokio::time::timeout(Duration::from_secs(8), candidate.session.take_near_hello())
                .await
                .map_err(|_| kd_session::Error::Timeout)??;
        if candidate.kvm || hello.cast {
            let scoped = invitation
                .as_ref()
                .is_some_and(|request| request.server_authorized);
            return Box::pin(serve_near_desktop(
                node,
                candidate,
                hello,
                &session_id,
                invitation.is_some(),
                scoped,
                callbacks.effective.subscribe(),
                stopped,
                directive,
            ))
            .await;
        }
        if hello.second_screen_setup.is_some() {
            desktop_lifetime = node.near_desktop_lifetime();
            if desktop_lifetime.is_none() {
                return crate::near::reject(
                    &candidate.session,
                    kd_proto::v1::NearStatus::AppClosed,
                )
                .await;
            }
        }
        candidate.session.retain_near_hello(hello);
    }
    if candidate.kvm {
        #[cfg(feature = "assist")]
        return node
            .kvm
            .accept(candidate.session, invitation.is_some())
            .await;
        #[cfg(not(feature = "assist"))]
        return Err(kd_session::Error::PermissionDenied.into());
    }
    let last_path = candidate.session.migration_status();
    let traffic = candidate.session.traffic();
    let path = if candidate.path.direct_route().is_some() {
        "direct"
    } else {
        "relay"
    };
    let scope_permissions = invitation
        .as_ref()
        .filter(|v| v.server_authorized)
        .map(|v| crate::policy::scope_permissions(&v.scopes));
    let result = async {
    // A direct session authorized during startup keeps its local limits when
    // the first server registration begins enforcing policy for new sessions.
    let local_policy = local_policy.then(|| watch::Sender::new(crate::policy::EffectivePolicy::local(&callbacks.local)));
    let mut policy = local_policy.as_ref().unwrap_or(&callbacks.effective).subscribe();
    let mut security = callbacks.security.subscribe();
    #[cfg(not(feature = "agent"))]
    if invitation.as_ref().is_some_and(|v| v.agent_authorization.is_some()) {
        callbacks.reject(HostRejectionReason::PermissionDenied, source_ip);
        return Err(kd_session::Error::Unsupported("agent").into());
    }
    #[cfg(feature = "agent")]
    if let Some(auth)=invitation.as_ref().and_then(|v|v.agent_authorization.as_deref())
        && (!invitation.as_ref().is_some_and(|v|v.server_authorized)
            || !crate::agent::valid_authorization(auth,node.registered_id().as_deref())) {
        callbacks.reject(HostRejectionReason::PermissionDenied, source_ip);
        return Err(kd_session::Error::PermissionDenied.into());
    }
    let agent_verified = invitation.as_ref().is_some_and(|v| v.server_authorized && v.agent_authorization.is_some());
    let peer = PeerInfo::from(candidate.session.info());
    let windows = (!agent_verified).then(|| callbacks.windows_sessions.clone()).flatten().map(|provider| {
        Rc::new(WindowsConnection {
            shared: callbacks.clone(), provider, peer: peer.clone(), session_id: session_id.clone(),
            force_confirmation: scope_permissions.is_some(), password: Cell::new((None, None)), approved: Rc::default(),
            selected_console: watch::channel(None).0,
            #[cfg(all(windows, feature = "screen", feature = "input"))]
            virtual_console: watch::channel(None).0,
            switch_login: Cell::new(None),
            #[cfg(feature = "assist")]
            system: Default::default(),
        })
    });
    let (switch_abort, mut switch_cancelled) = watch::channel(false);
    #[cfg(all(target_os = "linux", any(feature = "screen", feature = "input")))]
    let portal_host = callbacks.default_resources && !callbacks.pattern && windows.is_none() && crate::resources::uses_portal();
    #[cfg(all(target_os = "linux", any(feature = "screen", feature = "input")))]
    let portal_support = portal_host.then(kd_capture::portal::capabilities).flatten();
    let service_desktop = callbacks.service_desktop.as_ref().map(|desktop| (desktop.state)());
    let delegate = Delegate {
        #[cfg(all(target_os = "linux", any(feature = "screen", feature = "input")))]
        portal_view_only: portal_support.is_some_and(|support| support.remote_desktop_version.is_none()),
        #[cfg(feature = "agent")]
        agent_generation,
        #[cfg(feature = "agent")]
        scopes: invitation.as_ref().filter(|v| v.server_authorized).map(|v| v.scopes.clone()),
        agent_verified,
        shared: callbacks.clone(),
        peer,
        path: candidate.path,
        traffic: traffic.clone(),
        session_id: session_id.clone(),
        scope_permissions: scope_permissions.clone(),
        controller_platform: Cell::new(crate::Platform::Unspecified),
        approval: Cell::new(crate::SessionApproval::Automatic),
        password: Cell::new((None, None)),
        resumed: RefCell::new(None),
        windows: windows.clone(),
        service_desktop,
        switch_claim: Cell::new(None),
        switch_abort,
        session_end: candidate.session.ended(),
    };
    let prepared = if service_desktop.is_some() || callbacks.default_resources || agent_verified || windows.is_some() {
        None
    } else {
        Some(resource_factory()?)
    };
    if cfg!(all(target_os = "macos", feature = "screen")) && prepared.is_none() {
        // Fill the registry cache before any local factory advertises its codecs.
        tokio::task::spawn_blocking(|| {
            use kd_session::runtime::{EncoderFactory, RegistryEncoderFactory};
            RegistryEncoderFactory.available();
        })
        .await
        .map_err(|_| kd_session::Error::Closed)?;
    }
    let console_codecs = windows.as_ref().and_then(|connection| connection.provider.encoder_codecs());
    let mut hello = match (&prepared, &console_codecs) {
        (Some(resources), _) => kd_session::runtime::host_hello(&*resources.encoders),
        (_, Some(codecs)) => kd_session::runtime::host_hello_with_codecs(codecs),
        _ => kd_session::runtime::host_hello(&kd_session::runtime::RegistryEncoderFactory),
    };
    #[cfg(feature = "input")]
    {
        let direct_native = callbacks.default_resources && windows.is_none() && service_desktop.is_none();
        #[cfg(target_os = "linux")]
        let direct_native = direct_native && !portal_host;
        hello.relative_mouse = if agent_verified || callbacks.pattern {
            false
        } else if let Some(resources) = &prepared {
            resources.input.supports_relative_mouse()
        } else if let Some(connection) = &windows {
            connection.provider.supports_relative_mouse()
        } else if direct_native && cfg!(any(target_os = "windows", target_os = "macos", target_os = "linux")) {
            tokio::task::spawn_blocking(kd_input::permission_status)
                .await
                .is_ok_and(|permission| permission == kd_input::PermissionStatus::Granted)
        } else {
            false
        };
    }
    if let Some(windows) = &windows {
        windows.advertise(&mut hello);
        // Until the console helper has probed its codecs, use the formats that
        // are available on every desktop. A selected login can fall back to them.
        if console_codecs.is_none() && let Some(capabilities) = &mut hello.capabilities {
            use kd_proto::v1::Codec;
            capabilities.codecs.retain(|codec| matches!(Codec::try_from(*codec), Ok(Codec::Vp8 | Codec::Vp9)));
        }
        #[cfg(all(feature = "workspace", target_os = "windows"))]
        kd_session::runtime::advertise_workspace(&mut hello, &crate::workspace::operations());
    }
    #[cfg(feature = "audio")]
    if windows.is_some() || callbacks.assistance.voice.is_some() || callbacks.assistance.availability.is_some() {
        kd_session::runtime::advertise_voice(&mut hello, false);
    }
    #[cfg(feature = "audio")]
    if !agent_verified {
        kd_session::runtime::advertise_group_voice(&mut hello);
    }
    #[cfg(feature = "screen")]
    let camera_available = !agent_verified
        && (callbacks.assistance.camera.is_some() || callbacks.assistance.availability.is_some());
    #[cfg(feature = "screen")]
    if camera_available {
        kd_session::runtime::advertise_camera(&mut hello);
    }
    if !agent_verified && callbacks.switch_responder.available()
        && (windows.is_none() || callbacks.switch_responder.console_login().is_some())
        && let Some(capabilities) = &mut hello.capabilities
    {
        capabilities.features.push(kd_proto::v1::Feature::ControlSwitch as i32);
    }
    let annotation = callbacks.annotation.clone().filter(|_| !agent_verified);
    if annotation.is_some() {
        kd_session::runtime::advertise_annotation(&mut hello);
    }
    #[cfg(all(target_os = "linux", feature = "screen", feature = "input"))]
    if callbacks.default_resources && !callbacks.pattern && !agent_verified
        && (!portal_host || portal_support.is_some_and(|support| support.cursor_metadata)) {
        kd_session::runtime::advertise_cursor_follow(&mut hello);
    }
    #[cfg(feature = "assist")]
    let elevation = callbacks.assistance.elevation.clone();
    #[cfg(feature = "assist")]
    if !agent_verified && scope_permissions.is_none() && let Some(elevation) = &elevation {
        elevation.advertise(&mut hello);
    }
    #[cfg(all(feature = "workspace", target_os = "windows"))]
    let proxied_workspace = if !agent_verified && let Some(provider) = &callbacks.workspace_provider {
        provider.acquire(session_id.clone(), callbacks.events.clone()).await
    } else {
        None
    };
    #[cfg(all(feature = "workspace", target_os = "windows"))]
    if let Some(workspace) = &proxied_workspace {
        kd_session::runtime::advertise_workspace(&mut hello, &workspace.operations);
    }
    #[cfg(all(feature = "workspace", target_os = "macos"))]
    let wants_virtual_display = cfg!(feature = "input") && security.borrow().workspace_virtual_display;
    #[cfg(all(feature = "workspace", target_os = "macos"))]
    let supports_virtual_display = wants_virtual_display && kd_capture::macos_virtual_display_supported();
    #[cfg(all(feature = "workspace", any(target_os = "macos", target_os = "windows")))]
    if !agent_verified && callbacks.workspace.is_some() {
        #[allow(unused_mut)]
        let mut operations = crate::workspace::operations();
        #[cfg(target_os = "macos")]
        if supports_virtual_display {
            operations.push(kd_proto::v1::Feature::WorkspaceVirtualDisplay);
        }
        kd_session::runtime::advertise_workspace(&mut hello, &operations);
    }
    hello.recording_required = policy.borrow().recording_required;
    let recording_required = hello.recording_required;
    let multi_capture = match (&windows, &prepared) {
        (Some(windows), _) => windows.provider.supports_multiple_displays(),
        (_, Some(resources)) => resources.capturer.independent_display_capturer().is_some(),
        _ => service_desktop.is_some() || callbacks.pattern || kd_capture::native_multi_display_supported(),
    };
    #[cfg(all(target_os = "linux", any(feature = "screen", feature = "input")))]
    let multi_capture = multi_capture || portal_support.is_some();
    if multi_capture && !agent_verified && !recording_required {
        kd_session::runtime::advertise_multi_display(&mut hello);
    }
    #[cfg(all(target_os = "macos", feature = "screen", feature = "input"))]
    let remote_virtual_displays = callbacks.default_resources && !callbacks.pattern && windows.is_none() && !agent_verified;
    #[cfg(all(target_os = "macos", feature = "screen", feature = "input"))]
    if remote_virtual_displays {
        kd_session::runtime::advertise_virtual_display(&mut hello);
    }
    #[cfg(all(windows, feature = "screen", feature = "input"))]
    let windows_virtual_display = if !callbacks.pattern && !agent_verified
        && (callbacks.default_resources || windows.is_some())
    {
        let supported = tokio::task::spawn_blocking(kd_capture::windows::virtual_display::probe)
            .await.is_ok_and(|result| result.is_ok());
        kd_session::runtime::advertise_virtual_display(&mut hello);
        if supported {
            kd_session::runtime::advertise_match_window(&mut hello);
        }
        Some(windows_virtual_display::Backend::new(
            session_id.clone(), callbacks.events.clone(), security.clone(),
            windows.as_ref().map(|connection| connection.virtual_console.subscribe()),
            supported,
        ))
    } else { None };
    #[cfg(all(target_os = "macos", feature = "workspace", feature = "input"))]
    let match_window = callbacks.workspace.as_ref().filter(|_| remote_virtual_displays && kd_capture::macos_virtual_display_supported());
    #[cfg(all(target_os = "macos", feature = "workspace", feature = "input"))]
    if match_window.is_some() {
        kd_session::runtime::advertise_match_window(&mut hello);
    }
    #[cfg(all(target_os = "macos", feature = "workspace", feature = "input"))]
    let app_view = match_window.filter(|_| crate::workspace::app_view::Backend::supported());
    #[cfg(all(target_os = "macos", feature = "workspace", feature = "input"))]
    if app_view.is_some() {
        kd_session::runtime::advertise_app_view(&mut hello);
        kd_session::runtime::advertise_app_view_windows(&mut hello);
        kd_session::runtime::advertise_app_view_multi(&mut hello);
        kd_session::runtime::advertise_app_view_notifications(&mut hello);
        kd_session::runtime::advertise_app_view_input_details(&mut hello);
        kd_session::runtime::advertise_app_view_window_visibility(&mut hello);
        kd_session::runtime::advertise_app_view_single_display(&mut hello);
    }
    let physical_display = callbacks.second_screen_physical.clone().or_else(|| {
        cfg!(target_os = "macos").then(|| Rc::new(crate::second_screen::physical_screen) as crate::second_screen::PhysicalScreenProvider)
    });
    hello.second_screen = cfg!(all(feature = "screen", feature = "input"));
    let companion_receiver = node.can_receive_companion();
    hello.second_screen_companion = hello.second_screen && !agent_verified && scope_permissions.is_none()
        && physical_display.is_some() && companion_receiver;
    tracing::info!(
        offered = hello.second_screen_companion,
        receiver = companion_receiver,
        physical = physical_display.is_some(),
        scoped = scope_permissions.is_some(),
        agent = agent_verified,
        "second-screen companion offer"
    );
    let cast = IncomingCastDelegate {
        callbacks: &callbacks,
        peer: &delegate.peer,
        session_id: &session_id,
        epoch: node.cast_epoch(),
        server_identity: invitation.is_some() || candidate.desktop_handoff && scope != "direct-host",
        scoped: scope_permissions.is_some(),
        slot: RefCell::new(None),
        replacement: RefCell::new(None),
        delegated_display: candidate.companion_display,
        companion: RefCell::new(None),
    };
    if let Err(error) = candidate.session.authenticate_host_with_cast(hello, node.policy.clone(), &delegate, Some(&cast)).await {
        use kd_session::Error::{Authentication, PeerKeyChanged, PermissionDenied};
        let reason = match error {
            kd_session::Error::Closed | kd_session::Error::Disconnected | kd_session::Error::Cast(_) => return Ok(()),
            Authentication(AuthStatus::Denied) | kd_session::Error::DesktopUnavailable(_) | PermissionDenied => HostRejectionReason::PermissionDenied,
            Authentication(AuthStatus::TimedOut) => HostRejectionReason::ApprovalTimeout,
            Authentication(_) | PeerKeyChanged { .. } => HostRejectionReason::AuthenticationFailed,
            other => return Err(race::key_error(other)),
        };
        callbacks.reject(reason, source_ip);
        return Ok(());
    }
    if let Some(meta) = candidate.session.ready().and_then(|ready| ready.cast.clone()) {
        let rendezvous_id = invitation.as_ref().map_or_else(String::new, |incoming| incoming.session_id.clone());
        if let Some((physical, parent)) = cast.companion.take() {
            let session = tokio::select! {
                result = node.start_cast_viewer(candidate, scope, rendezvous_id, Some(physical.id)) => result?,
                _ = crate::second_screen::optional_parent_ended(parent.as_ref()) => return Ok(()),
                _ = stopped.changed() => return Ok(()),
            };
            let view = session.cast_viewer();
            node.deliver_second_screen_companion(session)?;
            let reason = tokio::select! {
                _ = view.ended() => return Ok(()),
                _ = crate::second_screen::optional_parent_ended(parent.as_ref()) => kd_proto::v1::CloseReason::Normal,
                _ = policy.wait_for(|policy| !policy.second_screen) => kd_proto::v1::CloseReason::EndedByPolicy,
                _ = stopped.changed() => kd_proto::v1::CloseReason::HostShutdown,
                reason = terminated(directive.clone()) => reason,
            };
            let _ = view.close(reason).await;
            let _ = view.ended().await;
            return Ok(());
        }
        let mut cast_stopped = cast.slot.borrow().as_ref().ok_or(Error::Closed)?.stopped.clone();
        let is_second_screen = meta.request.second_screen.is_some();
        let replacement_reason = if meta.request.cast_replaced_close {
            kd_proto::v1::CloseReason::CastReplaced
        } else {
            kd_proto::v1::CloseReason::Normal
        };
        let session = tokio::select! {
            result = node.start_cast_viewer(candidate, scope, rendezvous_id, None) => result?,
            _ = stopped.changed() => return Ok(()),
        };
        let view = session.cast_viewer();
        let undelivered = node.deliver_cast(crate::cast::Incoming { request: meta.request, screen: meta.screen, session });
        let mut policy = node.cast_policy.subscribe();
        let reason = tokio::select! {
            biased;
            reason = cast_stopped.wait_for(Option::is_some) => match reason.ok().and_then(|reason| *reason) {
                Some(kd_proto::v1::CloseReason::CastReplaced) => replacement_reason,
                Some(reason) => reason,
                None => kd_proto::v1::CloseReason::Normal,
            },
            _ = policy.wait_for(|policy| !policy.cast_receive || is_second_screen && !policy.second_screen) => kd_proto::v1::CloseReason::EndedByPolicy,
            _ = view.ended() => return Ok(()),
            _ = stopped.changed() => kd_proto::v1::CloseReason::HostShutdown,
            reason = terminated(directive.clone()) => reason,
            _ = std::future::ready(()), if undelivered.is_some() => kd_proto::v1::CloseReason::Normal,
        };
        let _ = view.close(reason).await;
        let _ = view.ended().await;
        return Ok(());
    }
    drop(cast);

    delegate.controller_platform.set(candidate.session.ready().expect("authenticated").peer_platform);
    if let Err(error) = node.peer_store(scope).commit_on_worker(
        &candidate.session.info().peer.id,
        candidate.session.info().peer_identity,
    ).await {
        let _ = candidate
            .session
            .close(kd_proto::v1::CloseReason::AuthFailed)
            .await;
        candidate.session.shutdown().await;
        return Err(error);
    }
    if let Some(setup) = candidate.session.ready().and_then(|ready| ready.second_screen.clone()) {
        use crate::second_screen::{self as screen, Status};
        let permission = candidate.session.ready().expect("authenticated").permissions.clone();
        directive_sender.send_modify(|directive| directive.ceiling = Some(permission.clone()));
        if scope_permissions.is_some() || agent_verified || !policy.borrow().second_screen
            || !screen::full_grants(&permission)
        {
            screen::reject_host(&candidate.session, Status::PolicyDenied).await;
            return Ok(());
        }
        let backend = callbacks.second_screen_backend.clone()
            .unwrap_or_else(|| Rc::new(screen::Native::local(node)));
        #[cfg(all(windows, feature = "screen", feature = "input"))]
        let (backend, console) = if let Some(windows) = &windows {
            if let Some(console) = windows.provider.candidates()?.into_iter().find(windows_console_user) {
                (Rc::new(screen::Native::console(console.id)) as screen::BackendRef, Some(console))
            } else {
                screen::reject_host(&candidate.session, Status::Unsupported).await;
                return Ok(());
            }
        } else {
            (backend, None)
        };
        let support = backend.availability();
        if support != Status::Success {
            screen::reject_host(&candidate.session, support).await;
            return Ok(());
        }
        if !security.borrow().allow_remote_virtual_displays {
            screen::reject_host(&candidate.session, Status::DisabledInSettings).await;
            return Ok(());
        }
        #[allow(unused_mut)]
        let mut resources = prepared;
        #[cfg(all(windows, feature = "screen", feature = "input"))]
        if let (Some(windows), Some(console)) = (&windows, console) {
            match windows.activate(&console, permission.clone()).await {
                Ok(desktop) => resources = Some(desktop.resources),
                Err(_) => {
                    screen::reject_host(&candidate.session, Status::Rejected).await;
                    return Ok(());
                }
            }
        }
        let resources = if let Some(resources) = resources {
            resources
        } else {
            #[cfg(any(target_os = "macos", windows))]
            { crate::resources::native_resources_for_session().await? }
            #[cfg(not(any(target_os = "macos", windows)))]
            { resource_factory()? }
        };
        let session = screen::StartHost {
            candidate, id: session_id.clone(), server_id: hosted.server_id.clone(),
            resources, backend, screen: setup.screen.expect("validated second screen"),
            side: if setup.use_preferred_side {
                node.second_screen_preference(&delegate.peer.fingerprint).0
            } else {
                setup.side()
            },
            security: Some(security.clone()),
            requires_cast_send: false,
        }.start(node).await?;
        let _stop_on_drop = screen::StopOnDrop(&session);
        tokio::select! {
            _ = session.wait_ended() => {}
            _ = stopped.changed() => session.stop().await,
            _ = terminated(directive.clone()) => session.stop().await,
            _ = crate::near::desktop_ended(desktop_lifetime) => session.stop().await,
        }
        return Ok(());
    }
    let _companion = if let (Some(channel), Some(physical)) = (candidate.session.second_screen_channel(), physical_display) {
        let node = node.clone();
        let peer = delegate.peer.clone();
        let id = session_id.clone();
        Some(tokio::task::spawn_local(async move {
            crate::second_screen::receive_companion(&node, channel, peer, physical, id).await;
        }))
    } else { None };
    #[allow(unused_mut)]
    let mut ceiling = candidate
        .session
        .ready()
        .expect("authenticated")
        .permissions
        .clone();
    let requested = candidate.session.ready().expect("authenticated").requested_permissions.clone();
    // Signing in through a forwarded Remote Desktop port ends the console login. A
    // session that only forwards ports must survive that, so it follows no login.
    let windows = windows.filter(|_| !candidate.session.ready().expect("authenticated").tunnel_only());
    directive_sender.send_modify(|directive| directive.ceiling = Some(ceiling.clone()));
    let mut record = node.resumable.start(
        delegate.resumed.take(),
        &session_id,
        delegate.peer.public_key,
        agent_verified || scope_permissions.is_some(),
        crate::resume::Observed::new(
            &candidate.session,
            windows.as_ref().map(|windows| windows.approved.clone()),
        ),
        crate::resume::Authorization {
            permissions: ceiling.clone(),
            approval: delegate.approval.get(),
            password: delegate.password.get(),
            login: None,
            desktop: service_desktop.map(|(epoch, _)| epoch),
        },
    );
    if let Some(ending) = record.ending() {
        directive_sender.send_modify(|directive| {
            directive.terminate = Some(ending.reason());
            directive.disconnected_by = ending.disconnected_by;
        });
    }
    let mut desired = ceiling.clone();
    let mut local_permissions = directive_sender.subscribe();
    let deferred = (service_desktop.is_none() && windows.is_none() && prepared.is_none() && !ceiling.iter().any(|p| matches!(p, Permission::View | Permission::Input | Permission::Annotation)) && requested.iter().any(|p| matches!(p, Permission::View | Permission::Input | Permission::Annotation)) && !agent_verified).then(|| resource_factory.clone());
    if agent_verified && !ceiling.contains(&Permission::Agent) {
        callbacks.reject(HostRejectionReason::PermissionDenied, source_ip);
        let _ = candidate.session.close(kd_proto::v1::CloseReason::PermissionDenied).await;
        candidate.session.shutdown().await;
        return Err(kd_session::Error::PermissionDenied.into());
    }
    // The viewer starts its control driver after authentication. Answer its
    // keepalives and accept replacement paths while desktop resources open.
    candidate.session.start_keepalive().await;
    let _paths = crate::paths::start(node, &candidate.session, std::mem::take(&mut candidate.probes), candidate.mode, &session_id, hosted.server_id.clone()).await?;
    #[cfg(target_os = "macos")]
    let _activity = activity::HostActivity::acquire();
    #[cfg(windows)]
    let _timer_resolution = crate::windows_timer::Resolution::request();
    #[cfg(all(target_os = "linux", any(feature = "screen", feature = "input")))]
    let mut portal_closed = None;
    #[allow(unused_mut)]
    let mut grants_changed = false;
    let mut service_clipboard = None;
    #[cfg(feature = "audio")]
    let mut service_audio = None;
    let resources = if let (Some((epoch, _)), Some(desktop)) = (service_desktop, &callbacks.service_desktop) {
            use kd_proto::v1::CloseReason;
            let open = (desktop.open)(epoch).await;
            if delegate.service_desktop_changed() || open.is_err() {
                let reason = if delegate.service_desktop_changed() {
                    CloseReason::HostShutdown
                } else {
                    CloseReason::InternalError
                };
                let _ = candidate.session.close(reason).await;
                candidate.session.shutdown().await;
                return open.and(Err(Error::Closed));
            }
            let open = open?;
            service_clipboard = open.clipboard;
            #[cfg(feature = "audio")]
            { service_audio = Some(open.audio); }
            let previous_len = ceiling.len();
            ceiling.retain(|permission| match permission {
                Permission::ClipboardRead | Permission::ClipboardWrite => service_clipboard.is_some(),
                #[cfg(feature = "audio")]
                Permission::Audio => open.audio_available,
                _ => true,
            });
            grants_changed = ceiling.len() != previous_len;
            open.desktop
    } else {
        match prepared {
            Some(resources) => resources,
            None if windows.is_some() => pattern_resources()?,
            // Agent operations own their native resources lazily through the backend.
            // The ordinary video/input driver must not open a second native desktop.
            None if ceiling.contains(&Permission::Agent) => pattern_resources()?,
            #[cfg(all(target_os = "linux", any(feature = "screen", feature = "input")))]
            None if portal_host && ceiling.iter().any(|permission| matches!(permission, Permission::View | Permission::Input | Permission::Annotation)) => {
                use kd_capture::portal::{PortalError, PortalSession};
                use kd_proto::v1::CloseReason;
                if let Err(error) = kd_capture::PortalCapturer::check_available() {
                    let _ = candidate.session.close(CloseReason::InternalError).await;
                    return Err(kd_session::Error::from(error).into());
                }
                let mut ended = candidate.session.ended();
                let acquired = tokio::select! {
                    result = PortalSession::acquire(node.data_dir()) => result,
                    _ = ended.wait_for(|end| *end != SessionEnd::Open) => return Ok(()),
                    _ = stopped.wait_for(|stop| *stop) => {
                        candidate.session.close(CloseReason::HostShutdown).await?;
                        return Ok(());
                    }
                    reason = terminated(directive.clone()) => {
                        candidate.session.close(reason).await?;
                        return Ok(());
                    }
                };
                let session = match acquired {
                    Ok(session) => session,
                    Err(error) => {
                        let reason = match error {
                            PortalError::Denied | PortalError::RestoreRejected | PortalError::Closed => CloseReason::PermissionDenied,
                            _ => CloseReason::InternalError,
                        };
                        let _ = candidate.session.close(reason).await;
                        return Err(crate::resources::portal_error(error));
                    }
                };
                portal_closed = Some(session.closed());
                if !session.has_input() && ceiling.contains(&Permission::Input) {
                    grants_changed = true;
                    ceiling.retain(|p| *p != Permission::Input);
                }
                let capture_session = session.clone();
                let capture = tokio::task::spawn_blocking(move || kd_capture::PortalCapturer::new(capture_session))
                    .await.map_err(|_| kd_session::Error::Closed)?;
                match capture {
                    Ok(capture) => crate::resources::portal_resources(session, capture)?,
                    Err(error) => {
                        let reason = if session.is_closed() { CloseReason::PermissionDenied } else { CloseReason::InternalError };
                        let _ = candidate.session.close(reason).await;
                        return Err(kd_session::Error::from(error).into());
                    }
                }
            }
            None if ceiling
                .iter()
                .any(|permission| matches!(permission, Permission::View | Permission::Input | Permission::Annotation)) =>
            {
                #[cfg(any(target_os = "macos", windows))]
                if callbacks.default_resources && !callbacks.pattern {
                    crate::resources::native_resources_for_session().await?
                } else {
                    resource_factory()?
                }
                #[cfg(not(any(target_os = "macos", windows)))]
                resource_factory()?
            }
            None => pattern_resources()?,
        }
    };
    #[cfg(all(target_os = "linux", any(feature = "screen", feature = "input")))]
    let _sleep_inhibitor = kd_capture::portal::SleepInhibitor::acquire().await;
    let initial_path = candidate.path;
    let mut path_status = candidate.session.recovery_handle().and_then(|recovery| recovery.subscribe());
    #[cfg(feature = "agent")]
    let peer_name = {
        let peer = &candidate.session.info().peer;
        if peer.name.is_empty() { peer.id.clone() } else { peer.name.clone() }
    };
    let switch = candidate.session.switch_channel().map(|channel| {
        (channel, delegate.peer.clone(), candidate.session.metrics().peer_addr)
    });
    #[cfg(feature = "screen")]
    let unattended = delegate.approval.get() == crate::SessionApproval::Automatic;
    // Knowing the fixed password or owning the device means lasting access to this desktop.
    let disconnects_others = delegate.password.get().0 == Some(PasswordKind::Fixed)
        || invitation.as_ref().is_some_and(|incoming| incoming.controller_owns_device);
    let selected_console = windows.as_ref().map(|windows| windows.selected_console.subscribe());
    let (driver, handle) = HostSession::new_async(candidate.session, resources, Box::new(delegate)).await?;
    if grants_changed {
        desired.clone_from(&ceiling);
        directive_sender.send_modify(|directive| directive.ceiling = Some(ceiling.clone()));
        handle.set_permissions(ceiling.clone()).await?;
    }
    let mut driver = driver.with_collaboration(callbacks.collaboration.clone(), session_id.clone());
    if disconnects_others { driver = driver.with_disconnect_others(); }
    #[cfg(all(target_os = "macos", feature = "screen", feature = "input"))]
    if remote_virtual_displays {
        driver = driver.with_virtual_displays(Box::new(virtual_display::Backend::new(
            session_id.clone(), callbacks.events.clone(), security.clone(), node.data_dir(),
        )));
    }
    #[cfg(all(windows, feature = "screen", feature = "input"))]
    if let Some(backend) = windows_virtual_display {
        driver = driver.with_virtual_displays(Box::new(backend.clone())).with_match_window(Box::new(backend));
    }
    #[cfg(all(target_os = "macos", feature = "workspace", feature = "input"))]
    if let Some(registry) = match_window {
        driver = driver.with_match_window(Box::new(crate::workspace::match_window::Backend::new(
            registry.clone(), session_id.clone(), callbacks.events.clone(), security.clone(),
        )));
    }
    #[cfg(all(target_os = "macos", feature = "workspace", feature = "input"))]
    if let Some(registry) = app_view {
        driver = driver.with_app_view(Box::new(crate::workspace::app_view::Backend::new(
            registry.clone(), session_id.clone(), callbacks.events.clone(), security.clone(),
        )));
    }
    if let Some(windows) = windows { driver = driver.with_windows_sessions(windows); }
    #[cfg(all(feature = "workspace", any(target_os = "macos", target_os = "windows")))]
    if !agent_verified && let Some(workspace) = &callbacks.workspace {
        driver = driver.with_workspace(
            Box::new(crate::workspace::Desktop::new(workspace.clone(), session_id.clone(), Some(callbacks.events.clone()))),
            kd_capture::default_capturer,
        )?;
        #[cfg(target_os = "macos")]
        if wants_virtual_display && !supports_virtual_display {
            driver = driver.with_unavailable_virtual_display();
        }
    }
    #[cfg(all(feature = "workspace", target_os = "windows"))]
    let mut workspace_screenshot = None;
    #[cfg(all(feature = "workspace", target_os = "windows"))]
    if let Some(workspace) = proxied_workspace {
        workspace_screenshot = Some(workspace.screenshot);
        driver = driver.with_workspace_captures(
            workspace.desktop, workspace.window_capture, None, Some(workspace.available),
        )?;
    }
    driver = driver.with_idle_timeout(crate::policy::stricter_idle(security.borrow().idle_disconnect_minutes, policy.borrow().idle_disconnect_minutes));
    #[cfg(feature = "recording")]
    {
        let settings = security.borrow().clone();
        if let Some(file) = crate::host_security::recording(node, &settings).await? {
            driver = driver.with_recording(file);
        }
    }
    #[cfg(feature = "recording")]
    let mut recording_settings = (security.borrow().auto_record, security.borrow().recording_directory.clone());
    if let Some(factory) = deferred {
        driver = driver.with_deferred_resources(move || factory().map_err(|error| match error {
            Error::Session(error) => error, Error::Io(error) => error.into(), error => kd_session::Error::Remote(error.to_string()),
        }));
    }
    #[cfg(feature = "agent")]
    let agent_collaboration = if agent_verified {
        let provider = callbacks.windows_sessions.clone();
        let desktop = Rc::new(move || {
            provider.as_ref().map_or(Some(0), |provider| {
                provider.candidates().ok()?.into_iter()
                    .find(windows_console_user)
                    .map(|candidate| candidate.key)
            })
        });
        let (updated, access) = driver.with_agent_collaboration(desktop());
        driver = updated;
        Some(crate::agent::CoordinateControl { access, desktop })
    } else { None };
    #[cfg(feature = "agent")]
    let (agent_tx, agent_rx) = tokio::sync::mpsc::channel(16);
    #[cfg(feature = "agent")]
    let _agent_task = if ceiling.contains(&Permission::Agent) {
        let backend = callbacks.agent_backend.clone().unwrap_or_else(|| {
            let factory = resource_factory.clone();
            let pattern=callbacks.pattern;
            Rc::new(move || crate::agent::default_backend(factory.clone(),pattern))
        });
        let service = crate::agent::Service {
            id: session_id.clone(), peer_name, collaboration: agent_collaboration, policy: callbacks.agent_policy.clone(), backend,
            registry: callbacks.agent.clone(), control: control.clone(),
            audit_path: node.data_dir().join("agent-audit.jsonl"),
            authorization: invitation.as_ref().and_then(|v| v.agent_authorization.as_deref().cloned()),
            grants: ceiling.clone(), path: path.into(), effective: callbacks.effective.subscribe(),
        };
        Some(crate::agent::AgentTask(tokio::task::spawn_local(service.run(agent_rx))))
    } else { None };
    #[cfg(feature = "screen")]
    let camera_policy = |policy: &crate::policy::EffectivePolicy, security: &crate::HostSecuritySettings| {
        kd_session::runtime::CameraPolicy {
            allowed: policy.permissions.contains(&Permission::Camera)
                && scope_permissions.as_ref().is_none_or(|scopes| scopes.contains(&Permission::Camera)),
            unattended: unattended && !policy.require_approval && security.allow_unattended_camera,
        }
    };
    #[cfg(feature = "screen")]
    let camera_limits = camera_available.then(|| watch::channel(camera_policy(&policy.borrow(), &security.borrow())));
    let (driver, features) = driver.with_features(kd_session::runtime::FeatureOptions {
        annotation,
        #[cfg(any(feature = "audio", feature = "assist", feature = "screen"))]
        availability: callbacks.assistance.availability.clone(),
        #[cfg(not(any(feature = "audio", feature = "assist", feature = "screen")))]
        availability: None,
        #[cfg(feature = "agent")]
        agent: Some(agent_tx),
        clipboard: callbacks.clipboard.clone(),
        clipboard_factory: service_clipboard,
        native_clipboard: service_desktop.is_none(),
        app_clipboard: false,
        #[cfg(feature = "workspace")]
        workspace_zoom: None,
        #[cfg(all(feature = "workspace", target_os = "windows"))]
        workspace_screenshot,
        #[cfg(all(feature = "workspace", not(target_os = "windows")))]
        workspace_screenshot: None,
        file_root: callbacks.local.file_root.clone(),
        tunnel_localhost_only: callbacks.local.tunnel_localhost_only,
        echo_chat: callbacks.local.echo_chat,
        #[cfg(feature = "audio")]
        audio: service_audio.unwrap_or_else(|| callbacks.assistance.audio.clone()),
        #[cfg(feature = "audio")]
        voice: callbacks.assistance.voice.clone(),
        #[cfg(feature = "screen")]
        camera: callbacks.assistance.camera.clone(),
        #[cfg(feature = "screen")]
        camera_policy: camera_limits.as_ref().map(|(_, receive)| receive.clone()),
        #[cfg(feature = "screen")]
        camera_prompts: callbacks.assistance.camera_prompts.clone(),
        #[cfg(feature = "assist")]
        system: callbacks.assistance.system.clone(),
        #[cfg(feature = "assist")]
        elevation,
    });
    callbacks
        .features
        .lock()
        .expect("host features poisoned")
        .insert(session_id.clone(), features.clone());
    let _registration = FeatureRegistration {
        id: session_id.clone(),
        features: callbacks.features.clone(),
    };
    let mut events = features.subscribe();
    let mut annotation_state = features.host_annotation();
    #[cfg(feature = "audio")]
    let mut voice = features.voice().map(|voice| voice.changes());
    #[cfg(feature = "screen")]
    let mut camera = features.camera().map(|camera| camera.changes());
    let agent_expired=async {
        #[cfg(feature = "agent")]
        if let Some(expires)=invitation.as_ref().and_then(|v|v.agent_authorization.as_deref()).map(|a|a.expires_at_ms).filter(|at|*at>0) {
            let remaining=expires.saturating_sub(crate::agent::epoch_ms()).max(0) as u64;
            tokio::time::sleep(std::time::Duration::from_millis(remaining)).await;
        } else {std::future::pending::<()>().await;}
        #[cfg(not(feature = "agent"))]
        std::future::pending::<()>().await;
    };
    tokio::pin!(agent_expired);
    let agent_disabled = async {
        #[cfg(feature = "agent")]
        if agent_verified {
            if !callbacks.agent.enabled.load(Ordering::Acquire) || *agent_retired.borrow() != agent_generation { return; }
            let _ = agent_retired.changed().await;
        } else { std::future::pending::<()>().await; }
        #[cfg(not(feature = "agent"))]
        std::future::pending::<()>().await;
    };
    tokio::pin!(agent_disabled);
    let report = report_session_start(control.as_deref(), kd_proto::v1::SessionReport {
        session_id: session_id.clone(),
        ended: false,
        path: path.into(),
        bytes: handle.transferred_bytes(),
        ..Default::default()
    });
    tokio::pin!(report);
    let mut reporting = true;
    let mut runtime_events = handle.subscribe();
    let switch_task = switch.map(|(channel, peer, address)| {
        let responder = callbacks.switch_responder.clone();
        let events = callbacks.events.clone();
        let id = session_id.clone();
        let direct = control.is_none().then_some(address);
        let permission = features.clone();
        tokio::task::spawn_local(async move {
            responder.run(channel, id, peer, direct, selected_console, (events, permission)).await;
        })
    });
    let mut driver = Box::pin(driver.run());
    let portal_revoked = async {
        #[cfg(all(target_os = "linux", any(feature = "screen", feature = "input")))]
        if let Some(mut closed) = portal_closed {
            let _ = closed.wait_for(|closed| *closed).await;
            return;
        }
        std::future::pending::<()>().await;
    };
    tokio::pin!(portal_revoked);
    let local_terminated = terminated(directive_sender.subscribe());
    tokio::pin!(local_terminated);
    let terminated = terminated(directive);
    tokio::pin!(terminated);
    let mut removed_virtual_display = None;
    let mut ended_match_window = 0;
    let mut ended_app_view = 0;
    let mut network_stats = (initial_path, traffic.bytes_sent(), traffic.bytes_received());
    let traffic_period = std::time::Duration::from_secs(2);
    let mut traffic_tick = tokio::time::interval_at(tokio::time::Instant::now() + traffic_period, traffic_period);
    traffic_tick.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
    let result = loop {
        tokio::select! {
            _ = &mut report, if reporting => reporting = false,
            _ = async { let _ = end_log.state.wait_for(|end| *end != SessionEnd::Open).await; }, if end_log.session_id.is_some() => {
                // Log transport termination even if restoring the desktop takes longer.
                end_log.finish("network");
            }
            _ = async {
                let changed = async {
                    if let Some(status) = &mut path_status && status.wait_for(|status| {
                        *SessionPath::from_preference(status.preference, status.metrics.kind) != network_stats.0
                    }).await.is_ok() {
                        return;
                    }
                    std::future::pending::<()>().await;
                };
                tokio::select! { _ = traffic_tick.tick() => {}, _ = changed => {} }
            } => {
                let path = path_status.as_ref().map_or(initial_path, |status| {
                    let status = status.borrow();
                    *SessionPath::from_preference(status.preference, status.metrics.kind)
                });
                let sample = (path, traffic.bytes_sent(), traffic.bytes_received());
                if sample != network_stats {
                    network_stats = sample;
                    let (path, bytes_sent, bytes_received) = sample;
                    let _ = callbacks.events.send(HostEvent::SessionTraffic { session_id: session_id.clone(), path, bytes_sent, bytes_received });
                }
            }
            _ = async {
                #[cfg(feature = "screen")]
                if let Some(camera) = &mut camera {
                    let _ = camera.changed().await;
                    let state = *camera.borrow_and_update();
                    let _ = callbacks.events.send(HostEvent::Camera { session_id: session_id.clone(), state });
                    return;
                }
                std::future::pending::<()>().await
            } => {}
            _ = async {
                #[cfg(feature = "audio")]
                if let Some(voice) = &mut voice {
                    let _ = voice.changed().await;
                    let state = *voice.borrow_and_update();
                    let _ = callbacks.events.send(HostEvent::Voice { session_id: session_id.clone(), state });
                    return;
                }
                std::future::pending::<()>().await
            } => {}
            result = async {
                tokio::select! {
                    biased;
                    _ = &mut portal_revoked => None,
                    result = &mut driver => Some(result),
                }
            } => {
                if let Some(result) = result { break result.map(|_| ()).map_err(Error::from); }
                tracing::info!(%session_id, "Wayland desktop portal ended screen sharing");
                let _ = callbacks.events.send(HostEvent::Error("The Wayland desktop portal ended screen sharing".into()));
                handle.close(kd_proto::v1::CloseReason::PermissionDenied).await?;
                break driver.await.map(|_| ()).map_err(Error::from);
            }
            _ = stopped.changed() => { handle.close(kd_proto::v1::CloseReason::HostShutdown).await?; break driver.await.map(|_| ()).map_err(Error::from); }
            Ok(_) = switch_cancelled.wait_for(|cancelled| *cancelled) => { handle.close(kd_proto::v1::CloseReason::Normal).await?; break driver.await.map(|_| ()).map_err(Error::from); }
            reason = &mut local_terminated => {
                let by = directive_sender.borrow().disconnected_by.clone();
                match by {
                    Some(name) => handle.disconnect_by(name).await?,
                    None => handle.close(reason).await?,
                }
                break driver.await.map(|_| ()).map_err(Error::from);
            }
            reason = &mut terminated => { handle.close(reason).await?; break driver.await.map(|_| ()).map_err(Error::from); }
            _ = &mut agent_expired => { handle.close(kd_proto::v1::CloseReason::EndedByPolicy).await?; break driver.await.map(|_| ()).map_err(Error::from); }
            _ = &mut agent_disabled => { handle.close(kd_proto::v1::CloseReason::EndedByPolicy).await?; break driver.await.map(|_| ()).map_err(Error::from); }
            change = local_permissions.changed() => {
                if change.is_err() { continue; }
                let directive = local_permissions.borrow_and_update().clone();
                if directive.remove_virtual_display != removed_virtual_display {
                    removed_virtual_display = directive.remove_virtual_display;
                    if let Some(id) = removed_virtual_display { handle.remove_virtual_display(id).await?; }
                }
                if directive.end_match_window != ended_match_window {
                    ended_match_window = directive.end_match_window;
                    handle.end_match_window().await?;
                }
                if directive.end_app_view != ended_app_view {
                    ended_app_view = directive.end_app_view;
                    handle.end_app_view().await?;
                }
                if let Some(grants) = directive.permissions {
                    desired = grants;
                    record.authorization.permissions.clone_from(&desired);
                }
                let allowed = policy.borrow().permissions.clone();
                let grants = desired.iter().copied().filter(|p| ceiling.contains(p) && requested.contains(p) && allowed.contains(p) && (*p != Permission::Agent || agent_verified) && scope_permissions.as_ref().is_none_or(|scopes| scopes.contains(p)) && (!agent_verified || ceiling.contains(p) && desired.contains(&Permission::Agent) && allowed.contains(&Permission::Agent))).collect();
                handle.set_permissions(grants).await?;
            }
            change = security.changed() => {
                if change.is_err() { continue; }
                let updated = security.borrow_and_update().clone();
                #[cfg(feature = "screen")]
                if let Some((camera, _)) = &camera_limits { camera.send_replace(camera_policy(&policy.borrow(), &updated)); }
                #[cfg(feature = "recording")]
                if recording_settings != (updated.auto_record, updated.recording_directory.clone()) {
                    handle.set_recording(crate::host_security::recording(node, &updated).await?).await?;
                    recording_settings = (updated.auto_record, updated.recording_directory.clone());
                }
                if !updated.allows(source_ip) { handle.close(kd_proto::v1::CloseReason::EndedByPolicy).await?; break driver.await.map(|_| ()).map_err(Error::from); }
                handle.set_idle_timeout(crate::policy::stricter_idle(updated.idle_disconnect_minutes, policy.borrow().idle_disconnect_minutes)).await?;
                #[cfg(feature = "assist")]
                callbacks.update_presence();
            }
            change = policy.changed() => {
                if change.is_err() { continue; }
                let updated = policy.borrow_and_update().clone();
                #[cfg(feature = "screen")]
                if let Some((camera, _)) = &camera_limits { camera.send_replace(camera_policy(&updated, &security.borrow())); }
                handle.set_idle_timeout(crate::policy::stricter_idle(security.borrow().idle_disconnect_minutes, updated.idle_disconnect_minutes)).await?;
                if updated.recording_required && !recording_required { handle.close(kd_proto::v1::CloseReason::EndedByPolicy).await?; break driver.await.map(|_| ()).map_err(Error::from); }
                let grants = desired.iter().copied().filter(|p| ceiling.contains(p) && requested.contains(p) && updated.permissions.contains(p) && (*p != Permission::Agent || agent_verified) && scope_permissions.as_ref().is_none_or(|scopes| scopes.contains(p)) && (!agent_verified || ceiling.contains(p) && desired.contains(&Permission::Agent) && updated.permissions.contains(&Permission::Agent))).collect();
                handle.set_permissions(grants).await?;
            }
            event = runtime_events.recv() => match event {
                Ok(kd_session::runtime::SessionEvent::Activity(kind)) => { let _ = callbacks.events.send(HostEvent::Activity { session_id: session_id.clone(), kind, at: std::time::SystemTime::now() }); }
                #[cfg(feature = "assist")]
                Ok(kd_session::runtime::SessionEvent::Permissions(grants)) => callbacks.presence.borrow_mut().start(&session_id, grants.contains(&Permission::Input)),
                _ => {}
            },
            status = async {
                if let Some(state) = &mut annotation_state {
                    state.changed().await.ok()?;
                    Some(*state.borrow_and_update())
                } else {
                    std::future::pending().await
                }
            } => {
                if let Some(status) = status {
                    let _ = callbacks.events.send(HostEvent::Annotation { session_id: session_id.clone(), status });
                } else {
                    annotation_state = None;
                }
            }
            event = events.recv() => match event {
                Ok(crate::FeatureEvent::Chat(text)) => { let _ = callbacks.events.send(HostEvent::Chat { session_id: session_id.clone(), text }); }
                Ok(crate::FeatureEvent::Error(error)) => {
                    tracing::warn!(%session_id, %error, "host session feature failed");
                    let _ = callbacks.events.send(HostEvent::Error(error));
                }
                _ => {},
            }
        }
    };
    if let Some(task) = switch_task {
        let _ = task.await;
    }
    result
    }.await;
    end_log.finish(if result.is_err() {
        "internal_error"
    } else {
        "unknown"
    });
    let server_id = hosted
        .server_id
        .lock()
        .expect("server session ID poisoned")
        .clone();
    let first_id = hosted.first_id.clone();
    drop(hosted);
    if let Some(server_id) = server_id {
        let control = match control {
            Some(control) => Some(control),
            None => node.control.lock().await.clone(),
        };
        let last_path = match last_path.map(|status| status.borrow().preference) {
            Some(kd_session::runtime::PathPreference::Relay) => "relay",
            Some(_) => "direct",
            None => path,
        };
        // A relay that took over the session has its own record. The first one stayed open for
        // administrators to find the session by.
        let first = first_id.filter(|id| *id != server_id).map(|id| (id, path));
        for (session_id, path) in first.into_iter().chain([(server_id, last_path)]) {
            if let Some(control) = &control
                && let Err(error) = control
                    .report_session(kd_proto::v1::SessionReport {
                        session_id,
                        ended: true,
                        path: path.into(),
                        bytes: traffic.total_bytes().min(i64::MAX as u64),
                        ..Default::default()
                    })
                    .await
            {
                tracing::debug!(%error, "session end report unavailable");
            }
        }
    }
    result
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{ConnectConfig, NodeConfig};

    #[cfg(feature = "assist")]
    #[tokio::test]
    async fn managed_controller_does_not_advertise_while_waiting_for_the_service() {
        let dir = tempfile::tempdir().unwrap();
        let node = Node::new(NodeConfig {
            data_dir: Some(dir.path().to_owned()),
            server: Some(String::new()),
            listen: "127.0.0.1:0".parse().unwrap(),
            ..Default::default()
        })
        .unwrap();
        node.mark_near_service_managed();
        node.update_lan_advertisement(Some(true)).unwrap();
        assert!(node.lan.lock().unwrap().advertisement.is_none());
    }

    #[tokio::test]
    async fn retry_reason_tracks_the_last_registration_refusal_until_success() {
        use kd_proto::v1::RegisterStatus;
        use kd_rendezvous::Error::{Disconnected, RegistrationRejected};
        use tokio::sync::mpsc;

        let directory = tempfile::tempdir().unwrap();
        let node = Node::new(NodeConfig {
            data_dir: Some(directory.path().into()),
            server: Some(String::new()),
            listen: "127.0.0.1:0".parse().unwrap(),
            ..Default::default()
        })
        .unwrap();
        let (status, mut updates) = watch::channel(HostServerStatus::Offline);
        let (attempt, mut attempted) = mpsc::channel(1);
        let (finish, mut finished) = mpsc::channel(1);
        let mut results = [
            Err(RegistrationRejected(RegisterStatus::RateLimited).into()),
            Err(Disconnected.into()),
            Ok(()),
        ]
        .into_iter();

        let retry = async {
            retry_registration(
                &node,
                RegistrationRejected(RegisterStatus::Blocked).into(),
                &status,
                async || {
                    attempt.send(()).await.unwrap();
                    finished.recv().await.unwrap();
                    results.next().unwrap()
                },
            )
            .await;
            node.publish_registration_status(&status, HostServerStatus::Online, None);
        };
        let verify = async {
            for reason in [Some("blocked"), Some("rate_limited"), None] {
                drop(
                    updates
                        .wait_for(|status| {
                            matches!(status, HostServerStatus::Connecting { retry_at: Some(_) })
                        })
                        .await
                        .unwrap(),
                );
                assert_eq!(node.registration_retry_reason(), reason);
                node.reconnect_server();
                attempted.recv().await.unwrap();
                assert!(matches!(
                    *updates.borrow(),
                    HostServerStatus::Connecting { retry_at: None }
                ));
                assert_eq!(node.registration_retry_reason(), reason);
                finish.send(()).await.unwrap();
            }
        };
        tokio::time::timeout(Duration::from_secs(4), async {
            tokio::join!(retry, verify)
        })
        .await
        .unwrap();
        assert!(matches!(*updates.borrow(), HostServerStatus::Online));
        assert_eq!(node.registration_retry_reason(), None);
    }

    #[test]
    fn fixed_password_protection_expires_at_twenty_four_hours() {
        let day = Duration::from_secs(24 * 60 * 60);
        let now = SystemTime::UNIX_EPOCH + day * 2;
        assert!(!fixed_password_is_recent(None, now));
        assert!(fixed_password_is_recent(Some(now), now));
        // Windows keeps SystemTime in 100 ns steps, so use a step every platform keeps.
        let step = Duration::from_millis(1);
        assert!(fixed_password_is_recent(Some(now - day + step), now));
        assert!(!fixed_password_is_recent(Some(now - day), now));
        assert!(!fixed_password_is_recent(Some(now - day - step), now));
        assert!(fixed_password_is_recent(
            Some(now + Duration::from_secs(1)),
            now
        ));
    }

    #[tokio::test]
    async fn fixed_password_age_and_local_preference_survive_restart() {
        tokio::task::LocalSet::new()
            .run_until(async {
                let root = tempfile::tempdir().unwrap();
                let open = |name| {
                    Node::new(NodeConfig {
                        data_dir: Some(root.path().join(name)),
                        server: Some(String::new()),
                        listen: "127.0.0.1:0".parse().unwrap(),
                        ..Default::default()
                    })
                    .unwrap()
                };
                let config = || HostConfig {
                    approval: Approval::Mode(ApprovalMode::FixedPasswordDirect),
                    pattern: true,
                    ..Default::default()
                };
                let fixed = "example fixed password";
                let device = open("device");
                device.set_password(Some(fixed.into())).unwrap();
                let set_at = device.policy.lock().unwrap().fixed_password_set_at.unwrap();
                drop(device);

                let device = open("device");
                assert_eq!(
                    device.policy.lock().unwrap().fixed_password_set_at,
                    Some(set_at)
                );
                assert!(device.stored_host_security().fraud_warnings);
                let mut host = device.host(config()).await.unwrap();
                host.set_host_security(crate::HostSecuritySettings {
                    fraud_warnings: false,
                    ..host.host_security()
                })
                .unwrap();
                host.stop().await.unwrap();
                drop(host);
                drop(device);

                let device = open("device");
                assert!(!device.stored_host_security().fraud_warnings);
                {
                    let mut state = device.state.lock().unwrap();
                    state.settings.host_security.fraud_warnings = true;
                    state.settings.fixed_password.as_mut().unwrap().set_at =
                        Some(SystemTime::UNIX_EPOCH);
                    state.save().unwrap();
                }
                drop(device);

                let device = open("device");
                let mut host = device.host(config()).await.unwrap();
                let viewer = open("viewer");
                let connect = viewer.connect_direct(
                    device.local_addr().unwrap(),
                    None,
                    ConnectConfig {
                        password: Some(fixed.into()),
                        permissions: vec![Permission::Chat],
                        ..Default::default()
                    },
                );
                tokio::pin!(connect);
                let mut session = tokio::time::timeout(Duration::from_secs(10), async {
                    loop {
                        tokio::select! {
                            result = &mut connect => break result.unwrap(),
                            event = host.next_event() => assert!(!matches!(
                                event.unwrap(), HostEvent::ConnectionRequest(_)
                            )),
                        }
                    }
                })
                .await
                .unwrap();
                session.close().await.unwrap();

                host.set_password(Some("replacement fixed password".into()))
                    .unwrap();
                assert!(fixed_password_is_recent(
                    device.policy.lock().unwrap().fixed_password_set_at,
                    SystemTime::now()
                ));
                host.set_password(None).unwrap();
                assert!(
                    device
                        .policy
                        .lock()
                        .unwrap()
                        .fixed_password_set_at
                        .is_none()
                );
                assert!(
                    device
                        .state
                        .lock()
                        .unwrap()
                        .settings
                        .fixed_password
                        .is_none()
                );
                host.stop().await.unwrap();
            })
            .await;
    }

    #[tokio::test]
    async fn keeps_the_original_link_alive_during_desktop_setup() {
        tokio::time::timeout(
            Duration::from_secs(40),
            tokio::task::LocalSet::new().run_until(async {
                let root = tempfile::tempdir().unwrap();
                let node = |directory| {
                    Node::new(NodeConfig {
                        data_dir: Some(root.path().join(directory)),
                        server: Some(String::new()),
                        listen: "127.0.0.1:0".parse().unwrap(),
                        ..Default::default()
                    })
                    .unwrap()
                };
                let device = node("host");
                let viewer = node("viewer");
                let (release, ready) = watch::channel(false);
                let desktop = ServiceDesktop {
                    state: Rc::new(|| (1, ServiceDesktopAccess::Interactive)),
                    open: Rc::new(move |epoch| {
                        assert_eq!(epoch, 1);
                        let mut ready = ready.clone();
                        Box::pin(async move {
                            ready.wait_for(|ready| *ready).await.unwrap();
                            Ok(ServiceDesktopResources {
                                desktop: pattern_resources()?,
                                clipboard: None,
                                #[cfg(feature = "audio")]
                                audio: kd_session::runtime::FeatureOptions::default().audio,
                                #[cfg(feature = "audio")]
                                audio_available: false,
                            })
                        })
                    }),
                };
                let mut host = device
                    .start_service_host(
                        HostConfig {
                            approval: Approval::Prompt,
                            pattern: true,
                            ..Default::default()
                        },
                        desktop,
                        12,
                    )
                    .await
                    .unwrap();
                let address = device.local_addr().unwrap();
                let key = device.public_key();
                let connecting = tokio::task::spawn_local(async move {
                    viewer
                        .connect_direct(
                            address,
                            Some(key),
                            ConnectConfig {
                                permissions: vec![Permission::Chat],
                                ..Default::default()
                            },
                        )
                        .await
                });
                loop {
                    if let HostEvent::ConnectionRequest(request) = host.next_event().await.unwrap()
                    {
                        assert!(host.approve(request.request_id, true));
                        break;
                    }
                }
                let mut remote = connecting.await.unwrap().unwrap();
                let generation = remote.take_diagnostics().unwrap().path_generation;
                let received = remote.statistics().bytes_received;
                for _ in 0..20 {
                    tokio::time::sleep(Duration::from_secs(1)).await;
                    assert_eq!(remote.link_status().health, crate::LinkHealth::Good);
                }
                assert!(remote.statistics().bytes_received > received);
                assert_eq!(
                    remote.take_diagnostics().unwrap().path_generation,
                    generation
                );
                release.send_replace(true);
                remote.send_chat("desktop ready").await.unwrap();
                assert_eq!(remote.recv_chat().await.unwrap(), "desktop ready");
                remote.close().await.unwrap();
                host.stop().await.unwrap();
            }),
        )
        .await
        .expect("desktop setup or link test timed out");
    }

    #[tokio::test]
    async fn disconnect_withdraws_approval_and_invalidates_a_late_answer() {
        tokio::task::LocalSet::new()
            .run_until(async {
                let root = tempfile::tempdir().unwrap();
                let node = |directory| {
                    Node::new(NodeConfig {
                        data_dir: Some(root.path().join(directory)),
                        server: Some(String::new()),
                        listen: "127.0.0.1:0".parse().unwrap(),
                        ..Default::default()
                    })
                    .unwrap()
                };
                let device = node("host");
                let mut host = device
                    .host(HostConfig {
                        approval: Approval::Prompt,
                        pattern: true,
                        ..Default::default()
                    })
                    .await
                    .unwrap();
                let viewer = node("viewer");
                let connecting = tokio::task::spawn_local(async move {
                    viewer
                        .connect_direct(
                            device.local_addr().unwrap(),
                            Some(device.public_key()),
                            ConnectConfig {
                                permissions: vec![Permission::Chat],
                                ..Default::default()
                            },
                        )
                        .await
                });
                let request = tokio::time::timeout(Duration::from_secs(5), async {
                    loop {
                        if let HostEvent::ConnectionRequest(request) =
                            host.next_event().await.unwrap()
                        {
                            break request;
                        }
                    }
                })
                .await
                .unwrap();
                assert!(host.approval_permissions(request.request_id).is_some());
                connecting.abort();
                assert!(connecting.await.is_err_and(|error| error.is_cancelled()));
                tokio::time::timeout(Duration::from_secs(2), async {
                    request.closed().await;
                    loop {
                        match host.next_event().await.unwrap() {
                            HostEvent::ConnectionRequestClosed { request_id }
                                if request_id == request.request_id =>
                            {
                                break;
                            }
                            HostEvent::SessionStarted { .. } => {
                                panic!("a cancelled request started a session")
                            }
                            _ => {}
                        }
                    }
                })
                .await
                .expect("withdrawal must arrive before the approval timeout");
                assert!(host.approval_permissions(request.request_id).is_none());
                assert!(!host.approve(request.request_id, true));
                host.stop().await.unwrap();
            })
            .await;
    }

    #[tokio::test]
    async fn approval_timeout_removes_request_and_preserves_host() {
        tokio::task::LocalSet::new()
            .run_until(async {
                let root = tempfile::tempdir().unwrap();
                let node = Node::new(NodeConfig {
                    data_dir: Some(root.path().join("host")),
                    server: Some(String::new()),
                    listen: "127.0.0.1:0".parse().unwrap(),
                    ..Default::default()
                })
                .unwrap();
                let mut host = node
                    .host(HostConfig {
                        approval: Approval::Prompt,
                        pattern: true,
                        policy: crate::HostPolicy {
                            permissions: vec![Permission::Chat],
                            ..Default::default()
                        },
                        ..Default::default()
                    })
                    .await
                    .unwrap();
                node.policy.lock().unwrap().approval_timeout = Duration::from_secs(3);
                let viewer = Node::new(NodeConfig {
                    data_dir: Some(root.path().join("viewer")),
                    server: Some(String::new()),
                    ..Default::default()
                })
                .unwrap();
                let address = node.local_addr().unwrap();
                let key = node.public_key();
                let remote = viewer.clone();
                let connecting = tokio::task::spawn_local(async move {
                    remote
                        .connect_direct(
                            address,
                            Some(key),
                            ConnectConfig {
                                permissions: vec![Permission::Chat],
                                ..Default::default()
                            },
                        )
                        .await
                });
                let request = loop {
                    if let HostEvent::ConnectionRequest(request) = host.next_event().await.unwrap()
                    {
                        break request;
                    }
                };
                tokio::time::pause();
                assert_eq!(request.requested_permissions, vec![Permission::Chat]);
                assert_eq!(
                    host.approval_permissions(request.request_id),
                    Some(vec![Permission::Chat])
                );
                tokio::time::advance(Duration::from_secs(3)).await;
                tokio::time::resume();
                let result = tokio::time::timeout(Duration::from_secs(3), connecting)
                    .await
                    .unwrap()
                    .unwrap();
                assert!(result.is_err());
                assert!(host.approval_permissions(request.request_id).is_none());
                assert!(!host.approve(request.request_id, true));
                node.policy.lock().unwrap().approval_timeout = Duration::from_secs(3);
                let connecting = tokio::task::spawn_local(async move {
                    viewer
                        .connect_direct(
                            address,
                            Some(key),
                            ConnectConfig {
                                permissions: vec![Permission::Chat],
                                ..Default::default()
                            },
                        )
                        .await
                });
                let request = loop {
                    if let HostEvent::ConnectionRequest(request) = host.next_event().await.unwrap()
                    {
                        break request;
                    }
                };
                assert!(host.approve_permissions(request.request_id, Some(vec![Permission::Chat])));
                let mut remote = connecting.await.unwrap().unwrap();
                remote.send_chat("after approval timeout").await.unwrap();
                assert_eq!(remote.recv_chat().await.unwrap(), "after approval timeout");
                remote.close().await.unwrap();
                host.set_password(Some("fixed example password".into()))
                    .unwrap();
                let password = host.refresh_one_time_password().unwrap();
                let viewer = Node::new(NodeConfig {
                    data_dir: Some(root.path().join("password-viewer")),
                    server: Some(String::new()),
                    ..Default::default()
                })
                .unwrap();
                let connecting = tokio::task::spawn_local(async move {
                    viewer
                        .connect_direct(
                            address,
                            Some(key),
                            ConnectConfig {
                                password: Some(password),
                                permissions: vec![Permission::Chat],
                                ..Default::default()
                            },
                        )
                        .await
                });
                let request = loop {
                    if let HostEvent::ConnectionRequest(request) = host.next_event().await.unwrap()
                    {
                        break request;
                    }
                };
                host.approve(request.request_id, true);
                let mut remote = connecting.await.unwrap().unwrap();
                remote.send_chat("one-time direct password").await.unwrap();
                assert_eq!(
                    remote.recv_chat().await.unwrap(),
                    "one-time direct password"
                );
                remote.close().await.unwrap();
                host.stop().await.unwrap();
            })
            .await;
    }
}
