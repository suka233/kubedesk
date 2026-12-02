use crate::PublicIdentity;

/// Errors returned by identity, authentication, and record operations.
#[derive(Debug, thiserror::Error)]
pub enum Error {
    /// The random source was unavailable.
    #[error("random source unavailable")]
    RandomUnavailable,
    /// The public key is not a canonical, prime-order Ed25519 point.
    #[error("invalid public identity")]
    InvalidIdentity,
    /// A pinned identity differs from the authenticated handshake identity.
    #[error("peer identity differs from the expected key")]
    PeerKeyMismatch {
        /// The pinned identity.
        expected: PublicIdentity,
        /// The identity presented by the peer.
        presented: PublicIdentity,
    },
    /// An identity does not correspond to the Noise static public key.
    #[error("identity does not match the Noise static key")]
    IdentityBindingFailed,
    /// The state machine cannot perform this operation.
    #[error("invalid protocol state")]
    InvalidState,
    /// A Noise handshake message could not be authenticated or parsed.
    #[error("handshake failed")]
    HandshakeFailed,
    /// A message exceeds the protocol size limit.
    #[error("message too large")]
    MessageTooLarge,
    /// All PAKE message and confirmation failures use this error.
    #[error("authentication failed")]
    AuthenticationFailed,
    /// Password parameters are invalid or exceed the supported resource budget.
    #[error("invalid password parameters")]
    InvalidPasswordParameters,
    /// The attempt quota or password lock prevents another attempt.
    #[error("authentication attempt denied")]
    RateLimited,
    /// The caller's monotonic time moved backwards.
    #[error("attempt clock moved backwards")]
    ClockReversed,
    /// A stream preamble has an unsupported channel type.
    #[error("unsupported channel type {0}")]
    UnsupportedChannel(u32),
    /// A stream ID has the wrong parity or has already been used.
    #[error("invalid stream ID")]
    InvalidStreamId,
    /// Too many stream IDs are pending beyond the contiguous used prefix.
    #[error("stream ID tracking limit reached")]
    StreamIdLimit,
    /// A record has an invalid header, length, or incomplete payload.
    #[error("invalid or incomplete record")]
    InvalidRecord,
    /// An encrypted record did not authenticate.
    #[error("record authentication failed")]
    DecryptionFailed,
    /// A datagram was already received or is outside the replay window.
    #[error("replayed or expired datagram")]
    ReplayDetected,
    /// The nonce space is exhausted; a fresh session is required.
    #[error("nonce space exhausted")]
    NonceExhausted,
    /// A persistence operation failed.
    #[cfg(feature = "std-fs")]
    #[error(transparent)]
    Io(#[from] std::io::Error),
    /// A peer cache is not valid JSON.
    #[cfg(feature = "std-fs")]
    #[error(transparent)]
    Json(#[from] serde_json::Error),
}

/// The result type used by this crate.
pub type Result<T> = std::result::Result<T, Error>;
