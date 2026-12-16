//! Server discovery, pinned control connections, and authenticated relay binding.
#![doc = include_str!("../README.md")]
#![forbid(unsafe_code)]

mod candidates;
mod control;
mod diagnostics;
mod discovery;
mod wire;

pub use candidates::local_candidates;
pub use control::{
    ControlConnection, ControlStatus, Event, ReconnectBackoff, ReconnectTrigger, Registration,
    Transports, clear_websocket_preferences, relay_bind, shutdown_control_connections,
};
pub use diagnostics::ConnectionFailures;
pub use discovery::{
    PinStatus, RelayInfo, ServerInfo, ServerPin, discover, discover_bound_api,
    discover_for_control, discover_with_pin, discover_with_proxy,
};

use kd_proto::v1::{ConnectErrorCode, RegisterStatus};

/// Errors at discovery, authentication, and control protocol boundaries.
#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error("invalid server address")]
    InvalidServerAddress,
    #[error("invalid server address or discovery document: {0}")]
    Discovery(String),
    #[error("unsupported server protocol version {0}")]
    ProtocolVersion(u32),
    #[error("server key differs from the pinned identity")]
    ServerKeyMismatch,
    #[error("verify a server pin before connecting")]
    UnpinnedServer,
    #[error("registration rejected: {0:?}")]
    RegistrationRejected(RegisterStatus),
    #[error("connection request rejected: {0:?}")]
    ConnectRejected(ConnectErrorCode),
    #[error("control connection disconnected")]
    Disconnected,
    #[error("operation timed out")]
    Timeout,
    #[error("protocol error: {0}")]
    Protocol(&'static str),
    #[error(transparent)]
    Io(#[from] std::io::Error),
    #[error(transparent)]
    Crypto(#[from] kd_crypto::Error),
    #[error(transparent)]
    Transport(#[from] kd_transport::Error),
    #[error(transparent)]
    Http(#[from] reqwest::Error),
    #[error("TLS certificate verification failed: {0}")]
    Certificate(#[source] rustls::Error),
    #[error(transparent)]
    Json(#[from] serde_json::Error),
    #[error(transparent)]
    Protobuf(#[from] prost::DecodeError),
}

impl Error {
    /// Whether to wait at the capped retry interval for a server policy to change.
    pub fn wait_for_policy(&self) -> bool {
        matches!(
            self,
            Self::ConnectRejected(
                ConnectErrorCode::PendingApproval
                    | ConnectErrorCode::Blocked
                    | ConnectErrorCode::RateLimited
            ) | Self::RegistrationRejected(RegisterStatus::Blocked | RegisterStatus::RateLimited)
        )
    }

    /// Whether repeating discovery, authentication or registration may succeed.
    pub fn can_retry(&self) -> bool {
        self.permanent_code().is_none()
    }

    /// Stable code for a registration refusal that allows automatic retries.
    pub fn registration_retry_reason(&self) -> Option<&'static str> {
        match self {
            Self::RegistrationRejected(RegisterStatus::Blocked) => Some("blocked"),
            Self::RegistrationRejected(RegisterStatus::RateLimited) => Some("rate_limited"),
            _ => None,
        }
    }

    /// Stable reason to stop retrying when another attempt needs intervention.
    pub fn permanent_code(&self) -> Option<&'static str> {
        use kd_crypto::Error as Crypto;
        Some(match self {
            Self::InvalidServerAddress => "invalid_argument",
            Self::ServerKeyMismatch
            | Self::UnpinnedServer
            | Self::Crypto(
                Crypto::PeerKeyMismatch { .. }
                | Crypto::IdentityBindingFailed
                | Crypto::InvalidIdentity,
            ) => "server_key_mismatch",
            Self::ProtocolVersion(_)
            | Self::Protocol(_)
            | Self::Protobuf(_)
            | Self::RegistrationRejected(RegisterStatus::Unspecified) => {
                "server_protocol_incompatible"
            }
            Self::RegistrationRejected(RegisterStatus::Rejected) => "rejected",
            Self::RegistrationRejected(RegisterStatus::InvalidId) => "invalid_argument",
            Self::RegistrationRejected(RegisterStatus::InvalidKey) => "invalid_device_key",
            Self::RegistrationRejected(RegisterStatus::IdTaken) => "id_taken",
            _ => return None,
        })
    }
}

/// A discovery or control operation's result.
pub type Result<T> = std::result::Result<T, Error>;
