//! Metadata-only Flutter bindings. Decoded pixels never cross this API.

use kd_sdk::unstable_internal::internal::kd_session::runtime::GameModeStatus;

use crate::{frb_generated::StreamSink, runtime};

/// Stable application error delivered as a Dart exception.
#[derive(Clone, Debug, thiserror::Error)]
#[error("{code}: {message}")]
pub struct BridgeError {
    /// A stable error code, including `blocked` and `rate_limited` for server policy failures.
    pub code: String,
    pub message: String,
    pub retry_after: Option<u32>,
}

impl BridgeError {
    pub(crate) fn new(code: &str, message: impl Into<String>) -> Self {
        Self {
            code: code.into(),
            message: message.into(),
            retry_after: None,
        }
    }
    pub(crate) fn unsupported(operation: &str) -> Self {
        Self::new(
            "unsupported",
            format!("The SDK does not expose {operation}"),
        )
    }
}

impl From<kd_sdk::Error> for BridgeError {
    fn from(error: kd_sdk::Error) -> Self {
        match &error {
            kd_sdk::Error::Settings { code, message } => return Self::new(code, message),
            kd_sdk::Error::Proxy(_) => return Self::new("network", error.to_string()),
            kd_sdk::Error::InsecureTransport => {
                return Self::new("insecure_transport", error.to_string());
            }
            kd_sdk::Error::NotSignedIn => return Self::new("not_signed_in", error.to_string()),
            kd_sdk::Error::Api {
                code, retry_after, ..
            } => {
                return Self {
                    retry_after: *retry_after,
                    ..Self::new(code, error.to_string())
                };
            }
            kd_sdk::Error::Unsupported("game mode") => {
                return Self::new("game_mode_unsupported", error.to_string());
            }
            kd_sdk::Error::Unsupported(_) => return Self::new("unsupported", error.to_string()),
            kd_sdk::Error::Offline => return Self::new("offline", error.to_string()),
            kd_sdk::Error::ServerUnavailable => {
                return Self::new("server_unavailable", error.to_string());
            }
            kd_sdk::Error::NotFound => return Self::new("not_found", error.to_string()),
            kd_sdk::Error::GuestLinkUnavailable => {
                return Self::new("guest_link_unavailable", error.to_string());
            }
            kd_sdk::Error::WrongPassword => return Self::new("wrong_password", error.to_string()),
            kd_sdk::Error::SavedPasswordRejected => {
                return Self::new("saved_password_rejected", error.to_string());
            }
            kd_sdk::Error::SavedPasswordStorage(_) => {
                return Self::new("saved_password_storage", error.to_string());
            }
            kd_sdk::Error::Rejected => return Self::new("rejected", error.to_string()),
            kd_sdk::Error::DesktopUnavailable { code, message } => {
                return Self::new(code, message);
            }
            kd_sdk::Error::PendingApproval => {
                return Self::new("pending_approval", error.to_string());
            }
            kd_sdk::Error::Blocked => return Self::new("blocked", error.to_string()),
            kd_sdk::Error::Timeout => return Self::new("timeout", error.to_string()),
            kd_sdk::Error::ServerKeyMismatch => {
                return Self::new("server_key_mismatch", error.to_string());
            }
            kd_sdk::Error::RateLimited => return Self::new("rate_limited", error.to_string()),
            kd_sdk::Error::PermissionDenied => {
                return Self::new("permission_denied", error.to_string());
            }
            kd_sdk::Error::Exists => return Self::new("exists", error.to_string()),
            kd_sdk::Error::Closed => return Self::new("closed", error.to_string()),
            kd_sdk::Error::VideoDecode(_) => return Self::new("video_decode", error.to_string()),
            kd_sdk::Error::VirtualDisplay(status) => {
                return Self::new(
                    &crate::display_controls::virtual_display_code(*status),
                    error.to_string(),
                );
            }
            kd_sdk::Error::AppView(status) => {
                return Self::new(
                    &crate::display_controls::app_view_code(*status),
                    error.to_string(),
                );
            }
            kd_sdk::Error::Operation(source) => {
                let code = match source.downcast_ref::<kd_sdk::FeatureError>() {
                    Some(kd_sdk::FeatureError::ControlRequired) => Some("control_required"),
                    Some(kd_sdk::FeatureError::Unavailable) => Some("unavailable"),
                    Some(kd_sdk::FeatureError::ConfirmationChanged) => Some("confirmation_changed"),
                    Some(kd_sdk::FeatureError::NoActiveGroupVoice) => Some("no_active_group_voice"),
                    _ => match source.downcast_ref::<kd_sdk::AssistanceError>() {
                        Some(kd_sdk::AssistanceError::MicrophonePermission) => {
                            Some("microphone_permission_denied")
                        }
                        Some(kd_sdk::AssistanceError::VoiceBusy) => Some("voice_busy"),
                        _ => None,
                    },
                };
                if let Some(code) = code {
                    return Self::new(code, error.to_string());
                }
            }
            _ => {}
        }
        if matches!(error, kd_sdk::Error::PeerKeyChanged { .. }) {
            return Self::new("peer_key_changed", error.to_string());
        }
        let message = error.to_string();
        // The SDK currently wraps most diagnostics in an opaque source. Keep
        // this compatibility mapping in one place until typed errors are exposed.
        let lower = message.to_ascii_lowercase();
        let code = if lower.contains("unsupported") {
            "unsupported"
        } else if lower.contains("server key differs") {
            "server_key_mismatch"
        } else if lower.contains("notfound")
            || lower.contains("not found")
            || lower.contains("no hardware address recorded")
            || lower.contains("did not report a hardware address")
        {
            "not_found"
        } else if lower.contains("guest link api status 401") {
            "not_signed_in"
        } else if lower.contains("guest link api status 403") {
            "permission_denied"
        } else if lower.contains("offline") {
            "offline"
        } else if lower.contains("ratelimit")
            || lower.contains("rate limit")
            || lower.contains("locked")
        {
            "rate_limited"
        } else if lower.contains("denied") || lower.contains("rejected") {
            "rejected"
        } else if lower.contains("timed out")
            || lower.contains("timedout")
            || lower.contains("timeout")
        {
            "timeout"
        } else if lower.contains("password") || lower.contains("authentication failed") {
            "wrong_password"
        } else {
            "network"
        };
        Self::new(code, message)
    }
}

/// Current local identity and host registration.
#[derive(Clone, Debug)]
pub struct ClientInfo {
    pub device_id: Option<String>,
    pub fingerprint: String,
    pub status: String,
    pub one_time_password: String,
    pub has_fixed_password: bool,
    pub start_error: Option<BridgeError>,
    /// Unix timestamp in milliseconds for the next automatic server attempt.
    pub retry_at_ms: Option<i64>,
    /// Latest registration refusal during automatic retry, if it was a policy refusal.
    pub retry_reason: Option<String>,
}

/// Display inventory without video pixels.
#[derive(Clone, Debug)]
pub struct DisplayInfo {
    pub id: u64,
    pub name: String,
    pub width: u32,
    pub height: u32,
    pub scale: f64,
    pub primary: bool,
    pub x: Option<i32>,
    pub y: Option<i32>,
    pub logical_x: Option<f64>,
    pub logical_y: Option<f64>,
    pub is_virtual: Option<bool>,
    /// Protocol display kind, if reported by the remote host.
    pub kind: Option<i32>,
    /// Session-local number for a remote virtual display.
    pub virtual_ordinal: Option<u32>,
}

/// An authenticated viewer session and its engine-owned texture.
#[derive(Clone, Debug)]
pub struct SessionInfo {
    pub session_id: String,
    pub peer_id: String,
    pub peer_name: String,
    pub peer_platform: Option<String>,
    pub sas: String,
    pub texture_id: i64,
    pub displays: Vec<DisplayInfo>,
    pub input_allowed: bool,
    pub password_saved: bool,
    pub cursor_follow: bool,
    /// The app supplies and consumes clipboard content for this session.
    pub app_managed_clipboard: Option<bool>,
    /// Whether the viewer maps shortcuts to Mac modifier positions.
    pub mac_shortcut_mapping: bool,
    /// Whether the viewer uses the peer's input method for text composition.
    pub remote_input_method: bool,
    pub permissions: Vec<String>,
    pub path: String,
    pub direct_route: Option<String>,
    pub bytes_sent: Option<u64>,
    pub bytes_received: Option<u64>,
    pub workspace_capabilities: Vec<String>,
    pub supports_multiple_displays: Option<bool>,
    pub can_add_virtual_display: Option<bool>,
    pub video_codecs: Option<VideoCodecInfo>,
    pub game_mode: Option<GameModeInfo>,
    /// Opaque native relative-input handle, valid only for this viewer connection.
    pub native_input_handle: Option<u64>,
}

/// Requested game quality and the negotiated capabilities of this connection.
#[derive(Clone, Debug)]
pub struct GameModeInfo {
    pub supported: bool,
    pub suggested: bool,
    pub enabled: bool,
    pub target_fps: u32,
    pub max_bitrate_kbps: u32,
    pub relative_mouse_supported: bool,
}

impl From<GameModeStatus> for GameModeInfo {
    fn from(game: GameModeStatus) -> Self {
        Self {
            supported: game.supported,
            suggested: game.suggested,
            enabled: game.enabled,
            target_fps: game.target_fps,
            max_bitrate_kbps: game.max_bitrate_kbps,
            relative_mouse_supported: game.relative_mouse_supported,
        }
    }
}

/// Codecs available to this session and its current selection preference.
#[derive(Clone, Debug)]
pub struct VideoCodecInfo {
    pub available: Vec<String>,
    pub preferred: Option<String>,
    pub supports_switch: bool,
}

/// Measured decoder and native presentation statistics.
#[derive(Clone, Debug)]
pub struct StatsInfo {
    pub fps: f64,
    pub bitrate_kbps: u64,
    pub rtt_ms: f64,
    pub decode_ms: f64,
    pub codec: String,
    pub submitted_frames: u64,
    pub conversion_ms: f64,
    pub submit_ms: f64,
    pub path: Option<String>,
    pub direct_route: Option<String>,
    pub bytes_sent: Option<u64>,
    pub bytes_received: Option<u64>,
}

/// Name and presentation platform of a controller already on the target desktop.
#[derive(Clone, Debug)]
pub struct IncomingParticipantInfo {
    pub display_name: String,
    pub platform: i32,
}

/// A host approval notification with requested grants and the core deadline.
#[derive(Clone, Debug)]
pub struct IncomingInfo {
    pub request_id: u64,
    pub controller_id: String,
    pub controller_name: String,
    pub fingerprint: String,
    pub sas: String,
    /// Whether to show first-contact protections for this approval.
    pub first_contact: bool,
    pub permissions: Vec<String>,
    pub expires_at_ms: i64,
    pub online_participants: Vec<IncomingParticipantInfo>,
}

/// Plain text or PNG bytes exchanged with an app-managed clipboard.
#[derive(Clone, Debug)]
pub struct ClipboardContentInfo {
    pub text: Option<String>,
    pub png: Option<Vec<u8>>,
}

/// Session state and feature updates. Screen frames use the texture ABI.
#[derive(Clone, Debug, Default)]
pub struct NativeEvent {
    pub kind: String,
    pub session_id: String,
    pub operation_id: String,
    pub text: String,
    pub client: Option<ClientInfo>,
    pub incoming: Option<IncomingInfo>,
    pub stats: Option<StatsInfo>,
    pub displays: Option<Vec<DisplayInfo>>,
    pub permissions: Vec<String>,
    pub peer_id: String,
    pub session: Option<SessionInfo>,
    pub clipboard_content: Option<ClipboardContentInfo>,
    pub game_mode: Option<GameModeInfo>,
}

/// Subscribes to host, session, chat and connection-stage events.
pub fn events(sink: StreamSink<NativeEvent>) {
    runtime::set_sink(sink);
}

/// Writes a viewer IME diagnostic containing only state and text lengths.
#[flutter_rust_bridge::frb(sync)]
pub fn log_viewer_ime(message: String) {
    tracing::debug!(target: "kd_flutter::ime", "{message}");
}

/// Writes a Dart exception to the native diagnostic log.
#[flutter_rust_bridge::frb(sync)]
pub fn log_dart_error(message: String) {
    tracing::warn!(target: "kd_flutter::dart", "{message}");
}

/// Writes remote app lifecycle metadata to the core log.
#[flutter_rust_bridge::frb(sync)]
pub fn log_app_view(message: String) {
    tracing::info!(target: "kd_flutter::app_view", "{message}");
}

/// Platform storage location, respecting the SDK's environment overrides.
#[flutter_rust_bridge::frb(sync)]
pub fn default_data_dir() -> Result<String, BridgeError> {
    Ok(kd_sdk::default_data_dir(false)?
        .to_string_lossy()
        .into_owned())
}

/// Default server address embedded in this build, or an empty string.
#[flutter_rust_bridge::frb(sync)]
pub fn default_server() -> String {
    kd_sdk::build_config().default_server.to_owned()
}

/// Trusted public key embedded for the default server, or an empty string.
#[flutter_rust_bridge::frb(sync)]
pub fn default_server_public_key() -> String {
    kd_sdk::build_config().server_public_key.to_owned()
}

/// Computes the SDK fingerprint of a validated Ed25519 discovery key.
#[flutter_rust_bridge::frb(sync)]
pub fn server_fingerprint(key: Vec<u8>) -> Result<String, BridgeError> {
    let key: [u8; 32] = key
        .try_into()
        .map_err(|_| BridgeError::new("network", "Invalid server key length"))?;
    kd_sdk::server_fingerprint(key).map_err(Into::into)
}

pub(crate) fn parse_proxy(url: Option<String>) -> Result<Option<kd_sdk::ProxyConfig>, BridgeError> {
    url.map(|url| url.parse::<kd_sdk::ProxyConfig>())
        .transpose()
        .map_err(|error| BridgeError::new("invalid_argument", error.to_string()))
}

/// Restricts the application data directory before loading or writing preferences.
#[flutter_rust_bridge::frb(sync)]
pub fn prepare_settings_directory(path: String) -> Result<(), BridgeError> {
    kd_sdk::unstable_internal::prepare_data_directory(std::path::Path::new(&path), false)
        .map_err(kd_sdk::Error::from)?;
    Ok(())
}

/// Discovery result before the user confirms the key.
pub struct DiscoveryInfo {
    pub address: String,
    pub server_key: String,
    pub self_signed_tls: bool,
}

/// Cancellable discovery request.
#[flutter_rust_bridge::frb(opaque)]
pub struct DiscoveryProbe(tokio::sync::watch::Sender<bool>);

/// Starts a handle that can cancel discovery before or during the request.
#[flutter_rust_bridge::frb(sync)]
pub fn create_discovery_probe() -> DiscoveryProbe {
    DiscoveryProbe(tokio::sync::watch::channel(false).0)
}

impl DiscoveryProbe {
    /// Fetches discovery with the supplied proxy and reports the responding URL.
    pub async fn fetch(
        &self,
        address: String,
        proxy: Option<String>,
    ) -> Result<DiscoveryInfo, BridgeError> {
        let proxy = parse_proxy(proxy)?;
        let mut cancelled = self.0.subscribe();
        tokio::select! {
            biased;
            _ = cancelled.wait_for(|value| *value) => Err(BridgeError::new("cancelled", "Server probe cancelled")),
            result = kd_sdk::unstable_internal::internal::kd_rendezvous::discover_with_proxy(&address, proxy.as_ref()) => {
                let (info, address) = result.map_err(|error| BridgeError::new("network", error.to_string()))?;
                Ok(DiscoveryInfo {
                    address: address.into(),
                    self_signed_tls: info.self_signed_tls(),
                    server_key: info.server_key,
                })
            },
        }
    }

    /// Cancels an in-progress server probe.
    #[flutter_rust_bridge::frb(sync)]
    pub fn cancel(&self) {
        self.0.send_replace(true);
    }
}

/// Desktop updater state owned by the Flutter bridge.
#[flutter_rust_bridge::frb(opaque)]
pub struct DesktopUpdater(kd_sdk::updates::KdUpdater);

/// Creates an updater on a native worker thread.
pub fn create_desktop_updater() -> Result<DesktopUpdater, BridgeError> {
    #[cfg(target_os = "linux")]
    if let Ok(platform) = kd_sdk::updates::platform() {
        tracing::info!(platform, "desktop update platform");
    }
    kd_sdk::updates::KdUpdater::new()
        .map(DesktopUpdater)
        .map_err(update_error)
}

impl DesktopUpdater {
    /// Runs an update or installer offer operation on a native worker thread.
    pub fn request(
        &self,
        operation: u32,
        active_sessions: u32,
        proxy: Option<String>,
        installer_path: Option<String>,
    ) -> Result<String, BridgeError> {
        if cfg!(target_os = "linux")
            && (operation == 2 || kd_sdk::updates::RestartMode::from_operation(operation).is_some())
        {
            return Err(BridgeError::unsupported("in-place updates"));
        }
        #[cfg(windows)]
        {
            use kd_agent::windows::control;
            use kd_sdk::updates::RestartMode;

            if operation == 16 {
                let activity = self
                    .0
                    .query_service(control::update_activity())
                    .map_err(update_error)?
                    .map_err(|error| {
                        BridgeError::new("update_service_unavailable", error.to_string())
                    })?;
                return Ok(match activity {
                    Some((active, idle)) => serde_json::json!({"active":active, "idleMillis":idle}),
                    None => serde_json::json!({}),
                }
                .to_string());
            }
            if let Some((mode, force, quiet)) = RestartMode::from_operation(operation) {
                return self
                    .0
                    .request_install(active_sessions, mode, |download, runtime| {
                        runtime
                            .block_on(control::install_update(download, force, quiet))
                            .map_err(|error| {
                                let code = if let Some(failure) =
                                    error.downcast_ref::<kd_agent::control_protocol::Failure>()
                                {
                                    &failure.code
                                } else if let Some(error) =
                                    error.downcast_ref::<kd_sdk::updates::Error>()
                                {
                                    error.code()
                                } else if error.downcast_ref::<std::io::Error>().is_some_and(|io| {
                                    io.kind() == std::io::ErrorKind::PermissionDenied
                                }) {
                                    "update_denied"
                                } else {
                                    "update_service_unavailable"
                                };
                                kd_sdk::Error::Operation(Box::new(BridgeError::new(
                                    code,
                                    error.to_string(),
                                )))
                            })
                    })
                    .map(|value| value.to_string())
                    .map_err(update_error);
            }
        }
        self.0
            .request_with_installer(
                operation,
                active_sessions,
                proxy.as_deref(),
                installer_path.as_deref().map(std::path::Path::new),
            )
            .map(|value| value.to_string())
            .map_err(update_error)
    }
}

fn update_error(error: kd_sdk::Error) -> BridgeError {
    let code = match &error {
        kd_sdk::Error::Unsupported(_) => return error.into(),
        kd_sdk::Error::Proxy(_) => "update_network",
        kd_sdk::Error::PermissionDenied => "update_denied",
        kd_sdk::Error::Operation(inner) => {
            if let Some(error) = inner.downcast_ref::<BridgeError>() {
                return error.clone();
            }
            if let Some(error) = inner.downcast_ref::<kd_sdk::updates::Error>() {
                error.code()
            } else if let Some(error) = inner.downcast_ref::<std::io::Error>() {
                kd_sdk::updates::file_error_code(error)
            } else {
                "update_other"
            }
        }
        _ => "update_other",
    };
    BridgeError::new(code, error.to_string())
}

/// Prevents new sessions from starting while the updater hands off installation.
#[flutter_rust_bridge::frb(sync)]
pub fn lock_update_sessions(lock: bool) -> bool {
    kd_sdk::updates::kd_update_lock_sessions(lock)
}

/// Starts or reconfigures the local client on the platform-thread executor.
#[allow(clippy::too_many_arguments)]
pub async fn start(
    data_dir: String,
    server: String,
    server_key: Option<Vec<u8>>,
    approval_mode: String,
    otp_length: u32,
    permissions: Vec<String>,
    agent_enabled: bool,
    lan_discovery: bool,
    proxy: Option<String>,
) -> Result<ClientInfo, BridgeError> {
    runtime::start(
        data_dir,
        server,
        server_key,
        parse_approval_mode(&approval_mode)?,
        otp_length,
        permissions,
        agent_enabled,
        lan_discovery,
        proxy,
    )
    .await
}

pub(crate) fn parse_approval_mode(value: &str) -> Result<kd_sdk::ApprovalMode, BridgeError> {
    serde_json::from_value(serde_json::Value::String(value.into()))
        .map_err(|_| BridgeError::new("invalid_argument", "Invalid approval mode"))
}

/// Connects to a registered ID or an explicit numeric socket address.
#[allow(clippy::too_many_arguments)]
pub async fn connect(
    operation_id: String,
    peer_id: String,
    password: Option<String>,
    remember_password: bool,
    path: String,
    view_only: bool,
    accept_new_key: bool,
    connect_code: String,
    cursor_follow: bool,
    preferred_video_codec: Option<String>,
    defer_display_selection: bool,
    tunnel_only: bool,
) -> Result<SessionInfo, BridgeError> {
    runtime::connect(
        operation_id,
        peer_id,
        password,
        remember_password,
        path,
        view_only,
        accept_new_key,
        connect_code,
        cursor_follow,
        preferred_video_codec,
        defer_display_selection,
        tunnel_only,
    )
    .await
}

/// Checks for a locally saved fixed password on the active server.
pub async fn has_saved_password(peer_id: String) -> Result<bool, BridgeError> {
    runtime::has_saved_password(peer_id).await
}

/// Forgets a locally saved fixed password on the active server.
pub async fn forget_password(peer_id: String) -> Result<(), BridgeError> {
    runtime::forget_password(peer_id).await
}

/// Cancels an in-flight connection and drops its uncommitted session.
pub async fn cancel_connect(operation_id: String) -> Result<(), BridgeError> {
    runtime::cancel_connect(operation_id).await
}

/// An ordered session operation. Input is represented by small scalar fields.
#[derive(Clone, Debug)]
pub struct SessionCommand {
    pub kind: String,
    pub x: f64,
    pub y: f64,
    pub code: u32,
    pub down: bool,
    pub text: String,
    pub scroll_phase: Option<i32>,
    pub momentum_phase: Option<i32>,
}

/// Sends input, chat, quality, display selection or close to one session.
pub async fn session_command(
    session_id: String,
    command: SessionCommand,
) -> Result<(), BridgeError> {
    runtime::session_command(session_id, command).await
}

/// Changes game mode for one session, restoring the previous quality when disabled.
pub async fn set_game_mode(
    session_id: String,
    enabled: bool,
    target_fps: u32,
) -> Result<(), BridgeError> {
    runtime::session_command(
        session_id,
        SessionCommand {
            kind: "game_mode".into(),
            x: 0.0,
            y: 0.0,
            code: target_fps,
            down: enabled,
            text: String::new(),
            scroll_phase: None,
            momentum_phase: None,
        },
    )
    .await
}

/// Approves a requested permission subset or rejects a pending host request.
pub async fn approve(
    request_id: u64,
    allow: bool,
    permissions: Vec<String>,
) -> Result<(), BridgeError> {
    runtime::approve(request_id, allow, permissions).await
}

/// Installs or removes the SDK's persisted password verifier.
pub async fn set_fixed_password(password: Option<String>) -> Result<(), BridgeError> {
    runtime::set_fixed_password(password).await
}

/// Requests an immediate server retry and returns after triggering it.
pub async fn reconnect_server() -> Result<(), BridgeError> {
    runtime::reconnect_server().await
}

/// Stops hosting and closes all viewer sessions before releasing the identity.
pub async fn stop() -> Result<(), BridgeError> {
    runtime::stop().await
}

/// Calls an authorized feature channel with a metadata or feature-data request.
pub async fn feature_call(session_id: String, payload: String) -> Result<String, BridgeError> {
    runtime::feature_call(session_id, payload).await
}

/// Sends a text or PNG clipboard item through an enabled app-managed session.
pub async fn clipboard_send(
    session_id: String,
    content: ClipboardContentInfo,
) -> Result<(), BridgeError> {
    runtime::clipboard_send(session_id, content).await
}

/// Machine-readable outcome and optional original-resolution PNG.
pub struct WorkspaceScreenshotInfo {
    pub status: String,
    pub png: Vec<u8>,
}

/// Captures a workspace window to Dart or to the authorized host clipboard.
pub async fn workspace_screenshot(
    session_id: String,
    clipboard: bool,
) -> Result<WorkspaceScreenshotInfo, BridgeError> {
    runtime::workspace_screenshot(session_id, clipboard).await
}
/// Rotates the host OTP without restarting the host.
pub async fn refresh_password() -> Result<String, BridgeError> {
    runtime::refresh_password().await
}
/// Disconnects a single real host session.
pub async fn disconnect_host(session_id: String) -> Result<(), BridgeError> {
    runtime::disconnect_host(session_id).await
}

/// Enables Android hosting after platform consent, or stops all hosted sessions.
pub async fn set_android_host(enabled: bool) -> Result<ClientInfo, BridgeError> {
    runtime::set_android_host(enabled).await
}

/// Runs a session audio, privacy, power or local recording operation.
pub async fn assistance_call(session_id: String, payload: String) -> Result<(), BridgeError> {
    runtime::assistance_call(session_id, payload).await
}

/// Controls host grants, LAN discovery, guest access and local agent consent.
pub async fn client_assistance(payload: String) -> Result<String, BridgeError> {
    runtime::client_assistance(payload).await
}

/// Sends a message from the local user to the active host chat group.
pub async fn host_group_chat_send(text: String) -> Result<(), BridgeError> {
    runtime::host_group_chat_send(text).await
}

/// Runs account operations without exposing credentials to the Dart event stream.
pub async fn account_call(payload: String) -> Result<String, BridgeError> {
    runtime::account_call(payload).await
}

/// Opens an authenticated LAN or guest session using the configured SDK client.
pub async fn connect_assistance(
    operation_id: String,
    payload: String,
) -> Result<SessionInfo, BridgeError> {
    runtime::connect_assistance(operation_id, payload).await
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn update_failures_preserve_diagnostics_and_stable_codes() {
        use kd_sdk::updates::Error;
        use std::io::{Error as IoError, ErrorKind};

        for (error, code) in [
            (Error::Stalled, "update_network"),
            (Error::Signature, "update_verification"),
            (Error::Integrity, "update_verification"),
            (
                Error::Io(IoError::from(ErrorKind::StorageFull)),
                "update_disk",
            ),
            (
                Error::Io(IoError::from(ErrorKind::PermissionDenied)),
                "update_denied",
            ),
            (Error::Cancelled, "update_denied"),
            (Error::Disabled, "update_other"),
            (Error::Busy, "busy"),
            (Error::UnrecognizedInstaller, "unrecognized_installer"),
        ] {
            let detail = error.to_string();
            let bridged = update_error(kd_sdk::Error::Operation(Box::new(error)));
            assert_eq!(bridged.code, code);
            assert_eq!(bridged.message, detail);
        }
    }

    #[test]
    fn account_cooldown_keeps_its_retry_after() {
        let error = BridgeError::from(kd_sdk::Error::Api {
            status: 429,
            code: "login_locked".into(),
            retry_after: Some(60),
        });
        assert_eq!(error.code, "login_locked");
        assert_eq!(error.retry_after, Some(60));
    }

    #[test]
    fn default_server_matches_embedded_configuration() {
        assert_eq!(default_server(), kd_sdk::build_config().default_server);
        assert_eq!(
            default_server_public_key(),
            kd_sdk::build_config().server_public_key
        );
    }

    #[test]
    fn typed_sdk_errors_keep_application_codes() {
        for (error, code) in [
            (kd_sdk::Error::InsecureTransport, "insecure_transport"),
            (kd_sdk::Error::NotSignedIn, "not_signed_in"),
            (
                kd_sdk::Error::Api {
                    status: 401,
                    code: "totp_required".into(),
                    retry_after: None,
                },
                "totp_required",
            ),
            (kd_sdk::Error::Unsupported("privacy"), "unsupported"),
            (kd_sdk::Error::PermissionDenied, "permission_denied"),
            (kd_sdk::Error::Timeout, "timeout"),
            (kd_sdk::Error::Closed, "closed"),
            (kd_sdk::Error::NotFound, "not_found"),
            (kd_sdk::Error::PendingApproval, "pending_approval"),
            (kd_sdk::Error::Blocked, "blocked"),
            (kd_sdk::Error::RateLimited, "rate_limited"),
            (
                kd_sdk::FeatureError::ConfirmationChanged.into(),
                "confirmation_changed",
            ),
            (
                kd_sdk::FeatureError::NoActiveGroupVoice.into(),
                "no_active_group_voice",
            ),
            (
                kd_sdk::Error::Connection("no hardware address recorded for this device".into()),
                "not_found",
            ),
            (
                kd_sdk::Error::Connection("guest link API status 401 Unauthorized".into()),
                "not_signed_in",
            ),
            (
                kd_sdk::Error::Connection("timed out waiting for the device to restart".into()),
                "timeout",
            ),
        ] {
            assert_eq!(BridgeError::from(error).code, code);
        }
    }
}
