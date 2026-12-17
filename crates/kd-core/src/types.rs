use kd_session::runtime::PathPreference;
use kd_transport::TransportKind;
use serde::Serialize;

/// Persistent registration and server trust established by initialization.
#[derive(Clone, Debug, Serialize)]
pub struct Registration {
    /// Server-assigned device ID, or a stable offline ID.
    pub device_id: String,
    /// Validated server identity, absent offline.
    pub server_fingerprint: Option<String>,
    /// Whether discovery accepted a previously unknown server key.
    pub server_first_use: bool,
}

/// Requested connection policy.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum ConnectionPath {
    /// Race direct and relay, comparing overlay and QUIC relay when both are ready.
    #[default]
    Auto,
    /// Attempt direct QUIC candidates only.
    DirectOnly,
    /// Attempt the authenticated relay only.
    RelayOnly,
}

/// Network address class of a direct QUIC session.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, serde::Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum DirectRoute {
    /// Local network.
    Lan,
    /// Overlay network.
    Overlay,
    /// Public internet address.
    Internet,
}

impl DirectRoute {
    /// Stable address-class name for display and diagnostics.
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Lan => "lan",
            Self::Overlay => "overlay",
            Self::Internet => "internet",
        }
    }
}

/// The selected, Noise-authenticated transport path.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, serde::Deserialize)]
#[serde(from = "SessionPathWire", into = "SessionPathWire")]
pub enum SessionPath {
    /// Direct QUIC over the specified address class.
    Direct(DirectRoute),
    /// QUIC to the encrypted session relay.
    RelayQuic,
    /// WebSocket to the encrypted session relay.
    RelayWs,
}

impl SessionPath {
    /// Human-readable path identifier.
    pub fn as_str(&self) -> &'static str {
        match self {
            Self::Direct(_) => "direct",
            Self::RelayQuic => "relay-quic",
            Self::RelayWs => "relay-ws",
        }
    }

    /// The address class for direct sessions.
    pub fn direct_route(self) -> Option<DirectRoute> {
        match self {
            Self::Direct(route) => Some(route),
            _ => None,
        }
    }

    pub(crate) fn detail(self) -> &'static str {
        self.direct_route()
            .map_or_else(|| self.as_str(), DirectRoute::as_str)
    }

    pub(crate) fn preference(self) -> PathPreference {
        match self {
            Self::Direct(DirectRoute::Lan) => PathPreference::Lan,
            Self::Direct(DirectRoute::Internet) => PathPreference::Public,
            Self::Direct(DirectRoute::Overlay) => PathPreference::Overlay,
            Self::RelayQuic | Self::RelayWs => PathPreference::Relay,
        }
    }

    pub(crate) fn from_preference(
        preference: PathPreference,
        kind: TransportKind,
    ) -> &'static Self {
        match preference {
            PathPreference::Lan => &Self::Direct(DirectRoute::Lan),
            PathPreference::Public => &Self::Direct(DirectRoute::Internet),
            PathPreference::Overlay => &Self::Direct(DirectRoute::Overlay),
            PathPreference::Relay if kind == TransportKind::WebSocket => &Self::RelayWs,
            PathPreference::Relay => &Self::RelayQuic,
        }
    }
}

// Older local handoff readers require `lan` and ignore additional fields.
#[derive(Serialize, serde::Deserialize)]
#[serde(tag = "path", rename_all = "kebab-case")]
enum SessionPathWire {
    Direct {
        lan: bool,
        #[serde(default)]
        direct_route: Option<DirectRoute>,
    },
    RelayQuic,
    RelayWs,
}

impl From<SessionPathWire> for SessionPath {
    fn from(path: SessionPathWire) -> Self {
        match path {
            SessionPathWire::Direct { lan, direct_route } => {
                Self::Direct(direct_route.unwrap_or(if lan {
                    DirectRoute::Lan
                } else {
                    DirectRoute::Internet
                }))
            }
            SessionPathWire::RelayQuic => Self::RelayQuic,
            SessionPathWire::RelayWs => Self::RelayWs,
        }
    }
}

impl From<SessionPath> for SessionPathWire {
    fn from(path: SessionPath) -> Self {
        match path {
            SessionPath::Direct(route) => Self::Direct {
                lan: route == DirectRoute::Lan,
                direct_route: Some(route),
            },
            SessionPath::RelayQuic => Self::RelayQuic,
            SessionPath::RelayWs => Self::RelayWs,
        }
    }
}

/// A newly observed server identity that must be checked out of band.
#[derive(Clone, Debug)]
pub struct ServerTrust {
    /// Discovery address.
    pub address: String,
    /// Fingerprint of the server pin.
    pub fingerprint: String,
    /// Discovery used a TLS certificate bound to this server identity.
    pub self_signed_tls: bool,
}

/// A proven remote identity and the SAS for this individual connection.
#[derive(Clone, Debug, Serialize)]
pub struct PeerInfo {
    /// Device ID.
    pub id: String,
    /// Device name supplied inside the Noise handshake.
    pub name: String,
    /// Ed25519 public key.
    pub public_key: [u8; 32],
    /// Fingerprint of that public key.
    pub fingerprint: String,
    /// Six-digit short authentication string.
    pub sas: String,
    /// True when no key was previously stored for this peer.
    pub first_use: bool,
}

impl From<&kd_session::runtime::SessionInfo> for PeerInfo {
    fn from(info: &kd_session::runtime::SessionInfo) -> Self {
        Self {
            id: info.peer.id.clone(),
            name: info.peer.name.clone(),
            public_key: info.peer_identity.to_bytes(),
            fingerprint: info.peer_identity.fingerprint(),
            sas: info.sas.clone(),
            first_use: info.tofu == kd_crypto::TofuResult::New,
        }
    }
}

/// Measured viewer throughput together with the final selected path.
#[derive(Clone, Debug, Serialize)]
pub struct Statistics {
    /// Selected transport.
    #[serde(flatten)]
    pub path: SessionPath,
    /// Encrypted application bytes sent during this session.
    pub bytes_sent: u64,
    /// Encrypted application bytes received during this session.
    pub bytes_received: u64,
    /// Round-trip time in milliseconds.
    pub rtt_ms: f64,
    /// Total successfully decoded frames.
    pub decoded_frames: u64,
    /// Frames rejected during decode or while awaiting a keyframe.
    pub dropped_frames: u64,
    /// Recently decoded frames per second.
    pub fps: f64,
    /// Latest decoded picture dimensions in pixels by display ID.
    #[serde(skip)]
    pub display_frame_sizes: std::collections::BTreeMap<u64, (u32, u32)>,
    /// Recent received video bits per second.
    pub bitrate_bps: u64,
    /// SAS for human comparison.
    pub sas: String,
    /// Negotiated video bitstream name.
    pub codec: String,
}

/// Local host approval mode.
#[derive(Clone, Copy, Debug, Default, Serialize, serde::Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Approval {
    /// Approves an authenticated request automatically.
    Auto,
    /// Refuses every request, even with a correct password.
    Deny,
    /// Waits for HostHandle::approve after a ConnectionRequest event.
    #[default]
    Prompt,
    /// Applies the interactive application's password and local-consent rules.
    Mode(ApprovalMode),
}

/// How a local host accepts incoming connections.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum ApprovalMode {
    /// Accepts the fixed password directly and prompts for other requests.
    #[default]
    FixedPasswordDirect,
    /// Accepts either verified password directly.
    PasswordDirect,
    /// Requires local confirmation even when a password was verified.
    AlwaysConfirm,
}

impl ApprovalMode {
    /// Returns the preference from a desktop settings document, including older files.
    pub fn from_desktop_settings(settings: &serde_json::Value) -> Self {
        serde_json::from_value(settings["approvalMode"].clone()).unwrap_or_else(|_| {
            if settings["requireConfirm"].as_bool() == Some(false) {
                Self::PasswordDirect
            } else {
                Self::default()
            }
        })
    }
}

/// Authentication request displayed by an application before approving access.
#[derive(Clone, Debug)]
pub struct ApprovalRequest {
    /// Request identifier used with HostHandle::approve.
    pub request_id: u64,
    /// Proven controller identity and SAS.
    pub peer: PeerInfo,
    /// This controller is new and first-contact protections are enabled.
    pub first_contact: bool,
    /// Permissions requested by the authenticated controller.
    pub requested_permissions: Vec<Permission>,
    /// Other controllers already connected to the destination desktop.
    pub online_participants: Vec<kd_session::runtime::Participant>,
    /// Absolute local deadline for this approval.
    pub expires_at: std::time::SystemTime,
    /// Cast context when the sender is sharing its own screen.
    pub cast: Option<crate::cast::OfferInfo>,
    pub(crate) lifetime: tokio::sync::watch::Receiver<()>,
}

impl ApprovalRequest {
    /// Resolves when this request can no longer be answered.
    pub async fn closed(&self) {
        let _ = self.lifetime.clone().changed().await;
    }
}

/// Display metadata available after authentication.
pub use kd_proto::v1::{
    ConflictPolicy, Display, DisplayList, FileEntry, FileErrorCode, FileKind, Permission,
    QualityPreset, QualityRequest,
};
/// Keyboard and pointer protocol values.
pub use kd_proto::v1::{KeyMode, KeyState, MomentumPhase, MouseButtonKind, ScrollPhase, WheelUnit};

/// High-level input event; physical keys use W3C code strings.
#[derive(Clone, Debug)]
pub enum InputEvent {
    /// Display-local physical pixel position.
    MouseMove {
        /// Display inventory identifier.
        display_id: u64,
        /// Horizontal pixel coordinate.
        x: i32,
        /// Vertical pixel coordinate.
        y: i32,
    },
    /// Pointer button transition.
    MouseButton {
        /// Pointer button.
        button: MouseButtonKind,
        /// True for press, false for release.
        down: bool,
    },
    /// Scrolling, with positive deltas to the right and down.
    Wheel {
        /// Horizontal delta, positive to the right.
        dx: f64,
        /// Vertical delta, positive downwards.
        dy: f64,
        /// Pixel or line units.
        unit: WheelUnit,
    },
    /// Pixel scrolling with optional gesture and momentum phases.
    Scroll {
        /// Horizontal delta, positive to the right.
        dx: f64,
        /// Vertical delta, positive downwards.
        dy: f64,
        /// Contact phase. Begin and end markers may have zero deltas.
        phase: Option<ScrollPhase>,
        /// Momentum is calculated and sent by the controller.
        momentum: Option<MomentumPhase>,
    },
    /// Physical key in mapping mode.
    Key {
        /// W3C physical code string.
        code: String,
        /// True for key down, false for key up.
        down: bool,
    },
    /// Committed Unicode text.
    Text(String),
}

/// Latest decoded video frame with owned I420 planes.
pub use kd_session::runtime::PresentedFrame as VideoFrame;

/// Converts decoded I420 pixels to tightly packed BGRA8 for CPU presentation.
pub fn frame_bgra(frame: &VideoFrame) -> crate::Result<Vec<u8>> {
    kd_codec::i420_to_bgra(&frame.pixels.as_raw())
        .map_err(|error| kd_session::Error::from(error).into())
}

/// Whether a physical W3C code has a defined HID mapping.
pub fn is_physical_key_supported(code: &str) -> bool {
    kd_input::mapping::code_to_hid(code).is_some()
}

/// How an incoming session obtained its local approval.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum SessionApproval {
    /// A local person accepted the request.
    User,
    /// Local policy allowed access without a prompt.
    Automatic,
}
/// Peer operating system and current activity reported by the session runtime.
pub use kd_proto::v1::{HostInputIssue, Platform};
/// Activity and path health types shared with the session runtime.
pub use kd_session::runtime::{ActivityKind, LinkHealth, LinkStatus};
