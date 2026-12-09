use serde_json::{Value, json};

/// A stable JSON-RPC error shared by the native and process interfaces.
#[derive(Debug, thiserror::Error)]
#[error("{message}")]
pub struct RpcError {
    /// JSON-RPC or application error number.
    pub code: i32,
    /// Short diagnostic intended for logs.
    pub message: String,
    /// Stable application error name, when applicable.
    pub name: Option<&'static str>,
}

impl RpcError {
    pub(super) fn protocol(code: i32, message: impl Into<String>) -> Self {
        Self {
            code,
            message: message.into(),
            name: None,
        }
    }

    pub(super) fn app(name: &'static str, message: impl Into<String>) -> Self {
        let code = match name {
            "offline" => -32001,
            "not_found" => -32002,
            "wrong_password" => -32003,
            "rejected" => -32004,
            "timeout" => -32005,
            "peer_key_changed" => -32006,
            "server_key_mismatch" => -32007,
            "rate_limited" => -32008,
            "unsupported" => -32010,
            "exists" => -32011,
            "server_unavailable" => -32012,
            _ => -32009,
        };
        Self {
            code,
            message: message.into(),
            name: Some(name),
        }
    }

    pub(super) fn value(&self) -> Value {
        match self.name {
            Some(name) => {
                json!({"code": self.code, "message": self.message, "data": {"code": name}})
            }
            None => json!({"code": self.code, "message": self.message}),
        }
    }
}

impl From<std::io::Error> for RpcError {
    fn from(error: std::io::Error) -> Self {
        Self::app("network", error.to_string())
    }
}
impl From<crate::Error> for RpcError {
    fn from(error: crate::Error) -> Self {
        let name = match &error {
            crate::Error::PeerKeyChanged { .. } => "peer_key_changed",
            crate::Error::WrongPassword => "wrong_password",
            crate::Error::Rejected | crate::Error::PermissionDenied => "rejected",
            crate::Error::DesktopUnavailable { code, .. } => code,
            crate::Error::Blocked => "blocked",
            crate::Error::Offline => "offline",
            crate::Error::ServerUnavailable => "server_unavailable",
            crate::Error::NotFound => "not_found",
            crate::Error::Timeout => "timeout",
            crate::Error::ServerKeyMismatch => "server_key_mismatch",
            crate::Error::RateLimited => "rate_limited",
            crate::Error::Unsupported(_) => "unsupported",
            crate::Error::Exists => "exists",
            _ => "network",
        };
        Self::app(name, error.to_string())
    }
}

pub(super) type Result<T> = std::result::Result<T, RpcError>;

pub(super) fn params<T: serde::de::DeserializeOwned>(value: Value) -> Result<T> {
    serde_json::from_value(value).map_err(|error| RpcError::protocol(-32602, error.to_string()))
}
