#![doc = include_str!("../README.md")]
#![forbid(unsafe_code)]

pub mod framing;
mod negotiation;
mod validation;

/// Version-one protobuf messages and permanent wire enum values.
pub mod v1 {
    include!(concat!(env!("OUT_DIR"), "/kubedesk.v1.rs"));
}

pub use negotiation::{NegotiatedCapabilities, negotiate_capabilities};
pub use v1::ChannelKind;
pub use validation::{DeviceIdError, validate_device_id};

/// Current application protocol version, also bound into the handshake.
pub const PROTOCOL_VERSION: u32 = 1;

/// Maximum encoded protobuf payload length, excluding the varint prefix.
pub const MAX_MESSAGE_SIZE: usize = 8 * 1024 * 1024;

/// Maximum UTF-8 text length for either chat protocol.
pub const MAX_CHAT_TEXT_BYTES: usize = 64 * 1024;
