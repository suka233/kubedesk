/// Browser protocol and lifecycle failures.
#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error(transparent)]
    Crypto(#[from] kd_crypto::Error),
    #[error(transparent)]
    Session(#[from] kd_session::Error),
    #[error(transparent)]
    Transport(#[from] kd_transport::Error),
    #[error(transparent)]
    Decode(#[from] prost::DecodeError),
    #[error("browser protocol error: {0}")]
    Protocol(&'static str),
    #[error("operation is not permitted")]
    PermissionDenied,
    #[error("outgoing queue full")]
    QueueFull,
    #[error("connection closed")]
    Closed,
}

pub type Result<T> = std::result::Result<T, Error>;
