//! Transport-independent file browsing and resumable transfers.
#![doc = include_str!("../README.md")]

mod channel;
mod engine;
mod error;
mod filesystem;
mod service;
mod transfer;

pub use channel::{MessageChannel, message_channel};
pub use engine::{EngineHandle, TransferEngine};
pub use error::{Error, Result};
pub use service::{FileService, ServiceEvent, ServiceHandle, ServiceOptions};
pub use transfer::{Direction, TaskId, TransferEvent, TransferProgress, TransferTask};

/// File data bytes per chunk.
pub const CHUNK_SIZE: usize = 256 * 1024;
/// Maximum number of entries in a directory response.
pub const DIRECTORY_PAGE_SIZE: usize = 500;
/// Maximum simultaneous file transfers.
pub const MAX_TRANSFERS: usize = 2;

/// Lists a local directory using the same root and symlink rules as transfers.
pub async fn list_local(
    root: impl AsRef<std::path::Path>,
    path: &str,
) -> Result<Vec<kd_proto::v1::FileEntry>> {
    let root = root.as_ref().to_path_buf();
    let path = path.to_owned();
    tokio::task::spawn_blocking(move || {
        let fs = filesystem::SafeFs::new(Some(&root))?;
        let path = filesystem::normalize(&path)?;
        let mut entries = Vec::new();
        for item in fs.directory(&path)?.entries()? {
            let item = item?;
            let name = item
                .file_name()
                .into_string()
                .map_err(|_| Error::Protocol)?;
            entries.push(filesystem::entry(&name, item.metadata()?)?);
        }
        Ok(entries)
    })
    .await?
}
