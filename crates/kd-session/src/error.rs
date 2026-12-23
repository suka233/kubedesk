/// Session framing, authentication, or runtime failure.
#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error(transparent)]
    Crypto(#[from] kd_crypto::Error),
    #[error(transparent)]
    Frame(#[from] kd_proto::framing::FrameError),
    #[error("session protocol error: {0}")]
    Protocol(&'static str),
    #[error("authentication failed: {0:?}")]
    Authentication(kd_proto::v1::AuthStatus),
    /// The desktop service refused an otherwise eligible request.
    #[error("{0}")]
    DesktopUnavailable(kd_proto::v1::DesktopUnavailable),
    #[error("unsupported capability: {0}")]
    Unsupported(&'static str),
    /// A cast negotiation or authorization finished without opening media.
    #[error("cast failed: {0:?}")]
    Cast(kd_proto::v1::CastStatus),
    /// The requested second screen could not be started or configured.
    #[error("second screen failed: {0:?}")]
    SecondScreen(kd_proto::v1::SecondScreenStatus),
    #[error("operation is not permitted")]
    PermissionDenied,
    /// The affected operation is reserved to the current collaborative operator.
    #[error("only the current operator can use this action")]
    ControlRequired,
    /// The sender has reached the group chat message rate.
    #[error("chat rate limit exceeded")]
    RateLimited,
    /// The expected disconnect count changed after the confirmation was prepared.
    #[error("the number of affected controllers changed")]
    ConfirmationChanged,
    /// The selected desktop has no active group voice call.
    #[error("no active group voice call on this desktop")]
    NoActiveGroupVoice,
    #[error("unavailable")]
    Unavailable,
    #[error("peer key changed")]
    PeerKeyChanged {
        cached: kd_crypto::PublicIdentity,
        presented: kd_crypto::PublicIdentity,
    },
    #[error("channel closed before its first record")]
    EmptyChannel,
    #[error("session closed")]
    Closed,
    #[error("connection ended without an authenticated close")]
    Disconnected,
    /// The authenticated peer no longer has the logical session to resume.
    #[error("peer no longer has the session to resume")]
    PeerSessionLost,
    /// The host refused to reopen a lost session without a person at the controller.
    #[error("the lost session cannot be reopened: {:?}", .0.reason())]
    SessionNotResumable(kd_proto::v1::Close),
    #[error("operation timed out")]
    Timeout,
    #[error("send queue is full")]
    QueueFull,
    #[error("remote operation failed: {0}")]
    Remote(String),
    #[cfg(feature = "runtime")]
    #[error(transparent)]
    Assistance(#[from] kd_assist::Error),
    #[error("video channel replaced by a newer path")]
    ChannelReplaced,
    #[cfg(feature = "runtime")]
    #[error(transparent)]
    Io(#[from] std::io::Error),
    #[cfg(feature = "runtime")]
    #[error(transparent)]
    Transport(#[from] kd_transport::Error),
    #[cfg(feature = "runtime")]
    #[error(transparent)]
    Capture(#[from] kd_capture::CaptureError),
    #[cfg(feature = "runtime")]
    #[error(transparent)]
    Codec(#[from] kd_codec::Error),
    /// Screen video could not be decoded with a compatible codec.
    #[cfg(feature = "runtime")]
    #[error("video decoding failed: {0}")]
    VideoDecode(String),
    /// The host declined a virtual display operation.
    #[error("virtual display operation failed: {0:?}")]
    VirtualDisplay(kd_proto::v1::VirtualDisplayStatus),
    /// The host rejected a remote application operation.
    #[error("remote application failed: {0:?}")]
    AppView(kd_proto::v1::AppViewStatus),
    #[cfg(feature = "runtime")]
    #[error(transparent)]
    Input(#[from] kd_input::InputError),
    #[cfg(feature = "runtime")]
    #[error(transparent)]
    File(#[from] kd_fs::Error),
    #[cfg(feature = "runtime")]
    #[error(transparent)]
    Clipboard(#[from] kd_clipboard::Error),
}

/// Result of a session operation.
pub type Result<T> = std::result::Result<T, Error>;
