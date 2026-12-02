//! Native audio, local privacy, power actions and LAN utilities.

#[cfg(feature = "annotation")]
pub mod annotation;
#[cfg(feature = "audio")]
pub mod audio;
#[cfg(feature = "assist")]
pub mod lan;
#[cfg(feature = "assist")]
pub mod system;
#[cfg(feature = "audio")]
pub mod voice;
#[cfg(feature = "assist")]
pub mod wake;

/// Failure at an operating-system or untrusted-input boundary.
#[derive(Debug, thiserror::Error)]
pub enum Error {
    /// This platform cannot provide the requested operation.
    #[error("unsupported: {0}")]
    Unsupported(&'static str),
    /// An invalid caller or peer supplied value.
    #[error("invalid value: {0}")]
    Invalid(&'static str),
    /// The OS has not granted access to the microphone.
    #[error("microphone_permission_denied")]
    MicrophonePermission,
    /// A voice device is already in use by another call in this process.
    #[error("voice device is busy")]
    VoiceBusy,
    /// Native service diagnostic.
    #[error("{0}")]
    Platform(String),
    /// Local file or socket error.
    #[error(transparent)]
    Io(#[from] std::io::Error),
    /// Invalid or unencodable Opus packet.
    #[error(transparent)]
    #[cfg(feature = "audio")]
    Opus(#[from] opus::Error),
}

/// Result of an assistance operation.
pub type Result<T> = std::result::Result<T, Error>;
