//! Stable application-facing APIs for the connection core.
#![doc = include_str!("../README.md")]
#![deny(missing_docs)]

#[cfg(feature = "assist")]
use std::time::{Duration, Instant};
use std::{future::Future, net::SocketAddr, path::PathBuf, sync::Arc};

pub mod account;
#[cfg(feature = "agent")]
mod agent;
pub mod embedding;
mod http_api;
mod token_store;
#[cfg(feature = "agent")]
pub use agent::AgentClient;
pub use kd_core::agent::{ExecOptions, ExecResult};
#[cfg(feature = "agent")]
pub use kd_core::{AgentEvent, AgentPolicy, AgentReply, AgentStatus};
#[cfg(feature = "agent")]
pub use kd_core::{
    CollaborationChanges, ControlMode, GroupChat, GroupChatJoined, GroupChatMessage,
    GroupChatUpdate, HostCollaborationEvent, HostCollaborationHandle, HostCollaborationState,
    HostControl, HostGroupChat, HostGroupChatMessage, Participant, ParticipantKind, PresenceEvent,
    PresenceEventKind, PresencePoint, PresencePointer, PresenceState, SessionCollaboration,
    SharedAction,
};
mod ffi;
mod handles;
pub mod permissions;
pub mod updates;
/// Optional host assistance resources.
pub type AssistanceOptions = kd_core::AssistanceOptions;
#[cfg(feature = "unstable-internal")]
pub use handles::DecodedVideoFrames;
pub use handles::{
    DisplayFrameReceiver, HostHandle, RemoteSession, VideoFrame, WindowsSessionControl, frame_bgra,
};
pub use kd_core::ClipboardState;
pub use kd_core::WorkspaceAdjustment;
#[cfg(feature = "workspace")]
pub use kd_core::{
    Workspace, WorkspaceAction, WorkspaceCapability, WorkspaceCaptureMode, WorkspaceCatalog,
    WorkspaceEmpty, WorkspaceOrientation, WorkspaceQuit, WorkspaceReply, WorkspaceScreen,
    WorkspaceScreenshotDestination, WorkspaceStatus, WorkspaceTarget, WorkspaceWindow,
    WorkspaceZoomRequest, WorkspaceZoomState,
};

#[cfg(feature = "files")]
pub use kd_core::AppViewRemoteFiles;
pub use kd_core::internal::kd_proto::v1::{
    AppViewWindowCatalog, AppViewWindowChoice, AppViewWindowPresence, AppViewWindowSelection,
    AppViewWindowSubscription, TunnelStatus,
};
#[cfg(target_os = "windows")]
pub use kd_core::start_file_drag;
pub use kd_core::{
    ActivityKind, AnnotationPoint, AnnotationReader, AnnotationSender, AnnotationStatus,
    AnnotationStroke, AnnotationStyle, AnnotationSubscription, AnnotationTool, AnnotationUpdate,
    Approval, ApprovalMode, ApprovalRequest, BuildConfig, Clipboard, ClipboardContent,
    ClipboardError, ClipboardEvent, ClipboardEvents, ClipboardSnapshot, ConflictPolicy,
    ConnectDelegate, ConnectionPath, CursorSnapshot, DirectRoute, Direction, Display, DisplayList,
    EffectiveHostPolicy, FeatureError, FeatureEvent, FeatureHandle, FileContentProvider,
    FileDescriptor, FileEntry, FileErrorCode, FileKind, FileTransfer, HostEvent, HostInputIssue,
    HostPolicy, HostRejection, HostRejectionReason, HostSecuritySettings, InputEvent,
    InputMethodMode, InputSource, KeyMode, KeyState, LinkHealth, LinkStatus, MomentumPhase,
    MouseButtonKind, PeerInfo, Permission, Platform, PortForward, ProxyConfig, ProxyError,
    QualityPreset, QualityRequest, Registration, ScrollPhase, ServerTrust, SessionApproval,
    SessionEvent, SessionPath, SettingsLockState, Statistics, TaskId, Terminal, TerminalEvent,
    TransferEvent, TransferJob, TransferProgress, TransferState, WheelUnit, available_permissions,
    build_config,
};
pub use kd_core::{
    AppViewBadge, AppViewCaret, AppViewDisplay, AppViewDrag, AppViewDragPhase, AppViewEndReason,
    AppViewFiles, AppViewFilesAction, AppViewInstanceState, AppViewKeyMapping, AppViewNotice,
    AppViewNoticeKind, AppViewNotification, AppViewPointer, AppViewPointerAction, AppViewState,
    AppViewStatus, AppViewWindow, AppViewWindowAction, AppViewWindowKind, AppViewWindowOperation,
    AppViewWindowRect, AppViewWindows, DisplayStreamFailure, DisplayStreamStatus, MatchWindowSize,
    MatchWindowState, MatchedDisplay, MouseButton, MouseMove, MouseWheel, RemoteVirtualDisplay,
    VideoCodec, VideoCodecSwitchResult, VirtualDisplayStatus, WorkspaceApp,
};
pub use kd_core::{
    WindowsSessionCandidate, WindowsSessionConnection, WindowsSessionKind, WindowsSessionPhase,
    WindowsSessionSelection, WindowsSessionSelector, WindowsSessionStatus, WindowsSessions,
};

#[cfg(feature = "assist")]
pub use kd_core::internal::kd_session::runtime::{ElevationMode, ElevationProgress};
#[cfg(feature = "audio")]
pub use kd_core::{AssistanceError, AudioBackend, AudioCapture, NativeAudio, Playback};
#[cfg(feature = "screen")]
pub use kd_core::{
    CameraBackend, CameraDevice, CameraError, CameraHandle, CameraPhase, CameraResolution,
    CameraState, CameraStream, SyntheticCamera, VideoFrame as CameraFrame,
    frame_bgra as camera_frame_bgra,
};
#[cfg(feature = "assist")]
pub use kd_core::{
    GuestLink, GuestLinkTarget, GuestTarget, LanDevice, NativeSystem, PowerAction, PrivacyGuard,
    SystemBackend, parse_mac,
};
#[cfg(feature = "audio")]
pub use kd_core::{
    MicrophonePermission, NativeVoice, VOICE_FRAME_SAMPLES, VOICE_SAMPLE_RATE, VoiceBackend,
    VoiceEnd, VoiceFrame, VoiceHandle, VoiceIo, VoicePhase, VoicePlayback, VoiceState,
};

/// Stable errors without implementation-specific core or session types.
#[derive(Debug, thiserror::Error)]
pub enum Error {
    /// Stable settings failure with its original field diagnostic.
    #[error("{code}: {message}")]
    Settings {
        /// Machine-readable settings error.
        code: &'static str,
        /// Diagnostic naming the rejected field.
        message: String,
    },
    /// Cleartext credentials would leave the permitted local network ranges.
    #[error("insecure_transport: use HTTPS for public API endpoints")]
    InsecureTransport,
    /// The configured proxy could not carry the connection or request.
    #[error(transparent)]
    Proxy(#[from] ProxyError),
    /// No valid account session is available.
    #[error("not_signed_in: sign in to the configured server")]
    NotSignedIn,
    /// A structured HTTP API error, without server-supplied secret-bearing text.
    #[error("API request failed ({status}): {code}")]
    Api {
        /// HTTP response status.
        status: u16,
        /// Stable API error category.
        code: String,
        /// Whole seconds until a blocked request can be retried, when supplied.
        retry_after: Option<u32>,
    },
    /// The current grants do not permit this operation.
    #[error("operation is not permitted")]
    PermissionDenied,
    /// A compiled-out capability was requested.
    #[error("unsupported capability: {0}")]
    Unsupported(&'static str),
    /// The target is offline.
    #[error("peer is offline")]
    Offline,
    /// This client's configured server is unreachable.
    #[error("cannot connect to the configured server")]
    ServerUnavailable,
    /// The requested device was not found.
    #[error("peer not found")]
    NotFound,
    /// The guest link is invalid, expired or already used.
    #[error("Guest link is invalid, expired or already used. Ask the host for a new link.")]
    GuestLinkUnavailable,
    /// Password authentication failed.
    #[error("password authentication failed")]
    WrongPassword,
    /// The locally saved fixed password was rejected and removed.
    #[error("the saved password was rejected and removed")]
    SavedPasswordRejected,
    /// The local password store could not be accessed.
    #[error("could not access the saved password: {0}")]
    SavedPasswordStorage(#[source] std::io::Error),
    /// The local or remote authorization policy refused access.
    #[error("connection rejected")]
    Rejected,
    /// The remote desktop service cannot share its current desktop.
    #[error("{code}: {message}")]
    DesktopUnavailable {
        /// Stable reason code.
        code: &'static str,
        /// Diagnostic describing the remote desktop state.
        message: String,
    },
    /// The target device's registration is awaiting administrator approval.
    #[error("This device is pending approval. Ask your server administrator to approve it.")]
    PendingApproval,
    /// The server has blocked the device or its network address.
    #[error("blocked by the server")]
    Blocked,
    /// An operation exceeded its deadline.
    #[error("operation timed out")]
    Timeout,
    /// Discovery did not match the persisted server identity.
    #[error("discovered server key differs from stored pin")]
    ServerKeyMismatch,
    /// A shared connection or authentication quota was exceeded.
    #[error("rate limited")]
    RateLimited,
    /// A file or directory already exists at the destination.
    #[error("destination already exists")]
    Exists,
    /// A stored peer identity changed and was not approved.
    #[error("PEER KEY CHANGED: cached {cached}, presented {presented}")]
    PeerKeyChanged {
        /// Previously trusted fingerprint.
        cached: String,
        /// Newly presented fingerprint.
        presented: String,
    },
    /// The event consumer fell behind; refresh state before continuing.
    #[error("missed {0} events")]
    EventsLagged(u64),
    /// The host or remote session has ended.
    #[error("session closed")]
    Closed,
    /// The device does not reopen a lost session by itself. A person can still connect again.
    #[error("the session cannot be reopened: {reason}")]
    SessionNotResumable {
        /// Why the session ended, as in `RemoteSession::close_reason`.
        reason: &'static str,
        /// Display name of the controller that disconnected the session, if one did.
        disconnected_by: Option<String>,
    },
    /// No compatible decoder could keep up with the remote screen.
    #[error("video decoding failed: {0}")]
    VideoDecode(String),
    /// The host declined a virtual display operation.
    #[error("virtual display operation failed: {0:?}")]
    VirtualDisplay(VirtualDisplayStatus),
    /// The host declined a remote application operation.
    #[error("remote application failed: {0:?}")]
    AppView(AppViewStatus),
    /// Application or connection diagnostic.
    #[error("{0}")]
    Connection(String),
    /// A lower-level failure retained as an opaque standard error source.
    #[error("{0}")]
    Operation(#[source] Box<dyn std::error::Error + Send + Sync>),
}

impl From<kd_core::Error> for Error {
    fn from(error: kd_core::Error) -> Self {
        match error {
            kd_core::Error::Settings { code, message } => Self::Settings { code, message },
            kd_core::Error::Proxy(error)
            | kd_core::Error::Transport(kd_core::internal::kd_transport::Error::Proxy(error))
            | kd_core::Error::Rendezvous(kd_core::internal::kd_rendezvous::Error::Transport(
                kd_core::internal::kd_transport::Error::Proxy(error),
            )) => Self::Proxy(error),
            kd_core::Error::PeerKeyChanged { cached, presented } => {
                Self::PeerKeyChanged { cached, presented }
            }
            kd_core::Error::Closed => Self::Closed,
            kd_core::Error::SavedPasswordRejected => Self::SavedPasswordRejected,
            kd_core::Error::SavedPasswordStorage(error) => Self::SavedPasswordStorage(error),
            kd_core::Error::Offline => Self::Offline,
            kd_core::Error::Session(error) => error.into(),
            kd_core::Error::Assistance(error) => error.into(),
            kd_core::Error::Rendezvous(error) => {
                use kd_core::internal::{
                    kd_proto::v1::{ConnectErrorCode, RegisterStatus},
                    kd_rendezvous::Error as Rendezvous,
                };
                match &error {
                    kd_core::internal::kd_rendezvous::Error::ServerKeyMismatch => {
                        Self::ServerKeyMismatch
                    }
                    Rendezvous::ConnectRejected(code) => match code {
                        ConnectErrorCode::Offline => Self::Offline,
                        ConnectErrorCode::NotFound => Self::NotFound,
                        ConnectErrorCode::Rejected => Self::Rejected,
                        ConnectErrorCode::PendingApproval => Self::PendingApproval,
                        ConnectErrorCode::Blocked => Self::Blocked,
                        ConnectErrorCode::RateLimited => Self::RateLimited,
                        _ => Self::Operation(Box::new(error)),
                    },
                    kd_core::internal::kd_rendezvous::Error::Timeout => Self::Timeout,
                    kd_core::internal::kd_rendezvous::Error::Disconnected => {
                        Self::ServerUnavailable
                    }
                    kd_core::internal::kd_rendezvous::Error::Http(error)
                        if error.is_connect() || error.is_timeout() =>
                    {
                        Self::ServerUnavailable
                    }
                    Rendezvous::RegistrationRejected(RegisterStatus::Blocked) => Self::Blocked,
                    Rendezvous::RegistrationRejected(RegisterStatus::RateLimited) => {
                        Self::RateLimited
                    }
                    Rendezvous::RegistrationRejected(_) => Self::Rejected,
                    _ => Self::Operation(Box::new(error)),
                }
            }
            error => Self::Operation(Box::new(error)),
        }
    }
}
impl From<FeatureError> for Error {
    fn from(error: FeatureError) -> Self {
        use kd_core::internal::{kd_proto::v1::CloseReason, kd_session::runtime::SessionEnd};
        match error {
            FeatureError::Assistance(error) => error.into(),
            FeatureError::Unsupported(capability) => Self::Unsupported(capability),
            FeatureError::PermissionDenied => Self::PermissionDenied,
            FeatureError::Timeout
            | FeatureError::Authentication(kd_core::internal::kd_proto::v1::AuthStatus::TimedOut) => {
                Self::Timeout
            }
            FeatureError::Authentication(
                kd_core::internal::kd_proto::v1::AuthStatus::InvalidCredentials
                | kd_core::internal::kd_proto::v1::AuthStatus::UnsupportedMethod,
            )
            | FeatureError::Crypto(kd_core::internal::kd_crypto::Error::AuthenticationFailed) => {
                Self::WrongPassword
            }
            FeatureError::Authentication(kd_core::internal::kd_proto::v1::AuthStatus::Denied) => {
                Self::Rejected
            }
            FeatureError::DesktopUnavailable(reason) => Self::DesktopUnavailable {
                code: reason.code(),
                message: reason.to_string(),
            },
            FeatureError::Authentication(
                kd_core::internal::kd_proto::v1::AuthStatus::RateLimited,
            )
            | FeatureError::Crypto(kd_core::internal::kd_crypto::Error::RateLimited)
            | FeatureError::RateLimited
            | FeatureError::QueueFull => Self::RateLimited,
            FeatureError::Closed => Self::Closed,
            FeatureError::SessionNotResumable(end) => {
                let end = SessionEnd::from(&end);
                Self::SessionNotResumable {
                    reason: match &end {
                        SessionEnd::Closed(CloseReason::AuthFailed | CloseReason::Unspecified) => {
                            "peer_session_lost"
                        }
                        end => end.code(),
                    },
                    disconnected_by: match end {
                        SessionEnd::DisconnectedBy(name) => Some(name),
                        _ => None,
                    },
                }
            }
            FeatureError::VideoDecode(reason) => Self::VideoDecode(reason),
            FeatureError::VirtualDisplay(status) => Self::VirtualDisplay(status),
            FeatureError::AppView(status) => Self::AppView(status),
            FeatureError::File(error) if error.code() == FileErrorCode::PermissionDenied => {
                Self::PermissionDenied
            }
            FeatureError::File(error) if error.code() == FileErrorCode::AlreadyExists => {
                Self::Exists
            }
            error => Self::Operation(Box::new(error)),
        }
    }
}

impl From<kd_core::AssistanceError> for Error {
    fn from(error: kd_core::AssistanceError) -> Self {
        match error {
            kd_core::AssistanceError::Unsupported(capability) => Self::Unsupported(capability),
            error => Self::Operation(Box::new(error)),
        }
    }
}
impl From<std::io::Error> for Error {
    fn from(error: std::io::Error) -> Self {
        Self::Operation(Box::new(error))
    }
}

/// Result of an SDK operation.
pub type Result<T> = std::result::Result<T, Error>;

/// Resolves environment overrides and the platform data directory.
pub fn default_data_dir(service: bool) -> Result<PathBuf> {
    Ok(kd_core::default_data_dir(service)?)
}

/// Whether a physical W3C code has a defined HID mapping.
pub fn is_physical_key_supported(code: &str) -> bool {
    kd_core::is_physical_key_supported(code)
}

/// Validates a server Ed25519 identity and returns its display fingerprint.
pub fn server_fingerprint(key: [u8; 32]) -> Result<String> {
    kd_core::internal::kd_crypto::PublicIdentity::from_bytes(key)
        .map(|identity| identity.fingerprint())
        .map_err(|error| kd_core::Error::from(error).into())
}

/// Looks up a W3C physical key code for one USB HID usage.
pub fn physical_key_from_hid(usage: u32) -> Option<&'static str> {
    use kd_core::internal::kd_input::mapping::{HidUsage, hid_to_code};
    hid_to_code(HidUsage(usage))
}

/// Viewer authentication, permissions and connection policy.
#[derive(Clone)]
pub struct ConnectOptions {
    /// Account display name, when the application has a signed-in account.
    pub account_display_name: Option<String>,
    /// Advertises a command-line controller.
    pub command_line: bool,
    /// Suppresses presence negotiation for a compatibility test.
    pub legacy_presence: bool,
    /// Password supplied to the encrypted PAKE exchange.
    pub password: Option<String>,
    /// Selects direct, relay, or an automatic race.
    pub path: ConnectionPath,
    /// Explicitly permits updating a changed cached peer key.
    pub accept_new_key: bool,
    /// Requested authorization grants.
    pub permissions: Vec<Permission>,
    /// SAS and identity-change presentation callback.
    pub delegate: Option<std::rc::Rc<dyn ConnectDelegate>>,
    /// Optional application-owned clipboard; native access otherwise starts on explicit enable.
    pub clipboard: Option<Arc<dyn Clipboard>>,
    /// Exchanges text and PNG through the feature API when no adapter was supplied.
    pub app_clipboard: bool,
    /// Where the sound of the device is played.
    #[cfg(feature = "audio")]
    pub audio: Arc<dyn AudioBackend>,
    /// Optional voice devices for this controller.
    #[cfg(feature = "audio")]
    pub voice: Option<Arc<dyn VoiceBackend>>,
    /// Optional one-use server authorization code, without bypassing host policy.
    pub connect_code: String,
    /// Prepare local WebM or MP4 recording before authentication.
    pub recording: Option<PathBuf>,
    /// Preferred decoder for this connection, or `None` for automatic negotiation.
    pub preferred_video_codec: Option<VideoCodec>,
    /// Begin with local keyboard and pointer input suppressed.
    pub view_only: bool,
    /// Uses Mac modifier positions on a non-Mac controller connected to a Mac.
    pub mac_shortcut_mapping: bool,
    /// Where the session starts composing text.
    pub input_method_mode: InputMethodMode,
    /// Selects the requested Windows session after authentication and directs local approval there.
    pub windows_session: Option<WindowsSessionSelector>,
    /// Enables the explicit desktop role-switch protocol for this connection.
    pub switch_control: bool,
    /// Use a local pointer with separate updates for movement on the remote device.
    pub cursor_follow: bool,
    /// Leave the main display unsubscribed until the viewer selects a video source.
    pub defer_display_selection: bool,
}
impl Default for ConnectOptions {
    fn default() -> Self {
        let config = kd_core::ConnectConfig::default();
        Self {
            account_display_name: config.account_display_name,
            command_line: config.command_line,
            legacy_presence: config.legacy_presence,
            password: config.password,
            path: config.path,
            accept_new_key: config.accept_new_key,
            permissions: config.permissions,
            delegate: config.delegate,
            clipboard: config.clipboard,
            app_clipboard: config.app_clipboard,
            #[cfg(feature = "audio")]
            audio: config.audio,
            #[cfg(feature = "audio")]
            voice: config.voice,
            connect_code: config.connect_code,
            recording: config.recording,
            preferred_video_codec: config.preferred_video_codec,
            view_only: config.view_only,
            mac_shortcut_mapping: config.mac_shortcut_mapping,
            input_method_mode: config.input_method_mode,
            windows_session: config.windows_session,
            switch_control: config.switch_control,
            cursor_follow: config.cursor_follow,
            defer_display_selection: config.defer_display_selection,
        }
    }
}
impl From<ConnectOptions> for kd_core::ConnectConfig {
    fn from(options: ConnectOptions) -> Self {
        Self {
            account_display_name: options.account_display_name,
            command_line: options.command_line,
            legacy_presence: options.legacy_presence,
            password: options.password,
            path: options.path,
            accept_new_key: options.accept_new_key,
            permissions: options.permissions,
            delegate: options.delegate,
            clipboard: options.clipboard,
            app_clipboard: options.app_clipboard,
            #[cfg(feature = "audio")]
            audio: options.audio,
            #[cfg(feature = "audio")]
            voice: options.voice,
            connect_code: options.connect_code,
            recording: options.recording,
            preferred_video_codec: options.preferred_video_codec,
            view_only: options.view_only,
            mac_shortcut_mapping: options.mac_shortcut_mapping,
            input_method_mode: options.input_method_mode,
            windows_session: options.windows_session,
            switch_control: options.switch_control,
            cursor_follow: options.cursor_follow,
            defer_display_selection: options.defer_display_selection,
        }
    }
}

/// How to reach a device after its startup service returns.
#[derive(Clone, Debug)]
pub enum ReconnectTarget {
    /// A registered device ID using the configured server.
    DeviceId(String),
    /// A fixed direct UDP endpoint, pinned to the pre-restart identity.
    Direct(SocketAddr),
    /// Rediscover a device ID on the LAN and pin its proven pre-restart identity.
    Lan(String),
}

/// Stable hosting options; platform injection is an opt-in internal interface.
#[derive(Default)]
pub struct HostOptions {
    /// Explicit agent opt-in and local per-action confirmation policy.
    #[cfg(feature = "agent")]
    pub agent: AgentPolicy,
    /// Optional custom registration ID.
    pub id: Option<String>,
    /// Installs a fixed password verifier in local settings.
    pub password: Option<String>,
    /// Prints through events and refreshes a one-time password after use.
    pub one_time: bool,
    /// Local authorization decision mode.
    pub approval: Approval,
    /// Synthetic moving pattern and no-op input for headless operation.
    pub pattern: bool,
    /// Local permission, file-root and tunnel restrictions.
    pub policy: HostPolicy,
    /// Optional application-owned clipboard adapter.
    pub clipboard: Option<Arc<dyn Clipboard>>,
    /// Optional platform resources for native services and deterministic tests.
    pub assistance: AssistanceOptions,
}

/// Optional lower-level interfaces for integrations that accept API changes.
#[cfg(feature = "unstable-internal")]
pub mod unstable_internal {
    pub use crate::handles::FrameReceiver;
    #[cfg(windows)]
    pub use crate::windows_virtual_display;
    pub use kd_core::collaboration;
    pub use kd_core::internal::kd_session::runtime::SessionDiagnostics;
    pub use kd_core::{
        HostServerStatus, LocalSwitchIssuer, Node, NodeConfig, ResourceFactory, ServerTransport,
        SwitchDestination, SwitchEndpoint, SwitchEndpointAddress, SwitchError, SwitchEvent,
        SwitchInitiator, SwitchIssuer, SwitchResponder, SwitchState, SwitchTarget, internal,
        native_resources, pattern_resources, prepare_data_directory, two_display_pattern_resources,
    };
}

#[cfg(all(windows, feature = "unstable-internal"))]
pub mod windows_virtual_display;

/// Process-local authorization retained only while reconfiguring this device.
pub use kd_core::SettingsAuthorization;

/// Application-facing device handle. Construction does not contact the server.
#[derive(Clone)]
pub struct KubeDesk {
    node: Arc<kd_core::Node>,
}

impl KubeDesk {
    /// Starts the desktop viewer for a reverse session authenticated by its service.
    #[cfg(feature = "unstable-internal")]
    pub async fn adopt_switch(
        &self,
        endpoint: kd_core::SwitchEndpoint,
        service: kd_core::SwitchEndpointAddress,
    ) -> std::result::Result<RemoteSession, kd_core::SwitchError> {
        let activity = updates::session_gate()
            .enter()
            .map_err(|_| kd_core::SwitchError::Busy)?;
        Ok(RemoteSession {
            inner: self
                .node
                .adopt_switch(endpoint, service)
                .await
                .map_err(|error| kd_core::SwitchError::from_connection(&error))?,
            activity: std::sync::Mutex::new(Some(activity)),
        })
    }
    /// Establishes a reverse viewer authorized on an existing desktop session.
    #[cfg(feature = "unstable-internal")]
    pub async fn connect_switch(
        &self,
        target: kd_core::SwitchTarget,
    ) -> std::result::Result<RemoteSession, kd_core::SwitchError> {
        let activity = updates::session_gate()
            .enter()
            .map_err(|_| kd_core::SwitchError::Busy)?;
        Ok(RemoteSession {
            inner: self
                .node
                .connect_switch(target)
                .await
                .map_err(|error| kd_core::SwitchError::from_connection(&error))?,
            activity: std::sync::Mutex::new(Some(activity)),
        })
    }
    /// Accesses local core state even when a host is unavailable.
    #[cfg(feature = "unstable-internal")]
    pub fn core_node(&self) -> &kd_core::Node {
        &self.node
    }

    /// Explicit proxy used for all server traffic from this installation.
    pub fn proxy(&self) -> Option<&ProxyConfig> {
        self.node.proxy()
    }
    /// Retains the current settings unlock across a native client reconfiguration.
    pub fn settings_authorization(&self) -> Result<Option<SettingsAuthorization>> {
        Ok(self.node.settings_authorization()?)
    }
    /// Restores the original deadline for the same identity and PIN.
    pub fn resume_settings_authorization(
        &self,
        authorization: SettingsAuthorization,
    ) -> Result<()> {
        Ok(self.node.resume_settings_authorization(authorization)?)
    }
    /// Initializes server registration using the shared core lifecycle.
    pub async fn initialize(&self) -> Result<Registration> {
        Ok(self.node.initialize().await?)
    }
    /// Sets or clears the persistent fixed verifier, even while the host is stopped.
    pub fn set_password(&self, password: Option<String>) -> Result<()> {
        Ok(self.node.set_password(password)?)
    }

    /// Starts a builder with platform storage and embedded branding defaults.
    pub fn builder() -> Builder {
        Builder {
            config: kd_core::NodeConfig::default(),
        }
    }
    /// Serves desktop connections on the current local executor thread.
    pub async fn host(&self, options: HostOptions) -> Result<HostHandle> {
        Ok(HostHandle {
            inner: self.node.host(Self::host_config(options)).await?,
        })
    }

    /// Starts a host with the requested OTP length and returns its initial password.
    /// Passing `use_server = false` serves direct connections only.
    #[cfg(feature = "unstable-internal")]
    pub async fn start_host(
        &self,
        options: HostOptions,
        use_server: bool,
        otp_length: usize,
    ) -> Result<(HostHandle, Option<String>)> {
        let (inner, password) = self
            .node
            .start_host(Self::host_config(options), use_server, otp_length)
            .await?;
        Ok((HostHandle { inner }, password))
    }

    /// Serves direct connections during a server outage and registers in place.
    #[cfg(feature = "unstable-internal")]
    pub async fn start_host_retrying(
        &self,
        options: HostOptions,
        resources: Option<kd_core::ResourceFactory>,
        otp_length: usize,
    ) -> Result<(HostHandle, Option<String>)> {
        let mut config = Self::host_config(options);
        config.resources = resources;
        let (inner, password) = self.node.start_host_retrying(config, otp_length).await?;
        Ok((HostHandle { inner }, password))
    }

    fn host_config(options: HostOptions) -> kd_core::HostConfig {
        kd_core::HostConfig {
            id: options.id,
            password: options.password,
            one_time: options.one_time,
            approval: options.approval,
            approval_mode_managed: false,
            pattern: options.pattern,
            resources: None,
            windows_sessions: None,
            policy: options.policy,
            security_overrides: Default::default(),
            clipboard: options.clipboard,
            assistance: options.assistance,
            #[cfg(all(feature = "workspace", target_os = "windows"))]
            workspace_provider: None,
            #[cfg(feature = "agent")]
            agent: options.agent,
            #[cfg(feature = "agent")]
            agent_control: false,
            #[cfg(feature = "agent")]
            agent_backend: None,
        }
    }

    /// Hosts with caller-owned platform factories on the current local executor.
    #[cfg(feature = "unstable-internal")]
    pub async fn host_with_resources(
        &self,
        options: HostOptions,
        resources: kd_core::ResourceFactory,
    ) -> Result<HostHandle> {
        let inner = self
            .node
            .host(kd_core::HostConfig {
                id: options.id,
                password: options.password,
                one_time: options.one_time,
                approval: options.approval,
                approval_mode_managed: false,
                pattern: options.pattern,
                resources: Some(resources),
                windows_sessions: None,
                policy: options.policy,
                security_overrides: Default::default(),
                clipboard: options.clipboard,
                assistance: options.assistance,
                #[cfg(all(feature = "workspace", target_os = "windows"))]
                workspace_provider: None,
                #[cfg(feature = "agent")]
                agent: options.agent,
                #[cfg(feature = "agent")]
                agent_control: false,
                #[cfg(feature = "agent")]
                agent_backend: None,
            })
            .await?;
        Ok(HostHandle { inner })
    }
    /// Connects to a server-registered device ID.
    pub async fn connect(&self, id: &str, options: ConnectOptions) -> Result<RemoteSession> {
        let activity = updates::session_gate().enter()?;
        Ok(RemoteSession {
            inner: self.node.connect(id, options.into()).await?,
            activity: std::sync::Mutex::new(Some(activity)),
        })
    }
    /// Connects by device ID with local fixed-password lookup and optional saving.
    pub async fn connect_with_saved_password(
        &self,
        id: &str,
        options: ConnectOptions,
        remember: bool,
    ) -> Result<RemoteSession> {
        let activity = updates::session_gate().enter()?;
        Ok(RemoteSession {
            inner: self
                .node
                .connect_with_saved_password(id, options.into(), remember)
                .await?,
            activity: std::sync::Mutex::new(Some(activity)),
        })
    }
    /// Checks for a locally saved password for this device on the configured server.
    pub fn has_saved_password(&self, id: &str) -> Result<bool> {
        Ok(self.node.has_saved_password(id)?)
    }
    /// Forgets this device's saved password on the configured server.
    pub fn forget_password(&self, id: &str) -> Result<()> {
        Ok(self.node.forget_password(id)?)
    }
    /// Connects directly to a UDP address, optionally pinning a known device key.
    pub async fn connect_direct(
        &self,
        address: SocketAddr,
        expected_key: Option<[u8; 32]>,
        options: ConnectOptions,
    ) -> Result<RemoteSession> {
        let activity = updates::session_gate().enter()?;
        Ok(RemoteSession {
            inner: self
                .node
                .connect_direct(address, expected_key, options.into())
                .await?,
            activity: std::sync::Mutex::new(Some(activity)),
        })
    }
    /// Collects unverified LAN identity hints. Connect using `connect_lan` for authenticated TOFU.
    #[cfg(feature = "assist")]
    pub async fn discover_lan(&self, duration: std::time::Duration) -> Result<Vec<LanDevice>> {
        Ok(self.node.discover_lan(duration).await?)
    }
    /// Attempts advertised endpoints with Noise/TOFU and checks the advertised fingerprint.
    #[cfg(feature = "assist")]
    pub async fn connect_lan(
        &self,
        device: &LanDevice,
        options: ConnectOptions,
    ) -> Result<RemoteSession> {
        let mut last = Error::Connection("LAN device has no usable endpoint".into());
        for address in &device.addresses {
            match self.connect_direct(*address, None, options.clone()).await {
                Ok(mut session) => {
                    if session.peer().fingerprint != device.fingerprint
                        || session.peer().id != device.id
                    {
                        let _ = session.close().await;
                        return Err(Error::Connection(
                            "LAN hint differs from authenticated identity".into(),
                        ));
                    }
                    return Ok(session);
                }
                Err(error @ Error::PeerKeyChanged { .. }) => last = error,
                Err(
                    error @ (Error::WrongPassword
                    | Error::Rejected
                    | Error::PermissionDenied
                    | Error::DesktopUnavailable { .. }),
                ) if !matches!(last, Error::PeerKeyChanged { .. }) => last = error,
                Err(error)
                    if !matches!(
                        last,
                        Error::PeerKeyChanged { .. }
                            | Error::WrongPassword
                            | Error::Rejected
                            | Error::DesktopUnavailable { .. }
                            | Error::PermissionDenied
                    ) =>
                {
                    last = error
                }
                Err(_) => {}
            }
        }
        Err(last)
    }
    /// Stores explicit device hardware metadata, for example from a host inventory.
    #[cfg(feature = "assist")]
    pub fn remember_macs(&self, id: &str, macs: Vec<[u8; 6]>) -> Result<()> {
        Ok(self.node.remember_macs(id, macs)?)
    }
    /// Sends a local magic packet to recorded hardware addresses.
    #[cfg(feature = "assist")]
    pub async fn wake(&self, id: &str, destination: SocketAddr) -> Result<()> {
        Ok(self.node.wake(id, destination).await?)
    }
    /// Creates a scoped one-use guest link with an owner/admin API credential.
    #[cfg(feature = "assist")]
    pub async fn create_guest_link(
        &self,
        id: &str,
        token: &str,
        scopes: Vec<String>,
        ttl_seconds: u64,
    ) -> Result<GuestLink> {
        let server = self
            .node
            .server_address()
            .ok_or_else(|| Error::Connection("Guest links need a configured server".into()))?;
        let api = http_api::Api::for_desk(server, self)?;
        let value = api
            .send(
                reqwest::Method::POST,
                "integrations/sessions",
                Some(token),
                Some(
                    &serde_json::json!({"device_id":id,"scopes":scopes,"ttl_seconds":ttl_seconds}),
                ),
            )
            .await?;
        serde_json::from_value(value)
            .map_err(|_| Error::Connection("Invalid guest link response".into()))
    }
    /// Opens a one-use guest link using this handle's already selected server identity.
    #[cfg(feature = "assist")]
    pub async fn connect_guest(
        &self,
        link: &str,
        mut options: ConnectOptions,
    ) -> Result<RemoteSession> {
        use kd_core::GuestLinkTarget;

        let target = GuestLinkTarget::parse(link)?;
        if !target.matches_server(self.node.server_address().unwrap_or_default()) {
            return Err(Error::Connection(
                "guest link requires a handle configured for its server".into(),
            ));
        }
        let (device_id, connect_code) = match target {
            GuestLinkTarget::Legacy(target) => (target.device_id, target.connect_code),
            GuestLinkTarget::Short {
                server,
                connect_code,
            } => {
                self.node.verify_guest_server().await?;
                let api = http_api::Api::for_desk(&server, self)?;
                let value = api
                    .send(
                        reqwest::Method::GET,
                        &format!("integrations/sessions/{connect_code}"),
                        None,
                        None,
                    )
                    .await
                    .map_err(|error| match error {
                        Error::Api { status: 404, .. } => Error::GuestLinkUnavailable,
                        other => other,
                    })?;
                let device_id = value["device_id"]
                    .as_str()
                    .filter(|id| kd_core::internal::kd_proto::validate_device_id(id).is_ok())
                    .ok_or_else(|| Error::Connection("Invalid guest link response".into()))?;
                (device_id.into(), connect_code)
            }
        };
        options.connect_code = connect_code;
        self.connect(&device_id, options).await
    }
    /// Sends reboot, reports the waiting state, then establishes a fresh authenticated session.
    /// Password/approval and pinned identity checks still apply after the host service restarts.
    #[cfg(feature = "assist")]
    pub async fn restart_and_reconnect(
        &self,
        session: &mut RemoteSession,
        id: &str,
        options: ConnectOptions,
        timeout: std::time::Duration,
    ) -> Result<RemoteSession> {
        self.restart_and_reconnect_to(
            session,
            &ReconnectTarget::DeviceId(id.into()),
            options,
            timeout,
        )
        .await
    }
    /// Reboots and reconnects through rendezvous, a pinned direct endpoint or fresh LAN discovery.
    #[cfg(feature = "assist")]
    pub async fn restart_and_reconnect_to(
        &self,
        session: &mut RemoteSession,
        target: &ReconnectTarget,
        options: ConnectOptions,
        timeout: std::time::Duration,
    ) -> Result<RemoteSession> {
        if session.collaboration().is_some() {
            // Without an explicit count, only the current viewer may be disconnected.
            session
                .features()
                .confirmed_power(PowerAction::Restart, 0)
                .await?;
        } else {
            session.power(PowerAction::Restart).await?;
        }
        self.reconnect_after_restart(session, target, options, timeout)
            .await
    }

    /// Reboots only if the confirmed disconnect count still matches, then reconnects.
    #[cfg(feature = "assist")]
    pub async fn confirmed_restart_and_reconnect_to(
        &self,
        session: &mut RemoteSession,
        target: &ReconnectTarget,
        options: ConnectOptions,
        timeout: std::time::Duration,
        expected_others: u32,
    ) -> Result<RemoteSession> {
        session
            .features()
            .confirmed_power(PowerAction::Restart, expected_others)
            .await?;
        self.reconnect_after_restart(session, target, options, timeout)
            .await
    }

    #[cfg(feature = "assist")]
    async fn reconnect_after_restart(
        &self,
        session: &mut RemoteSession,
        target: &ReconnectTarget,
        options: ConnectOptions,
        timeout: std::time::Duration,
    ) -> Result<RemoteSession> {
        if let Some(delegate) = &options.delegate {
            delegate.waiting_restart();
        }
        self.reconnect_after_handoff(session, target, options, timeout)
            .await
    }

    /// Requests administrator mode and reconnects to the same authenticated device.
    /// Returns a new session only after the remote service confirms administrator mode.
    /// The progress callback reports the outcome when no new session is needed.
    #[cfg(feature = "assist")]
    pub async fn elevate_and_reconnect_to(
        &self,
        session: &mut RemoteSession,
        target: &ReconnectTarget,
        mut options: ConnectOptions,
        timeout: std::time::Duration,
        mut progress: impl FnMut(ElevationProgress),
    ) -> Result<Option<RemoteSession>> {
        let outcome = match session.request_elevation(&mut progress).await {
            Ok(outcome) => outcome,
            Err(error) => {
                progress(ElevationProgress::Failed {
                    reason: error.to_string(),
                });
                return Err(error);
            }
        };
        progress(outcome.clone());
        if outcome != ElevationProgress::Reconnecting {
            return Ok(None);
        }
        // A local one-use continuation is bound to the requesting controller's
        // handshake key. Do not replay a one-time password from the old host.
        options.permissions = session.permissions();
        options.password = None;
        match self
            .reconnect_after_handoff(session, target, options, timeout)
            .await
        {
            Ok(next) if next.elevation_mode() == ElevationMode::Administrator => {
                progress(ElevationProgress::Administrator);
                Ok(Some(next))
            }
            Ok(mut next) => {
                let _ = next.close().await;
                progress(ElevationProgress::Failed {
                    reason: "service_not_active".into(),
                });
                Err(Error::Connection(
                    "administrator service did not take over".into(),
                ))
            }
            Err(error) => {
                progress(ElevationProgress::Failed {
                    reason: error.to_string(),
                });
                Err(error)
            }
        }
    }

    #[cfg(feature = "assist")]
    async fn reconnect_after_handoff(
        &self,
        session: &mut RemoteSession,
        target: &ReconnectTarget,
        mut options: ConnectOptions,
        timeout: std::time::Duration,
    ) -> Result<RemoteSession> {
        let identity = session.peer().public_key;
        let recording = options.recording.take();
        if let Some(path) = recording {
            options.recording =
                Some(path.with_extension(format!("reconnected-{}.webm", session.session_id())));
        }
        options.delegate = options.delegate.map(|delegate| {
            std::rc::Rc::new(RestartIdentity(delegate)) as std::rc::Rc<dyn ConnectDelegate>
        });
        options.accept_new_key = false;
        options.connect_code.clear();
        tokio::time::timeout(timeout, async {
            let _ = session.wait_closed().await;
            loop {
                tokio::time::sleep(std::time::Duration::from_secs(2)).await;
                match self
                    .reconnect_once(target, identity, options.clone(), None)
                    .await
                {
                    Ok(mut next) => {
                        if next.peer().public_key != identity {
                            let _ = next.close().await;
                            return Err(Error::Connection(
                                "device identity changed during reconnect".into(),
                            ));
                        }
                        return Ok(next);
                    }
                    Err(error) if retry_reconnect(&error) => {}
                    Err(error) => return Err(error),
                }
            }
        })
        .await
        .map_err(|_| Error::Connection("timed out waiting for the device to reconnect".into()))?
    }

    /// Reopens a session whose connection was lost, without asking anyone. Keeps trying for about
    /// a minute while the network or the device comes back; an explicit refusal ends it at once.
    #[cfg(feature = "assist")]
    pub async fn reconnect_lost_session(
        &self,
        session: &RemoteSession,
        target: &ReconnectTarget,
        mut options: ConnectOptions,
    ) -> Result<RemoteSession> {
        if !session.connection_lost() {
            return Err(Error::Closed);
        }
        options.permissions = session.permissions();
        if let Some(path) = options.recording.take() {
            options.recording =
                Some(path.with_extension(format!("reconnected-{}.webm", session.session_id())));
        }
        let key = session.peer().public_key;
        let mut checks = self.node.connection_checks();
        let mut spent = Duration::ZERO;
        let mut delay = REOPEN_DELAY;
        loop {
            let started = Instant::now();
            let attempt = tokio::time::timeout(REOPEN_ATTEMPT, async {
                let _ = session.wait_closed().await;
                Box::pin(self.reconnect_once(target, key, options.clone(), Some(session))).await
            });
            // A check means that someone is waiting now. An attempt from before that may hang on a
            // network that is gone.
            let error = tokio::select! {
                result = attempt => match result {
                    Ok(Ok(next)) => return Ok(next),
                    Ok(Err(error)) if !retry_reconnect(&error) => return Err(error),
                    Ok(Err(error)) => error,
                    Err(_) => Error::Connection("timed out reopening the session".into()),
                },
                Ok(()) = checks.changed() => {
                    (spent, delay) = (Duration::ZERO, REOPEN_DELAY);
                    continue;
                }
            };
            // Only what an attempt can take counts, not the time the process was suspended.
            spent += started.elapsed().min(REOPEN_ATTEMPT) + delay;
            if spent >= REOPEN_WINDOW {
                return Err(error);
            }
            tokio::select! {
                () = tokio::time::sleep(delay) => delay = (delay * 2).min(REOPEN_MAX_DELAY),
                Ok(()) = checks.changed() => (spent, delay) = (Duration::ZERO, REOPEN_DELAY),
            }
        }
    }

    #[cfg(feature = "assist")]
    async fn connect_unattended(
        &self,
        target: &str,
        lost: &RemoteSession,
        options: ConnectOptions,
    ) -> Result<RemoteSession> {
        let activity = updates::session_gate().enter()?;
        Ok(RemoteSession {
            inner: self
                .node
                .connect_unattended(target, &lost.inner, options.into())
                .await?,
            activity: std::sync::Mutex::new(Some(activity)),
        })
    }

    #[cfg(feature = "assist")]
    async fn reconnect_once(
        &self,
        target: &ReconnectTarget,
        key: [u8; 32],
        options: ConnectOptions,
        lost: Option<&RemoteSession>,
    ) -> Result<RemoteSession> {
        let connect_direct = async |address: SocketAddr| {
            if let Some(lost) = lost {
                self.connect_unattended(&address.to_string(), lost, options.clone())
                    .await
            } else {
                self.connect_direct(address, Some(key), options.clone())
                    .await
            }
        };
        match target {
            ReconnectTarget::DeviceId(id) => match lost {
                Some(lost) => self.connect_unattended(id, lost, options).await,
                None => self.connect(id, options).await,
            },
            ReconnectTarget::Direct(address) => connect_direct(*address).await,
            ReconnectTarget::Lan(id) => {
                let devices = self.discover_lan(std::time::Duration::from_secs(1)).await?;
                let mut last: Error =
                    kd_core::Error::Connection("LAN device is offline".into()).into();
                for device in devices.into_iter().filter(|device| device.id == *id) {
                    for address in device.addresses {
                        match connect_direct(address).await {
                            Ok(session) => return Ok(session),
                            Err(error) => last = error,
                        }
                    }
                }
                Err(last)
            }
        }
    }
    /// Last assigned device ID for the configured server.
    pub fn device_id(&self) -> Option<String> {
        self.node.registered_id()
    }
    /// The persisted device label, defaulting to the operating system's computer name.
    pub fn name(&self) -> String {
        self.node.name()
    }
    /// Device fingerprint.
    pub fn fingerprint(&self) -> String {
        self.node.fingerprint()
    }
    /// Device Ed25519 public identity, suitable for direct pinning.
    pub fn public_key(&self) -> [u8; 32] {
        self.node.public_key()
    }
    /// Data directory containing local identity and settings.
    pub fn data_dir(&self) -> PathBuf {
        self.node.data_dir()
    }
    /// Bound UDP address for fixed-port local connections.
    pub fn local_addr(&self) -> Result<SocketAddr> {
        Ok(self.node.local_addr()?)
    }
    /// Configured or persisted server public key, without network discovery.
    pub fn server_public_key(&self) -> Result<Option<[u8; 32]>> {
        Ok(self.node.server_public_key()?)
    }
}

/// Configures one persistent installation and shared UDP endpoint.
pub struct Builder {
    config: kd_core::NodeConfig,
}

impl Builder {
    /// Sets the printable name persisted by the core.
    pub fn device_name(mut self, name: impl Into<String>) -> Self {
        self.config.device_name = Some(name.into());
        self
    }

    /// Overrides KD_DATA_DIR and the platform data directory.
    pub fn data_dir(mut self, directory: impl Into<PathBuf>) -> Self {
        self.config.data_dir = Some(directory.into());
        self
    }
    /// Overrides the embedded server discovery address.
    pub fn server(mut self, address: impl Into<String>) -> Self {
        self.config.server = Some(address.into());
        self
    }
    /// Supplies an independently verified Ed25519 server pin.
    pub fn server_key(mut self, key: [u8; 32]) -> Self {
        self.config.server_key = Some(key);
        self
    }
    /// Configures a SOCKS5 or HTTP CONNECT proxy and disables direct UDP connections.
    pub fn proxy(mut self, proxy: ProxyConfig) -> Self {
        self.config.proxy = Some(proxy);
        self
    }
    /// Binds the single QUIC endpoint, useful for fixed-port direct hosting.
    pub fn listen(mut self, address: SocketAddr) -> Self {
        self.config.listen = address;
        self
    }
    /// Selects the system service data directory on Windows.
    pub fn service(mut self, service: bool) -> Self {
        self.config.service = service;
        self
    }
    /// Presents a newly discovered server fingerprint before it is persisted.
    pub fn on_server_trust(
        mut self,
        callback: impl Fn(ServerTrust) + Send + Sync + 'static,
    ) -> Self {
        self.config.on_server_trust = Some(Arc::new(callback));
        self
    }
    /// Builds inside a Tokio runtime. Use `run` for a ready-made local executor.
    pub fn build(self) -> Result<KubeDesk> {
        let node = kd_core::Node::new(self.config)?;
        node.set_update_gate(updates::session_gate().clone());
        Ok(KubeDesk { node })
    }
}

/// Runs an application on a main-thread LocalSet, with network workers in Tokio.
/// On macOS, the process main thread must service platform callbacks. This
/// function pumps CFRunLoop when used on that thread. Hosts with an AppKit event
/// loop on the main thread may run their LocalSet separately.
pub fn run<F: Future>(future: F) -> Result<F::Output> {
    // Avoid moving a user future through the nested LocalSet and runtime adapters.
    let future = Box::pin(future);
    let runtime = tokio::runtime::Builder::new_multi_thread()
        .enable_all()
        .build()?;
    let local = tokio::task::LocalSet::new();
    kd_core::internal::start_runtime_watchdog(&local);
    Ok(local.block_on(&runtime, async {
        #[cfg(target_os = "macos")]
        let pump = tokio::task::spawn_local(async {
            let mut tick = tokio::time::interval(std::time::Duration::from_millis(8));
            loop {
                tick.tick().await;
                kd_core::internal::kd_session::runtime::in_runtime_operation(
                    kd_core::internal::kd_session::runtime::RuntimeOperation::Callback,
                    platform::pump,
                );
            }
        });
        let output = future.await;
        #[cfg(target_os = "macos")]
        pump.abort();
        output
    }))
}

#[cfg(target_os = "macos")]
mod platform {
    pub(super) fn pump() {
        use core_foundation::runloop::{CFRunLoopRunInMode, kCFRunLoopDefaultMode};
        // SAFETY: a valid static run-loop mode, nonblocking timeout, called on
        // the same owner thread as all native host resources.
        unsafe {
            CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.0, true as u8);
        }
    }
}

#[cfg(feature = "assist")]
struct RestartIdentity(std::rc::Rc<dyn ConnectDelegate>);
#[cfg(feature = "assist")]
impl ConnectDelegate for RestartIdentity {
    fn show_sas(&self, peer: &PeerInfo) {
        self.0.show_sas(peer);
    }
    fn waiting_approval(&self, timeout: std::time::Duration) {
        self.0.waiting_approval(timeout);
    }
}
/// How long a lost session is reopened without asking anyone.
#[cfg(feature = "assist")]
const REOPEN_WINDOW: Duration = Duration::from_secs(60);
#[cfg(feature = "assist")]
const REOPEN_ATTEMPT: Duration = Duration::from_secs(15);
#[cfg(feature = "assist")]
const REOPEN_DELAY: Duration = Duration::from_millis(500);
#[cfg(feature = "assist")]
const REOPEN_MAX_DELAY: Duration = Duration::from_secs(4);
#[cfg(feature = "assist")]
fn retry_reconnect(error: &Error) -> bool {
    match error {
        Error::Operation(source) => {
            if let Some(error) = source.downcast_ref::<kd_core::internal::kd_rendezvous::Error>() {
                error.can_retry()
            } else if let Some(error) = source.downcast_ref::<kd_core::Error>() {
                matches!(
                    error,
                    kd_core::Error::Connection(_)
                        | kd_core::Error::Transport(_)
                        | kd_core::Error::Rendezvous(
                            kd_core::internal::kd_rendezvous::Error::Disconnected
                                | kd_core::internal::kd_rendezvous::Error::Timeout
                                | kd_core::internal::kd_rendezvous::Error::ConnectRejected(
                                    kd_core::internal::kd_proto::v1::ConnectErrorCode::Offline
                                )
                        )
                )
            } else {
                matches!(
                    source.downcast_ref::<FeatureError>(),
                    Some(
                        FeatureError::Timeout
                            | FeatureError::Disconnected
                            | FeatureError::Transport(_)
                    )
                )
            }
        }
        // A desktop that is just switching is ready in a moment.
        Error::DesktopUnavailable { code, .. } => {
            *code == kd_core::internal::kd_proto::v1::DesktopUnavailable::HelperPending.code()
        }
        Error::Offline | Error::ServerUnavailable | Error::Timeout | Error::Connection(_) => true,
        _ => false,
    }
}

#[cfg(test)]
mod error_tests {
    use super::*;

    #[test]
    fn pending_approval_is_distinct_from_connection_rejection() {
        use kd_core::internal::{kd_proto::v1::ConnectErrorCode, kd_rendezvous};

        let convert = |code| {
            Error::from(kd_core::Error::Rendezvous(
                kd_rendezvous::Error::ConnectRejected(code),
            ))
        };
        assert!(matches!(
            convert(ConnectErrorCode::PendingApproval),
            Error::PendingApproval
        ));
        assert!(matches!(
            convert(ConnectErrorCode::Rejected),
            Error::Rejected
        ));
    }

    #[test]
    fn platform_policy_errors_remain_typed_for_registration_and_connection() {
        use kd_core::internal::{
            kd_proto::v1::{ConnectErrorCode, RegisterStatus},
            kd_rendezvous::Error as Rendezvous,
        };

        let convert = |error| Error::from(kd_core::Error::from(error));
        for error in [
            Rendezvous::ConnectRejected(ConnectErrorCode::Blocked),
            Rendezvous::RegistrationRejected(RegisterStatus::Blocked),
        ] {
            assert!(matches!(convert(error), Error::Blocked));
        }
        for error in [
            Rendezvous::ConnectRejected(ConnectErrorCode::RateLimited),
            Rendezvous::RegistrationRejected(RegisterStatus::RateLimited),
        ] {
            assert!(matches!(convert(error), Error::RateLimited));
        }
    }

    #[test]
    fn unsupported_native_operations_keep_the_public_error_category() {
        for error in [
            Error::from(kd_core::AssistanceError::Unsupported("privacy")),
            Error::from(kd_core::Error::Assistance(
                kd_core::AssistanceError::Unsupported("privacy"),
            )),
            Error::from(FeatureError::Assistance(
                kd_core::AssistanceError::Unsupported("privacy"),
            )),
        ] {
            assert!(matches!(error, Error::Unsupported("privacy")));
        }
    }
}
