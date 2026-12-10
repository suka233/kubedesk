//! Synchronous protocol state, independent of transports and async runtimes.

mod auth;
mod channel;
mod hello;

#[cfg(feature = "runtime")]
pub(crate) use auth::auth_rejection;
pub use auth::{
    ApprovalDecision, AuthContext, AuthPolicy, HostAuth, Password, SharedAuthPolicy, ViewerAuth,
};
pub use channel::{Channels, MessageDecoder, MessageEncoder, decode_datagram, encode_datagram};
#[cfg(feature = "runtime")]
pub(crate) use channel::{is_app_view_input, validate_channel, windows_session_bound_channel};
pub use hello::{negotiate_hello, permissions, validate_hello};
pub use kd_crypto::{ChannelType as ChannelKind, StreamPreamble};

use crate::{Error, Result};

/// A bounded device ID and display name carried inside authenticated Noise payloads.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct PeerLabel {
    /// Stable application device identifier.
    pub id: String,
    /// Human-readable device name.
    pub name: String,
}

impl PeerLabel {
    /// Encodes identity metadata; never use it in the public first Noise message.
    pub fn encode(&self) -> Result<Vec<u8>> {
        kd_proto::validate_device_id(&self.id).map_err(|_| Error::Protocol("invalid device ID"))?;
        if self.name.is_empty() || self.name.len() > 256 || self.name.chars().any(char::is_control)
        {
            return Err(Error::Protocol("invalid device name"));
        }
        let mut bytes = Vec::with_capacity(self.id.len() + self.name.len() + 1);
        bytes.push(self.id.len() as u8);
        bytes.extend_from_slice(self.id.as_bytes());
        bytes.extend_from_slice(self.name.as_bytes());
        Ok(bytes)
    }

    /// Parses metadata only after the handshake has authenticated its payload.
    pub fn decode(bytes: &[u8]) -> Result<Self> {
        let bytes = bytes.strip_suffix(b"\0KDM1").unwrap_or(bytes);
        let (&length, body) = bytes
            .split_first()
            .ok_or(Error::Protocol("missing identity label"))?;
        let length = usize::from(length);
        if length > body.len() {
            return Err(Error::Protocol("truncated identity label"));
        }
        let label = Self {
            id: std::str::from_utf8(&body[..length])
                .map_err(|_| Error::Protocol("invalid label encoding"))?
                .into(),
            name: std::str::from_utf8(&body[length..])
                .map_err(|_| Error::Protocol("invalid label encoding"))?
                .into(),
        };
        label.encode()?;
        Ok(label)
    }
}
#[cfg(feature = "runtime")]
pub(crate) use hello::{annotation_negotiated, requested_permissions};
