//! Tokio session drivers. Platform objects stay on the thread polling `run`.

mod activity;
pub use activity::{RuntimeActivity, RuntimeOperation, in_runtime_operation};
mod auth;
mod second_screen;
pub use second_screen::{SECOND_SCREEN_PERMISSIONS, SecondScreenChannel, second_screen_media};

mod cast;
pub use cast::{
    CastAuthorization, CastCodes, CastReceiver, CastSession, CastVideo, CastVideoInput,
    CastVideoSource, validate_cast_screen,
};
mod codec_worker;
mod collaboration;
#[cfg(feature = "agent")]
pub use collaboration::{AgentCollaboration, AgentInputPermit};
pub use collaboration::{
    CollaborationChanges, CollaborationHost, HostCollaborationEvent, HostCollaborationHandle,
    HostCollaborationState, HostControl, HostGroupChat, HostGroupChatMessage, SessionCollaboration,
    display_name as collaboration_display_name,
};
pub use kd_proto::v1::{
    ControlMode, GroupChatJoined, GroupChatMessage, Participant, ParticipantKind, PresenceEvent,
    PresenceEventKind, PresencePoint, PresencePointer, PresenceState, SharedAction,
};
mod diagnostics;
pub use diagnostics::SessionDiagnostics;
mod features;
#[cfg(feature = "audio")]
pub use features::AudioBackend;
#[cfg(feature = "assist")]
pub use features::SystemBackend;
pub use features::annotation::{
    AnnotationHost, AnnotationPoint, AnnotationReader, AnnotationSender, AnnotationStatus,
    AnnotationStroke, AnnotationStyle, AnnotationSubscription, AnnotationTool, AnnotationUpdate,
    advertise_annotation, advertise_annotation_view,
};
#[cfg(feature = "assist")]
pub use features::elevation::{
    ElevationProgress, ElevationResume, HostElevation, HostElevationRequest, PortableElevation,
};
#[cfg(feature = "workspace")]
pub use features::workspace::{
    WORKSPACE_ZOOM_LIMIT, Workspace, WorkspaceDesktop, WorkspaceDisplay, WorkspaceGeometry,
    WorkspaceReply, WorkspaceScreenshotBackend, WorkspaceSelection, WorkspaceZoomPreferences,
    advertise_workspace,
};
#[cfg(feature = "agent")]
pub use features::{AgentCall, AgentCallOrigin, AgentReply};
#[cfg(feature = "files")]
pub use features::{
    AppViewRemoteFiles, ClipboardFileReader, clipboard_file_descriptors, pull_clipboard_file,
    send_clipboard_file,
};
#[cfg(feature = "screen")]
pub use features::{CameraHandle, CameraPhase, CameraPolicy, CameraState};
pub use features::{
    ClipboardState, Direction, FeatureEvent, FeatureHandle, FeatureOptions, FileTransfer,
    GroupChat, GroupChatUpdate, PortForward, TaskId, Terminal, TerminalEvent, TransferEvent,
    TransferJob, TransferProgress, TransferState,
};
#[cfg(feature = "audio")]
pub use features::{VoiceEnd, VoiceHandle, VoicePhase, VoiceState};
#[cfg(feature = "workspace")]
pub use host::WorkspaceCaptureFactory;
#[cfg(feature = "assist")]
pub use kd_proto::v1::ElevationMode;
mod game_mode;
mod health;
pub use health::{ActivityKind, LinkHealth, LinkStatus};
mod host;
mod media;
#[cfg(feature = "screen")]
pub use media::advertise_camera;
#[cfg(feature = "audio")]
pub use media::{advertise_group_voice, advertise_voice};
mod migration;
mod near;
pub use migration::{
    MigrationStatus, PathPreference, RECOVERY_MAGIC, RECOVERY_REQUEST_LEN, RecoveryHandle,
    overlay_is_faster,
};
pub use near::{NearChannels, forward_near_session};
#[cfg(feature = "recording")]
mod recording;
mod secure;
mod video_timing;
mod viewer;
#[cfg(any(target_os = "macos", target_os = "windows"))]
mod window_pixel_trace;
mod windows_sessions;
#[cfg(feature = "recording")]
pub use recording::RecordingFile;

pub use auth::{ApprovalRequest, HostDelegate, Resumption, SWITCH_PERMISSIONS, ViewerDelegate};
pub use features::{
    ClipboardFactory, FeatureAvailability, FeatureLease, FileBackend, NativeTerminal,
    SpawnedTerminal, TerminalBackend, TerminalProcess,
};
pub use host::{
    AppViewActivityRead, AppViewActivitySnapshot, AppViewBackend, AppViewCaretRead, AppViewDisplay,
    AppViewLease, AppViewNotificationSample, AppViewReservation, AppViewScreenCaret,
    AppViewStartWindows, AppViewTarget, CongestionController, CongestionSample, HostHandle,
    HostResources, HostSession, InputRebuilder, MatchWindowBackend, MatchWindowLease,
    MatchWindowReservation, MatchedDisplay, RemoteVirtualDisplay, SecondScreenHostControl,
    SecondScreenLease, VirtualDisplayBackend, VirtualDisplayLease,
};
pub use kd_proto::v1::{
    AppViewEndReason, AppViewStatus, DisplayStreamFailure, DisplayStreamStatus, MatchWindowSize,
    VirtualDisplayStatus, WorkspaceApp,
};

pub(super) const MAX_APP_NAME_BYTES: usize = 256;
pub(super) const MAX_APP_NOTIFICATION_TITLE_BYTES: usize = 1024;
pub(super) const MAX_APP_NOTIFICATION_BODY_BYTES: usize = 4096;
pub(super) const MAX_APP_BADGE_BYTES: usize = 128;
pub use game_mode::{GameModeStatus, game_mode_bitrate_kbps};
pub use host::encode_capture_frame;
pub use host::inject_kvm_input;
pub use media::{
    DesktopCapture, DesktopEncode, DesktopEncoder, DesktopFrame, DesktopVideo, DisplayMap,
    EncoderFactory, MAX_SUBSCRIBED_DISPLAYS, RegistryEncoderFactory, advertise_app_view,
    advertise_app_view_input_details, advertise_app_view_multi, advertise_app_view_notifications,
    advertise_app_view_single_display, advertise_app_view_window_visibility,
    advertise_app_view_windows, advertise_cursor_follow, advertise_match_window,
    advertise_multi_display, advertise_virtual_display, available_permissions, capture_frame,
    codec_kind, host_hello, host_hello_with_codecs, prefer_video_codec, viewer_hello,
};
pub use secure::{
    Channel, ControllerHandoff, ExpectedPeer, MessageReceiver, MessageSender, SecureSession,
    SessionEnd, SessionEvent, SessionIdentity, SessionInfo, SessionReady, SessionTraffic,
    SwitchChannel,
};
pub use video_timing::{
    DecodedVideoTiming, NetworkTiming, ReceivedVideoTiming, VideoFramePoint, VideoMeasurement,
    VideoTimingEvent, VideoTimingOptions, with_video_timing, with_video_timing_options,
};
pub use viewer::{
    AppViewInstanceState, AppViewKeyMapping, AppViewNotice, AppViewNoticeKind, AppViewStageLayout,
    AppViewState, CursorSnapshot, DisplayFrameReceiver, DisplayPresentationReceiver, FrameReceiver,
    GameModeControl, MatchWindowState, PresentationFrame, PresentedFrame, SecondScreenPen,
    SessionStats, SurfaceDecodeError, SurfaceDecoder, SurfaceDecoderFactory,
    VideoCodecSwitchResult, VideoPresentation, ViewerHandle, ViewerSession,
};
#[cfg(feature = "workspace")]
pub use windows_sessions::WindowsWorkspace;
pub use windows_sessions::{
    WindowsDesktop, WindowsLoginState, WindowsSessionCandidate, WindowsSessionConnection,
    WindowsSessionHost, WindowsSessionKind, WindowsSessionPhase, WindowsSessionSelection,
    WindowsSessionSelector, WindowsSessionStatus, WindowsSessions, default_windows_session,
    selectable as windows_session_selectable, windows_console_user, windows_login_state,
};

use kd_proto::v1::{SessionMessage, session_message::Payload};

const INPUT_BARRIER: u64 = u64::MAX - 1;

fn message(payload: Payload) -> SessionMessage {
    SessionMessage {
        payload: Some(payload),
    }
}
