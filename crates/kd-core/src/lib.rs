//! Connection orchestration and session lifecycle management.
#![deny(missing_docs)]

#[cfg(feature = "agent")]
pub mod agent;
mod assistance;
pub mod collaboration;
mod config;
mod control_switch;
mod device_name;
pub use device_name::default_device_name;
#[cfg(feature = "assist")]
mod guest;
#[cfg(feature = "agent")]
pub use agent::{AgentBackend, AgentBackendFactory, AgentEvent, AgentPolicy};
#[cfg(feature = "agent")]
pub use kd_proto::v1::AgentStatus;
#[cfg(feature = "agent")]
pub use kd_session::runtime::AgentReply;
mod host;
mod host_security;
pub use host_security::{
    HostSecurityOverrides, HostSecuritySettings, SettingsAuthorization, SettingsLockState,
};
/// Keyboard and mouse sharing over trusted direct sessions.
#[cfg(feature = "assist")]
pub mod kvm;
mod node;
mod paths;
mod policy;
mod race;
mod remote;
mod resources;
mod resume;
mod saved_password;
pub mod second_screen;
mod state;
mod types;
pub mod update;
mod update_gate;
#[cfg(windows)]
mod windows_timer;
#[cfg(all(feature = "workspace", any(target_os = "macos", target_os = "windows")))]
mod workspace;
#[cfg(feature = "workspace")]
mod workspace_zoom;
#[cfg(any(feature = "audio", feature = "assist"))]
pub use assistance::*;
#[cfg(feature = "assist")]
pub use guest::{GuestLink, GuestLinkTarget, GuestTarget};
#[cfg(feature = "recording")]
pub use kd_session::runtime::RecordingFile;
pub use update_gate::{SessionLease, UpdateGate};
/// Application-owned resources for optional host services.
pub type AssistanceOptions = kd_session::runtime::FeatureOptions;

pub use config::{
    BuildConfig, NodeConfig, ServerTransport, build_config, default_data_dir,
    prepare_data_directory,
};
pub use control_switch::{
    LocalSwitchIssuer, SwitchDestination, SwitchEndpoint, SwitchEndpointAddress, SwitchError,
    SwitchEvent, SwitchInitiator, SwitchIssuer, SwitchResponder, SwitchState, SwitchTarget,
};
pub use host::WorkspaceAdjustment;
#[cfg(all(feature = "input", windows))]
pub use host::windows_local_input_activity;
pub use host::{
    HostConfig, HostEvent, HostHandle, HostRejection, HostRejectionReason, HostServerStatus,
    ServiceDesktop, ServiceDesktopAccess, ServiceDesktopResources, WindowsSessionProvider,
};
/// Native assistance failures, independent of optional platform backends.
pub use kd_assist::Error as AssistanceError;
#[cfg(target_os = "windows")]
pub use kd_clipboard::start_file_drag;
/// Clipboard adapters may be injected by applications that manage clipboard ownership.
pub use kd_clipboard::{
    Clipboard, ClipboardContent, ClipboardEvent, ClipboardEvents, ClipboardSnapshot,
    Error as ClipboardError, FileContentProvider, FileDescriptor,
};
pub use kd_proto::v1::Codec as VideoCodec;
pub use kd_proto::v1::{
    AppViewBadge, AppViewCaret, AppViewDrag, AppViewDragPhase, AppViewFiles, AppViewFilesAction,
    AppViewNotification, AppViewPointer, AppViewWindow, AppViewWindowAction, AppViewWindowKind,
    AppViewWindowOperation, AppViewWindowRect, AppViewWindows, MouseButton, MouseMove, MouseWheel,
    app_view_pointer::Action as AppViewPointerAction,
};
#[cfg(feature = "workspace")]
pub use kd_proto::v1::{
    Feature as WorkspaceCapability, WorkspaceCaptureMode, WorkspaceCatalog, WorkspaceEmpty,
    WorkspaceOrientation, WorkspaceQuit, WorkspaceScreen, WorkspaceScreenshotDestination,
    WorkspaceStatus, WorkspaceTarget, WorkspaceWindow, WorkspaceZoomRequest, WorkspaceZoomState,
    workspace_request::Action as WorkspaceAction,
};
pub use kd_proto::v1::{InputMethodMode, InputSource, WorkspaceApp};
/// Typed failures from application feature controls.
pub use kd_session::Error as FeatureError;
#[cfg(feature = "files")]
pub use kd_session::runtime::AppViewRemoteFiles;
pub use kd_session::runtime::ClipboardState;
pub use kd_session::runtime::VideoCodecSwitchResult;
pub use kd_session::runtime::{
    AnnotationHost, AnnotationPoint, AnnotationReader, AnnotationSender, AnnotationStatus,
    AnnotationStroke, AnnotationStyle, AnnotationSubscription, AnnotationTool, AnnotationUpdate,
    AppViewDisplay, AppViewEndReason, AppViewInstanceState, AppViewKeyMapping, AppViewNotice,
    AppViewNoticeKind, AppViewState, AppViewStatus, CursorSnapshot, Direction,
    DisplayFrameReceiver, DisplayStreamFailure, DisplayStreamStatus, FeatureEvent, FeatureHandle,
    FileTransfer, MatchWindowSize, MatchWindowState, MatchedDisplay, PortForward,
    RemoteVirtualDisplay, SessionEvent, TaskId, Terminal, TerminalEvent, TransferEvent,
    TransferJob, TransferProgress, TransferState, VirtualDisplayStatus,
};
pub use kd_session::runtime::{
    CollaborationChanges, ControlMode, GroupChat, GroupChatJoined, GroupChatMessage,
    GroupChatUpdate, HostCollaborationEvent, HostCollaborationHandle, HostCollaborationState,
    HostControl, HostGroupChat, HostGroupChatMessage, Participant, ParticipantKind, PresenceEvent,
    PresenceEventKind, PresencePoint, PresencePointer, PresenceState, SessionCollaboration,
    SharedAction,
};
pub use kd_session::runtime::{GameModeControl, GameModeStatus};
pub use kd_session::runtime::{
    WindowsSessionCandidate, WindowsSessionConnection, WindowsSessionKind, WindowsSessionPhase,
    WindowsSessionSelection, WindowsSessionSelector, WindowsSessionStatus, WindowsSessions,
};
#[cfg(feature = "workspace")]
pub use kd_session::runtime::{Workspace, WorkspaceReply};
pub use kd_transport::proxy::{Error as ProxyError, ProxyConfig};
pub use node::Node;
pub use policy::EffectivePolicy as EffectiveHostPolicy;
pub use policy::{HostPolicy, supported_permissions as available_permissions};
pub use remote::{ConnectConfig, ConnectDelegate, RemoteSession, WindowsSessionControl};
pub use resources::{
    ResourceFactory, native_resources, pattern_resources, two_display_pattern_resources,
};
pub use types::*;

/// Lower-level session and platform interfaces for custom resource factories.
pub mod internal {
    pub use crate::resources::native_resources_with_capture;
    #[cfg(windows)]
    pub use crate::resources::sized_pattern_resources;
    pub use crate::runtime_watchdog::{
        check_runtime_heartbeat, prioritize_runtime_thread, start_runtime_watchdog,
    };
    #[cfg(all(feature = "workspace", target_os = "windows"))]
    pub use crate::workspace::{
        Desktop, Provider as WorkspaceProvider, ProxiedWorkspace, Registry, journal,
        operations as workspace_operations,
    };
    #[cfg(all(feature = "workspace", target_os = "windows"))]
    pub use kd_a11y::workspace::Window as NativeWorkspaceWindow;
    /// Capture primitives for desktop helpers; their wire frames remain CPU-only.
    pub mod kd_capture {
        pub use ::kd_capture::*;
        pub use ::kd_capture::{CpuFrame as Frame, Frame as CaptureFrame};
    }
    #[cfg(feature = "assist")]
    pub use crate::kvm;
    pub use kd_codec;
    pub use kd_crypto;
    pub use kd_input;
    pub use kd_overlay;
    pub use kd_proto;
    pub use kd_rendezvous;
    pub use kd_session;
    pub use kd_transport;
}

mod runtime_watchdog;

/// Sender-initiated screen sharing.
pub mod cast;
/// Handoff between an authenticated local service and its interactive desktop.
pub mod near;

/// An orchestration or local-state failure.
#[derive(Debug, thiserror::Error)]
pub enum Error {
    /// Audio, system actions or LAN utility failure.
    #[error(transparent)]
    Assistance(#[from] kd_assist::Error),
    /// Stable local settings failure.
    #[error("{code}: {message}")]
    Settings {
        /// Machine-readable application error.
        code: &'static str,
        /// Field-specific diagnostic.
        message: String,
    },
    /// Invalid application or user configuration.
    #[error("invalid configuration: {0}")]
    Configuration(String),
    /// An ID connection was requested without a configured server.
    #[error("no server configured")]
    Offline,
    /// Every candidate failed or the connection deadline expired.
    #[error("connection failed: {0}")]
    Connection(String),
    /// A cached identity changed; explicit approval is required.
    #[error("PEER KEY CHANGED: cached {cached}, presented {presented}")]
    PeerKeyChanged {
        /// Previously trusted fingerprint.
        cached: String,
        /// Newly presented fingerprint.
        presented: String,
    },
    /// A host is already active on this node.
    #[error("a host is already running")]
    AlreadyHosting,
    /// A running operation has ended.
    #[error("session closed")]
    Closed,
    /// The cached fixed password was rejected and removed.
    #[error("the saved password was rejected and removed")]
    SavedPasswordRejected,
    /// A saved password could not be read or removed.
    #[error("could not access the saved password: {0}")]
    SavedPasswordStorage(#[source] std::io::Error),
    /// An invitation supplied a replacement link for an existing authenticated session.
    #[error("existing session resumed")]
    SessionResumed {
        /// Transcript identifying the original authenticated session.
        recovery_id: [u8; 32],
    },
    /// Local file or socket I/O.
    #[error(transparent)]
    Io(#[from] std::io::Error),
    /// Identity and encryption errors.
    #[error(transparent)]
    Crypto(#[from] kd_crypto::Error),
    /// Discovery or server control failure.
    #[error(transparent)]
    Rendezvous(#[from] kd_rendezvous::Error),
    /// Transport failure.
    #[error(transparent)]
    Transport(#[from] kd_transport::Error),
    /// An HTTP request through a configured proxy failed.
    #[error(transparent)]
    Proxy(#[from] ProxyError),
    /// Session failure.
    #[error(transparent)]
    Session(#[from] kd_session::Error),
}

/// Result of a node operation.
pub type Result<T> = std::result::Result<T, Error>;
