//! Sans-IO identities, Noise handshakes, password authentication, and channel records.
//!
//! Handshake and PAKE messages need framing supplied by the caller. A completed
//! session still requires authentication by PAKE, a trusted key, or user approval.
//! Enable `std-fs` for explicit file persistence. Browser builds automatically
//! select the `getrandom` JavaScript backend through target-specific features.
#![doc = include_str!("../README.md")]
#![forbid(unsafe_code)]
#![deny(missing_docs)]

mod channel;
mod error;
mod handshake;
mod identity;
mod pake;
mod tofu;

pub use channel::{
    ChannelType, DatagramOpener, DatagramSealer, MAX_PLAINTEXT_LEN, StreamIdGuard, StreamOpener,
    StreamPreamble, StreamSealer, finish_records, take_record,
};
pub use error::{Error, Result};
pub use handshake::{
    Direction, EstablishedSession, MAX_HANDSHAKE_MESSAGE_LEN, PROTOCOL_VERSION, ServerConnection,
    ServerHandshake, SessionHandshake, SessionRole,
};
pub use identity::{DeviceIdentity, PublicIdentity};
pub use pake::{
    AttemptLimiter, Authenticated, PakeClient, PakeServer, PasswordParams, PasswordVerifier,
    PendingConfirmation,
};
#[cfg(feature = "std-fs")]
pub use tofu::JsonKnownPeers;
pub use tofu::{KnownPeers, MemoryKnownPeers, TofuResult, check_tofu};
