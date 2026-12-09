#![doc = include_str!("../README.md")]
#![forbid(unsafe_code)]

pub mod framing;
mod negotiation;
mod validation;

/// Version-one protobuf messages and permanent wire enum values.
pub mod v1 {
    include!(concat!(env!("OUT_DIR"), "/kubedesk.v1.rs"));
}

impl v1::DesktopUnavailable {
    /// Stable application error code.
    pub fn code(self) -> &'static str {
        match self {
            Self::Unspecified => "rejected",
            Self::WaylandSignIn => "linux_wayland_sign_in",
            Self::TextConsole => "linux_text_console",
            Self::NoGraphicalSession => "linux_no_graphical_session",
            Self::HelperPending => "linux_desktop_helper_pending",
            Self::ConfirmationUnavailable => "linux_desktop_confirmation_unavailable",
        }
    }
}

impl std::fmt::Display for v1::DesktopUnavailable {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(match self {
            Self::Unspecified => "Connection rejected",
            Self::WaylandSignIn => "The Wayland sign-in screen is unavailable for remote control. Sign in at the host and try again.",
            Self::TextConsole => "The host is on a Linux text console. Switch to a graphical session and try again.",
            Self::NoGraphicalSession => "The host has no available graphical session. Start a graphical session and try again.",
            Self::HelperPending => "The host desktop is getting ready. Try connecting again in a moment.",
            Self::ConfirmationUnavailable => "The host is locked or at a sign-in screen and cannot confirm this connection. Unlock it or sign in and try again.",
        })
    }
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
