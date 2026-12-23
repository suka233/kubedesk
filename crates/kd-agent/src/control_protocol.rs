//! Versioned local control messages. Password verifiers never cross this boundary.

use serde::{Deserialize, Serialize, de::DeserializeOwned};
use std::io;
use tokio::io::{AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt};

/// Local protocol version, independent of the remote session protocol.
pub const VERSION: u32 = 1;
const MAX_MESSAGE: usize = 1024 * 1024;

/// Public status served on the Windows read-only control pipe.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct WindowsHostStatus {
    pub device_id: Option<String>,
    pub device_name: String,
    pub server_status: String,
    /// Absent when the Windows session inventory could not be queried.
    pub sessions: Option<Vec<WindowsHostSession>>,
    pub current_session_id: u32,
    /// The caller's eligibility for the full panel before checking its availability.
    pub panel_access: WindowsPanelAccess,
}

/// Public Windows session metadata from the same inventory used by remote controllers.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct WindowsHostSession {
    pub id: u32,
    pub kind: WindowsHostSessionKind,
    pub username: Option<String>,
    pub selectable: bool,
}

/// Desktop type of one entry in the public Windows session inventory.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum WindowsHostSessionKind {
    Console,
    Rdp,
}

/// Whether the caller is eligible for a privileged Windows panel connection.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum WindowsPanelAccess {
    Full,
    DifferentConsoleUser,
    ConsoleUnknown,
    VacantConsoleNeedsAdministrator,
}

#[cfg(any(windows, test))]
pub(crate) enum ConsoleAccount<'a> {
    SignedIn(&'a str),
    Vacant,
    Unknown,
}

#[cfg(any(windows, test))]
impl WindowsPanelAccess {
    /// Classifies a verified peer in an interactive session using verified console metadata.
    pub(crate) fn for_peer(
        peer_sid: &str,
        peer_is_administrator: bool,
        console: ConsoleAccount<'_>,
    ) -> Self {
        match console {
            ConsoleAccount::Vacant if peer_is_administrator => Self::Full,
            ConsoleAccount::Vacant => Self::VacantConsoleNeedsAdministrator,
            ConsoleAccount::SignedIn(sid) if sid == peer_sid => Self::Full,
            ConsoleAccount::SignedIn(_) => Self::DifferentConsoleUser,
            ConsoleAccount::Unknown => Self::ConsoleUnknown,
        }
    }
}

/// Authoritative host state, also sent immediately after every reconnect.
#[derive(Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct Snapshot {
    #[serde(default)]
    pub host_security: kd_core::HostSecuritySettings,
    #[serde(default)]
    pub host_security_supported: bool,
    /// Whether the service accepts changes to the fraud-warning preference.
    #[serde(default)]
    pub fraud_warnings_supported: bool,
    #[serde(default)]
    pub switch_supported: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub near_identity: Option<kd_core::near::Identity>,
    /// Whether this service can browse the LAN for an attached console.
    #[serde(default)]
    pub near_browse_supported: bool,
    /// The service-owned keyboard and mouse sharing snapshot, in bridge JSON.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub near_kvm: Option<String>,
    #[serde(default)]
    pub display_lease_supported: bool,
    #[serde(default)]
    pub second_screen_policy: i32,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub second_screens: Vec<kd_core::second_screen::Summary>,
    /// Recent terminal states, retained across coalesced snapshot updates.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub ended_second_screens: Vec<kd_core::second_screen::Summary>,
    #[serde(default)]
    pub has_settings_pin: bool,
    #[serde(default)]
    pub settings_locked: bool,
    #[serde(default)]
    pub settings_unlocked_until_ms: Option<u64>,
    #[serde(default)]
    pub settings_pin_revision: u64,
    pub server: String,
    pub server_key: Option<Vec<u8>>,
    pub device_id: Option<String>,
    #[serde(default)]
    pub device_name: String,
    pub fingerprint: String,
    pub status: String,
    #[serde(default)]
    pub reconnect_supported: bool,
    #[serde(default)]
    pub claim_supported: bool,
    #[serde(default)]
    pub retry_at_ms: Option<i64>,
    /// Latest server refusal during automatic registration retries.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub retry_reason: Option<String>,
    #[serde(default)]
    pub error_code: Option<String>,
    #[serde(default)]
    pub error_message: Option<String>,
    /// Why the current system console cannot share its desktop.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub desktop_unavailable: Option<String>,
    /// The connected panel user cannot change administrator-owned settings.
    #[serde(default)]
    pub settings_read_only: bool,
    pub one_time_password: String,
    pub has_fixed_password: bool,
    #[serde(default)]
    pub approval_mode: kd_core::ApprovalMode,
    /// Linux DRM capture setting, present when the service supports the backend.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub drm_capture: Option<bool>,
    #[serde(default)]
    pub shared_host_state: bool,
    pub sessions: Vec<Session>,
    #[serde(default)]
    pub collaboration: serde_json::Value,
    #[serde(default)]
    pub group_chat_supported: bool,
    #[serde(default)]
    pub ended_sessions: Vec<EndedSession>,
    pub incoming: Vec<Incoming>,
    pub confirmations: Vec<Confirmation>,
    pub agent_enabled: bool,
    pub agent_paused: bool,
    pub lan_discovery: bool,
    pub activity: Vec<Activity>,
}

impl Snapshot {
    #[cfg(any(windows, test))]
    pub(crate) fn windows_host_status(
        &self,
        sessions: Option<&[kd_core::WindowsSessionCandidate]>,
        current_session_id: u32,
        panel_access: WindowsPanelAccess,
    ) -> WindowsHostStatus {
        WindowsHostStatus {
            device_id: self.device_id.clone(),
            device_name: self.device_name.clone(),
            server_status: self.status.clone(),
            sessions: sessions.map(|sessions| {
                sessions
                    .iter()
                    .map(|session| WindowsHostSession {
                        id: session.id,
                        kind: if session.kind() == kd_core::WindowsSessionKind::Rdp {
                            WindowsHostSessionKind::Rdp
                        } else {
                            WindowsHostSessionKind::Console
                        },
                        username: (!session.username.is_empty()).then(|| session.username.clone()),
                        selectable:
                            kd_core::internal::kd_session::runtime::windows_session_selectable(
                                session,
                            ),
                    })
                    .collect()
            }),
            current_session_id,
            panel_access,
        }
    }

    pub(crate) fn for_panel(&self, fraud_warnings_supported: bool) -> Self {
        let mut snapshot = self.clone();
        if !fraud_warnings_supported {
            // Older panels strictly decode host security settings. Serde omits the default.
            snapshot.host_security.fraud_warnings = true;
        }
        snapshot
    }

    pub(crate) fn update_server_status(
        &mut self,
        status: &kd_core::HostServerStatus,
        retry_reason: Option<&str>,
    ) {
        use kd_core::HostServerStatus;
        self.retry_at_ms = status.retry_at_ms();
        self.retry_reason = None;
        self.error_code = None;
        self.error_message = None;
        self.status = match status {
            HostServerStatus::Offline => "offline",
            HostServerStatus::Connecting { .. } => {
                self.retry_reason = retry_reason.map(str::to_owned);
                "connecting"
            }
            HostServerStatus::Online => "online",
            HostServerStatus::Error { code, message } => {
                self.error_code = Some((*code).into());
                self.error_message = Some(message.clone());
                "error"
            }
        }
        .into();
    }

    pub(crate) fn update_settings_lock(&mut self, lock: kd_core::SettingsLockState) {
        self.has_settings_pin = lock.has_pin;
        self.settings_locked = lock.locked;
        self.settings_unlocked_until_ms = lock.unlocked_until_ms;
        self.settings_pin_revision = lock.pin_revision;
    }

    /// Settings state shared by the command replies and desktop bridge.
    pub fn security_state(&self) -> serde_json::Value {
        serde_json::json!({
            "hostSecurity": self.host_security,
            "hasSettingsPin": self.has_settings_pin,
            "settingsLocked": self.settings_locked,
            "settingsUnlockedUntilMs": self.settings_unlocked_until_ms,
            "settingsPinRevision": self.settings_pin_revision,
            "deviceId": self.device_id,
        })
    }
}

/// Recent authenticated host termination diagnostics.
#[derive(Clone, PartialEq, Serialize, Deserialize)]
pub struct EndedSession {
    pub id: String,
    pub reason: String,
    #[serde(default)]
    pub reason_code: Option<String>,
    /// Display name of the controller that disconnected this one, if one did.
    #[serde(default)]
    pub disconnected_by: Option<String>,
}

/// An authenticated incoming session and its immutable approval ceiling.
#[derive(Clone, PartialEq, Serialize, Deserialize)]
pub struct Session {
    pub id: String,
    pub controller_id: String,
    pub controller_name: String,
    #[serde(default)]
    pub controller_platform: String,
    #[serde(default)]
    pub approval: String,
    pub started_at_ms: i64,
    pub path: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub direct_route: Option<kd_core::DirectRoute>,
    #[serde(default)]
    pub bytes_sent: u64,
    #[serde(default)]
    pub bytes_received: u64,
    pub permissions: Vec<i32>,
    pub max_permissions: Vec<i32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub workspace_adjustment: Option<kd_core::WorkspaceAdjustment>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub virtual_display: Option<kd_core::RemoteVirtualDisplay>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub matched_display: Option<kd_core::MatchedDisplay>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub app_view: Option<kd_core::AppViewDisplay>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub annotation: Option<kd_core::AnnotationStatus>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub voice: Option<kd_core::VoiceState>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub camera: Option<kd_core::CameraState>,
}

/// A connection decision owned by this control connection.
#[derive(Clone, PartialEq, Serialize, Deserialize)]
pub struct Incoming {
    pub id: String,
    pub controller_id: String,
    pub controller_name: String,
    pub fingerprint: String,
    pub sas: String,
    /// Whether this approval should show a first-contact warning.
    #[serde(default)]
    pub first_contact: bool,
    pub permissions: Vec<i32>,
    pub expires_at_ms: i64,
    #[serde(default)]
    pub online_participants: Vec<(String, i32)>,
}

/// An individual agent action, with the core's original deadline.
#[derive(Clone, PartialEq, Serialize, Deserialize)]
pub struct Confirmation {
    pub id: String,
    pub session_id: String,
    pub method: String,
    pub params: serde_json::Value,
    pub requested_at_ms: i64,
    pub expires_at_ms: i64,
}

/// Metadata from a completed, audited agent call.
#[derive(Clone, PartialEq, Serialize, Deserialize)]
pub struct Activity {
    pub sequence: u64,
    pub session_id: String,
    pub peer_name: String,
    pub method: String,
    pub allowed: bool,
    pub status: String,
    pub at_ms: i64,
}

/// Commands are local requests, always subject to the host's existing policy.
#[derive(Serialize, Deserialize)]
#[serde(tag = "kind", deny_unknown_fields)]
pub enum Command {
    HostSecurity {
        settings: kd_core::HostSecuritySettings,
    },
    DeviceId {
        id: String,
    },
    DeviceName {
        name: String,
    },
    ApprovalMode {
        mode: kd_core::ApprovalMode,
    },
    #[cfg(target_os = "linux")]
    DrmCapture {
        enabled: bool,
    },
    UnlockSettings {
        pin: String,
    },
    LockSettings,
    SetSettingsPin {
        pin: Option<String>,
    },
    CheckSettingsUnlocked,
    ReconnectServer,
    PublishClaimCode {
        device_id: String,
    },
    RefreshPassword,
    SetPassword {
        password: Option<String>,
    },
    Permissions {
        session_id: String,
        permissions: Vec<i32>,
    },
    AnnotationClear,
    Collaboration {
        desktop_id: u64,
        action: kd_core::HostControl,
    },
    AnnotationClose,
    RemoveVirtualDisplay {
        session_id: String,
        display_id: u64,
    },
    EndMatchWindow {
        session_id: String,
    },
    EndAppView {
        session_id: String,
    },
    Disconnect {
        session_id: String,
    },
    Approve {
        id: String,
        permissions: Option<Vec<i32>>,
    },
    AgentAnswer {
        id: String,
        allow: bool,
    },
    AgentEnabled {
        enabled: bool,
    },
    LanDiscovery {
        enabled: bool,
    },
    Chat {
        session_id: String,
        text: String,
    },
    GroupChat {
        text: String,
    },
    SwitchReady,
    NearReady {
        desktop: [u8; 32],
    },
    NearDiscovery {
        cast: bool,
        kvm: bool,
    },
    NearBrowse {
        millis: u64,
    },
    NearDial(kd_core::near::DialRequest),
    NearSecondScreen {
        session: String,
        side: Option<i32>,
    },
    NearKvm {
        operation: String,
    },
    NearKvmCandidates {
        devices: Vec<kd_core::kvm::AccountCandidate>,
    },
    #[cfg(target_os = "macos")]
    NearPlaybackWindow {
        session: String,
        title: Option<String>,
    },
    #[cfg(any(windows, test))]
    DisplayLease(crate::display_lease::Request),
    SwitchCheck {
        direct: bool,
    },
    SwitchIssue {
        digest: [u8; 32],
        peer: [u8; 32],
        direct: bool,
    },
    SwitchCommit {
        digest: [u8; 32],
        session_id: String,
    },
    SwitchRevoke {
        digest: [u8; 32],
    },
    SwitchAnswer {
        session_id: String,
        request_id: u64,
        allow: bool,
    },
    SwitchConnect {
        session_id: String,
        request_id: u64,
        desktop: kd_core::SwitchEndpointAddress,
    },
    SwitchConnected {
        session_id: String,
        request_id: u64,
        result: Result<String, kd_core::SwitchError>,
    },
    Voice {
        session_id: String,
        action: VoiceAction,
    },
    Camera {
        session_id: String,
        action: CameraAction,
    },
}

/// Voice actions performed on the process that owns the authenticated session.
#[derive(Clone, Copy, Deserialize, Serialize)]
#[serde(tag = "action", rename_all = "snake_case", deny_unknown_fields)]
pub enum VoiceAction {
    State,
    Call,
    Answer { id: u64 },
    Reject { id: u64 },
    HangUp { id: u64 },
    Mute { id: u64, muted: bool },
    MicrophonePermission,
    RequestMicrophone,
}

/// Camera operations performed by the process owning the authenticated session.
#[derive(Clone, Copy, Deserialize, Serialize)]
#[serde(tag = "action", rename_all = "snake_case", deny_unknown_fields)]
pub enum CameraAction {
    State,
    List,
    Open { device_id: u32 },
    Switch { device_id: u32 },
    Close,
    Answer { id: u64, allow: bool },
}

/// Stable local failure; diagnostic text contains no request credentials.
#[derive(Clone, Debug, Serialize, Deserialize, thiserror::Error)]
#[error("{code}: {message}")]
pub struct Failure {
    pub code: String,
    pub message: String,
}
impl Failure {
    pub(crate) fn new(code: &str, message: &str) -> Self {
        Self {
            code: code.into(),
            message: message.into(),
        }
    }
}

/// Live authorized host events; not retained as an activity history.
#[derive(Clone, Debug, Serialize, Deserialize)]
pub enum PanelEvent {
    Collaboration(serde_json::Value),
    GroupChat {
        desktop_id: u64,
        message: serde_json::Value,
    },
    Chat {
        session_id: String,
        text: String,
    },
    Activity {
        session_id: String,
        kind: String,
        at_ms: i64,
    },
    Rejection(Rejection),
    ControlSwitch(kd_core::SwitchEvent),
    NearOffer(Box<kd_core::near::Offer>),
    NearDialFailed {
        id: u64,
        cast_status: i32,
    },
}

/// A coarse connection refusal for the authenticated local panel.
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Rejection {
    pub code: String,
    pub source_address: Option<String>,
    pub at_ms: i64,
}

impl From<kd_core::HostRejection> for Rejection {
    fn from(value: kd_core::HostRejection) -> Self {
        Self {
            code: value.reason.code().into(),
            source_address: value.source.map(|ip| ip.to_string()),
            at_ms: milliseconds(value.at),
        }
    }
}

#[derive(Serialize, Deserialize)]
pub(crate) enum ClientMessage {
    Hello {
        version: u32,
        #[serde(default)]
        events: bool,
        #[serde(default)]
        host_rejections: bool,
        #[serde(default)]
        group_chat: bool,
        #[serde(default)]
        fraud_warnings_supported: bool,
    },
    Call {
        id: u64,
        command: Command,
    },
    #[cfg(windows)]
    UpdateActivity,
    #[cfg(windows)]
    InstallUpdate(crate::windows::updates::InstallRequest),
}
#[derive(Serialize, Deserialize)]
pub(crate) enum ServerMessage {
    State(Box<Snapshot>),
    Event(PanelEvent),
    Reply {
        id: u64,
        result: Result<serde_json::Value, Failure>,
    },
}

pub(crate) async fn read<T: DeserializeOwned>(
    stream: &mut (impl AsyncRead + Unpin),
) -> io::Result<T> {
    let length = stream.read_u32().await? as usize;
    if length == 0 || length > MAX_MESSAGE {
        return Err(io::Error::new(
            io::ErrorKind::InvalidData,
            "invalid control message length",
        ));
    }
    let mut bytes = vec![0; length];
    stream.read_exact(&mut bytes).await?;
    serde_json::from_slice(&bytes)
        .map_err(|_| io::Error::new(io::ErrorKind::InvalidData, "invalid control message"))
}
pub(crate) async fn write<T: Serialize>(
    stream: &mut (impl AsyncWrite + Unpin),
    message: &T,
) -> io::Result<()> {
    let bytes = serde_json::to_vec(message).map_err(io::Error::other)?;
    if bytes.len() > MAX_MESSAGE {
        return Err(io::Error::new(
            io::ErrorKind::InvalidData,
            "control message too large",
        ));
    }
    stream.write_u32(bytes.len() as u32).await?;
    stream.write_all(&bytes).await
}

pub(crate) fn milliseconds(time: std::time::SystemTime) -> i64 {
    time.duration_since(std::time::UNIX_EPOCH)
        .unwrap_or_default()
        .as_millis() as i64
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn vacant_console_requires_an_administrator_for_full_panel_access() {
        let peer = "S-1-5-21-123-456-789-1001";
        assert_eq!(
            WindowsPanelAccess::for_peer(peer, true, ConsoleAccount::Vacant),
            WindowsPanelAccess::Full
        );
        assert_eq!(
            WindowsPanelAccess::for_peer(peer, false, ConsoleAccount::Vacant),
            WindowsPanelAccess::VacantConsoleNeedsAdministrator
        );
    }

    #[test]
    fn signed_in_console_panel_access_follows_the_sid_for_every_peer() {
        use ConsoleAccount::*;
        use WindowsPanelAccess::*;

        let peer = "S-1-5-21-123-456-789-1001";
        let other = "S-1-5-21-123-456-789-1002";
        for is_administrator in [false, true] {
            assert_eq!(
                WindowsPanelAccess::for_peer(peer, is_administrator, SignedIn(peer)),
                Full
            );
            assert_eq!(
                WindowsPanelAccess::for_peer(peer, is_administrator, SignedIn(other)),
                DifferentConsoleUser
            );
            assert_eq!(
                WindowsPanelAccess::for_peer(peer, is_administrator, Unknown),
                ConsoleUnknown
            );
        }
    }

    #[test]
    fn windows_status_projects_only_public_fields_from_the_full_snapshot() {
        use kd_core::{WindowsSessionCandidate, WindowsSessionConnection, WindowsSessionKind};

        let full = Snapshot {
            device_id: Some("example-device".into()),
            device_name: "Example PC".into(),
            status: "online".into(),
            one_time_password: "private-password".into(),
            has_fixed_password: true,
            has_settings_pin: true,
            server: "https://example.com".into(),
            fingerprint: "private-fingerprint".into(),
            ..Default::default()
        };
        let sessions = [
            WindowsSessionCandidate {
                id: 1,
                kind: WindowsSessionKind::Console as i32,
                connection: WindowsSessionConnection::Active as i32,
                ..Default::default()
            },
            WindowsSessionCandidate {
                id: 3,
                kind: WindowsSessionKind::Rdp as i32,
                connection: WindowsSessionConnection::Disconnected as i32,
                username: "Example User".into(),
                key: 42,
                logon_time_ms: Some(10),
            },
        ];
        let status =
            full.windows_host_status(Some(&sessions), 3, WindowsPanelAccess::DifferentConsoleUser);
        assert_eq!(
            serde_json::to_value(status).unwrap(),
            serde_json::json!({
                "device_id": "example-device",
                "device_name": "Example PC",
                "server_status": "online",
                "sessions": [
                    {"id": 1, "kind": "console", "username": null, "selectable": true},
                    {"id": 3, "kind": "rdp", "username": "Example User", "selectable": false},
                ],
                "current_session_id": 3,
                "panel_access": "different_console_user",
            })
        );
    }

    #[test]
    fn old_local_peers_omit_live_events_and_new_metadata() {
        #[derive(Deserialize)]
        enum OldClientMessage {
            Hello { version: u32 },
        }

        let hello: ClientMessage =
            serde_json::from_value(serde_json::json!({"Hello":{"version":1}})).unwrap();
        assert!(matches!(
            hello,
            ClientMessage::Hello {
                events: false,
                host_rejections: false,
                fraud_warnings_supported: false,
                ..
            }
        ));
        let wire = serde_json::to_value(ClientMessage::Hello {
            version: VERSION,
            events: true,
            host_rejections: true,
            group_chat: true,
            fraud_warnings_supported: true,
        })
        .unwrap();
        assert!(matches!(
            serde_json::from_value::<OldClientMessage>(wire).unwrap(),
            OldClientMessage::Hello { version: VERSION }
        ));
        let old = serde_json::json!({"id":"session","controller_id":"controller","controller_name":"Example","started_at_ms":1,"path":"direct","permissions":[],"max_permissions":[]});
        let session: Session = serde_json::from_value(old).unwrap();
        assert!(session.controller_platform.is_empty());
        assert!(session.approval.is_empty());
        assert!(session.direct_route.is_none());
        assert_eq!(session.bytes_sent, 0);
        assert_eq!(session.bytes_received, 0);
        let mut old = serde_json::to_value(Snapshot::default()).unwrap();
        for key in [
            "host_security",
            "host_security_supported",
            "fraud_warnings_supported",
            "has_settings_pin",
            "settings_locked",
            "settings_unlocked_until_ms",
            "settings_pin_revision",
            "ended_sessions",
            "reconnect_supported",
            "claim_supported",
            "retry_at_ms",
            "retry_reason",
            "error_code",
            "error_message",
        ] {
            old.as_object_mut().unwrap().remove(key);
        }
        let snapshot: Snapshot = serde_json::from_value(old).unwrap();
        assert!(!snapshot.host_security_supported);
        assert!(!snapshot.fraud_warnings_supported);
        assert!(!snapshot.has_settings_pin);
        assert!(!snapshot.settings_locked);
        assert_eq!(snapshot.settings_unlocked_until_ms, None);
        assert_eq!(snapshot.settings_pin_revision, 0);
        assert_eq!(snapshot.host_security.idle_disconnect_minutes, 0);
        assert!(snapshot.ended_sessions.is_empty());
        assert!(!snapshot.reconnect_supported);
        assert!(!snapshot.claim_supported);
        assert!(snapshot.retry_at_ms.is_none());
        assert!(snapshot.retry_reason.is_none());
        assert!(snapshot.error_code.is_none());
        assert!(snapshot.error_message.is_none());
        assert!(snapshot.near_kvm.is_none());
    }

    #[tokio::test]
    async fn input_sharing_operation_and_snapshot_round_trip_as_bridge_json() {
        let operation = r#"{ "kind": "setReleaseHotkey", "hotkey": "Ctrl+F12" }"#;
        let mut frame = Vec::new();
        let call = ClientMessage::Call {
            id: 42,
            command: Command::NearKvm {
                operation: operation.into(),
            },
        };
        write(&mut frame, &call).await.unwrap();
        assert!(matches!(
            read::<ClientMessage>(&mut frame.as_slice()).await.unwrap(),
            ClientMessage::Call { id: 42, command: Command::NearKvm { operation: decoded } } if decoded == operation
        ));

        #[derive(Deserialize)]
        enum OldMessage {
            State { device_id: String },
        }
        let original = r#"{ "role": "idle", "enabled": false }"#;
        let snapshot = Snapshot {
            device_id: Some("example-device".into()),
            near_kvm: Some(original.into()),
            ..Default::default()
        };
        frame.clear();
        write(&mut frame, &ServerMessage::State(Box::new(snapshot)))
            .await
            .unwrap();
        assert!(matches!(
            read::<ServerMessage>(&mut frame.as_slice()).await.unwrap(),
            ServerMessage::State(snapshot) if snapshot.near_kvm.as_deref() == Some(original)
        ));
        assert!(matches!(
            read::<OldMessage>(&mut frame.as_slice()).await.unwrap(),
            OldMessage::State { device_id } if device_id == "example-device"
        ));
    }

    #[test]
    fn first_contact_defaults_to_false_and_older_panels_ignore_it() {
        #[derive(Deserialize)]
        struct OldIncoming {
            id: String,
        }

        let old = serde_json::json!({
            "id": "approval",
            "controller_id": "controller",
            "controller_name": "Example controller",
            "fingerprint": "example-fingerprint",
            "sas": "123456",
            "permissions": [],
            "expires_at_ms": 1000,
            "online_participants": [],
        });
        let mut incoming: Incoming = serde_json::from_value(old).unwrap();
        assert!(!incoming.first_contact);

        incoming.first_contact = true;
        let wire = serde_json::to_value(incoming).unwrap();
        assert_eq!(wire["first_contact"], true);
        let old: OldIncoming = serde_json::from_value(wire).unwrap();
        assert_eq!(old.id, "approval");
    }

    #[tokio::test]
    async fn old_panel_can_read_and_update_settings_while_fraud_warnings_are_disabled() {
        use crate::control::{Deny, Panel};
        use kd_core::{HostConfig, HostSecuritySettings, Node, NodeConfig};
        use serde_json::{Value, json};
        use std::{rc::Rc, time::Duration};

        tokio::task::LocalSet::new()
            .run_until(async {
                let directory = tempfile::tempdir().unwrap();
                let node = Node::new(NodeConfig {
                    data_dir: Some(directory.path().into()),
                    server: Some(String::new()),
                    ..Default::default()
                })
                .unwrap();
                let host = Rc::new(
                    node.host(HostConfig {
                        pattern: true,
                        ..Default::default()
                    })
                    .await
                    .unwrap(),
                );
                host.set_host_security(HostSecuritySettings {
                    fraud_warnings: false,
                    ..host.host_security()
                })
                .unwrap();
                let panel = Panel::start(&node, host.clone(), false, false, Rc::new(Deny)).unwrap();
                let (server, mut legacy) = tokio::io::duplex(4096);
                let serving = tokio::task::spawn_local(panel.serve(server, || true));

                tokio::time::timeout(Duration::from_secs(5), async {
                    write(&mut legacy, &json!({"Hello":{"version":VERSION}}))
                        .await
                        .unwrap();
                    let initial: Value = read(&mut legacy).await.unwrap();
                    assert_eq!(
                        initial["State"]["host_security"]["idleDisconnectMinutes"],
                        0
                    );
                    assert!(
                        initial["State"]["host_security"]
                            .get("fraudWarnings")
                            .is_none()
                    );
                    write(
                        &mut legacy,
                        &json!({"Call":{"id":1,"command":{
                            "kind":"HostSecurity","settings":{"idleDisconnectMinutes":4}
                        }}}),
                    )
                    .await
                    .unwrap();

                    let mut replied = false;
                    let mut updated = false;
                    while !replied || !updated {
                        let message: Value = read(&mut legacy).await.unwrap();
                        if let Some(reply) = message.get("Reply") {
                            assert_eq!(reply["id"], 1);
                            let security = &reply["result"]["Ok"]["hostSecurity"];
                            assert_eq!(security["idleDisconnectMinutes"], 4);
                            assert!(security.get("fraudWarnings").is_none());
                            replied = true;
                        } else if let Some(state) = message.get("State") {
                            let security = &state["host_security"];
                            assert!(security.get("fraudWarnings").is_none());
                            updated |= security["idleDisconnectMinutes"] == 4;
                        }
                    }
                })
                .await
                .unwrap();

                assert!(!node.stored_host_security().fraud_warnings);
                assert!(!host.host_security().fraud_warnings);
                drop(legacy);
                serving.await.unwrap().unwrap();
                host.shutdown().await.unwrap();
            })
            .await;
    }

    #[tokio::test]
    async fn snapshot_carries_retry_and_error_and_is_readable_by_older_clients() {
        use kd_core::HostServerStatus;
        #[derive(Deserialize)]
        enum OldServerMessage {
            State(OldSnapshot),
        }
        #[derive(Deserialize)]
        struct OldSnapshot {
            status: String,
            device_id: Option<String>,
            retry_at_ms: Option<i64>,
        }
        let mut state = Snapshot {
            reconnect_supported: true,
            claim_supported: true,
            device_id: Some("example-device".into()),
            ..Default::default()
        };
        state.update_server_status(
            &HostServerStatus::Connecting {
                retry_at: Some(tokio::time::Instant::now() + std::time::Duration::from_secs(2)),
            },
            Some("rate_limited"),
        );
        let mut frame = Vec::new();
        write(&mut frame, &ServerMessage::State(Box::new(state.clone())))
            .await
            .unwrap();
        let ServerMessage::State(decoded) = read(&mut frame.as_slice()).await.unwrap() else {
            panic!("expected host snapshot");
        };
        assert_eq!(decoded.retry_reason.as_deref(), Some("rate_limited"));
        assert!(decoded.retry_at_ms.is_some());
        let OldServerMessage::State(old) = read(&mut frame.as_slice()).await.unwrap();
        assert_eq!(old.status, "connecting");
        assert_eq!(old.device_id.as_deref(), Some("example-device"));
        assert_eq!(old.retry_at_ms, decoded.retry_at_ms);
        state.update_server_status(
            &HostServerStatus::Error {
                code: "server_key_mismatch",
                message: "server key changed".into(),
            },
            None,
        );
        assert_eq!(state.status, "error");
        assert_eq!(state.error_code.as_deref(), Some("server_key_mismatch"));
        assert_eq!(state.error_message.as_deref(), Some("server key changed"));
        assert!(state.retry_at_ms.is_none());
        assert!(state.retry_reason.is_none());
        state.update_server_status(&HostServerStatus::Online, None);
        assert!(state.error_code.is_none());
        assert!(state.error_message.is_none());
    }
    #[tokio::test]
    async fn framing_rejects_invalid_length_and_malformed_messages() {
        for bytes in [0u32.to_be_bytes(), ((MAX_MESSAGE + 1) as u32).to_be_bytes()] {
            let mut stream = &bytes[..];
            assert_eq!(
                read::<ClientMessage>(&mut stream)
                    .await
                    .err()
                    .unwrap()
                    .kind(),
                io::ErrorKind::InvalidData
            );
        }
        let mut bytes = vec![];
        bytes.extend_from_slice(&3u32.to_be_bytes());
        bytes.extend_from_slice(b"bad");
        assert_eq!(
            read::<ClientMessage>(&mut &bytes[..])
                .await
                .err()
                .unwrap()
                .kind(),
            io::ErrorKind::InvalidData
        );
    }
}
