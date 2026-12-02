use kd_proto::v1::FileErrorCode;

/// File service and transfer failure.
#[derive(Debug, thiserror::Error)]
pub enum Error {
    /// A local filesystem operation failed.
    #[error("filesystem operation failed: {0}")]
    Io(#[from] std::io::Error),
    /// The peer rejected an operation.
    #[error("file operation rejected: {0:?}")]
    Rejected(FileErrorCode),
    /// The file channel disconnected; partial files can be resumed.
    #[error("file channel disconnected")]
    Disconnected,
    /// The task was cancelled.
    #[error("transfer cancelled")]
    Cancelled,
    /// The task was paused.
    #[error("transfer paused")]
    Paused,
    /// The peer supplied an unexpected message.
    #[error("invalid file protocol message")]
    Protocol,
    /// A blocking filesystem worker failed.
    #[error("filesystem worker failed: {0}")]
    Worker(#[from] tokio::task::JoinError),
}

impl Error {
    /// Machine-readable file protocol error for application error mapping.
    pub fn code(&self) -> FileErrorCode {
        match self {
            Self::Rejected(code) => *code,
            Self::Io(e) => match e.kind() {
                std::io::ErrorKind::NotFound => FileErrorCode::NotFound,
                std::io::ErrorKind::PermissionDenied => FileErrorCode::PermissionDenied,
                std::io::ErrorKind::AlreadyExists => FileErrorCode::AlreadyExists,
                std::io::ErrorKind::InvalidInput => FileErrorCode::InvalidPath,
                _ => FileErrorCode::Io,
            },
            Self::Cancelled | Self::Paused => FileErrorCode::Cancelled,
            Self::Protocol => FileErrorCode::InvalidRequest,
            _ => FileErrorCode::Io,
        }
    }
}

/// Result of a file operation.
pub type Result<T> = std::result::Result<T, Error>;

pub(crate) fn reject<T>(code: FileErrorCode) -> Result<T> {
    Err(Error::Rejected(code))
}
