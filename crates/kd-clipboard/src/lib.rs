//! Native clipboard formats and deferred file transfers.
//!
//! Methods are synchronous. Call them from a blocking worker, never from an async
//! executor thread. Native callbacks and file providers run on dedicated OS
//! threads. Keep the clipboard handle alive while deferred data is offered.
//! macOS also requires the application's main AppKit run loop to remain active
//! for cross-process promise callbacks. The CLI example shows how to do this.

mod files;
pub mod formats;
#[cfg(target_os = "linux")]
mod linux;
#[cfg(target_os = "macos")]
mod macos;
#[cfg(any(target_os = "macos", target_os = "windows"))]
pub use files::materialize as materialize_files;
#[cfg(target_os = "macos")]
pub use macos::app_files::{
    PreparedFilePaste, TemporaryFilePaste, drag_change_count, drag_file_paths,
};
#[cfg(any(target_os = "windows", test))]
mod spool;
#[cfg(target_os = "windows")]
mod windows;
#[cfg(target_os = "windows")]
pub use windows::app_drag::start_file_drag;
#[cfg(any(target_os = "macos", target_os = "windows", target_os = "linux"))]
mod worker;

use serde::{Deserialize, Serialize};
use std::{
    io::Read,
    sync::{Arc, mpsc},
};

pub use files::LocalFiles;

/// Validates a remote file list before publishing deferred clipboard contents.
pub fn validate_files(descriptors: &[FileDescriptor]) -> Result<()> {
    files::validate(descriptors)
}

/// Clipboard failures, including invalid data at the native boundary.
#[derive(Debug, thiserror::Error)]
pub enum Error {
    /// This operating system has no clipboard adapter.
    #[error("clipboard is unsupported on this platform")]
    Unsupported,
    /// Malformed or unrepresentable clipboard input.
    #[error("invalid clipboard data: {0}")]
    Invalid(String),
    /// Native API failure.
    #[error("clipboard platform error: {0}")]
    Platform(String),
    /// The clipboard worker stopped.
    #[error("clipboard worker stopped")]
    Stopped,
    /// Local filesystem or provider failure.
    #[error(transparent)]
    Io(#[from] std::io::Error),
    /// Image decoding or encoding failure.
    #[error(transparent)]
    Image(#[from] image::ImageError),
}

/// Result returned by this crate.
pub type Result<T> = std::result::Result<T, Error>;

/// A portable file entry. Directories and their descendants are separate entries.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct FileDescriptor {
    /// Relative UTF-8 path with `/` separators, including the selected root name.
    pub path: String,
    /// Exact byte length; zero for directories.
    pub size: u64,
    /// Modification time as milliseconds since the Unix epoch, if known.
    pub modified_unix_ms: Option<u64>,
    /// Whether this entry represents a directory.
    pub is_directory: bool,
}

/// All supported representations, returned in Files, Image, HTML, Text order.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ClipboardContent {
    /// Unicode plain text.
    Text(String),
    /// HTML fragment with its plain text alternative.
    Html { html: String, alt_text: String },
    /// PNG-encoded image bytes, never a temporary image file.
    Image(Vec<u8>),
    /// Flattened file tree in provider index order.
    Files(Vec<FileDescriptor>),
}

/// File transfer progress. Errors are also returned to the native consumer.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum FileProgress {
    /// Bytes fetched from a provider, rather than bytes replayed from a cache.
    Advanced {
        index: usize,
        bytes: u64,
        total: u64,
    },
    /// A transfer failed; no incomplete file URL will be published.
    Failed { index: usize, message: String },
}

/// Supplies bytes on demand, on native blocking threads (never Tokio threads).
///
/// `open` and `Read::read` may block and may be called concurrently for different
/// streams, including repeated opens of one index. Each open starts at byte zero.
/// Providers using async transport must bridge to their own runtime (for example
/// with a channel or `Handle::block_on` from this dedicated thread). Do not call
/// clipboard methods from a provider callback. Callbacks must not panic.
pub trait FileContentProvider: Send + Sync + 'static {
    /// Opens a file by its index in the descriptor list. Directories aren't opened.
    fn open(&self, index: usize) -> std::io::Result<Box<dyn Read + Send>>;
    /// Receives progress or a transfer error; implementations may ignore it.
    fn progress(&self, _progress: FileProgress) {}
}

/// A coherent snapshot; its provider remains tied to these descriptor indices.
pub struct ClipboardSnapshot {
    /// Native clipboard generation observed while reading.
    pub sequence: u64,
    /// Every supported representation, ordered by preference.
    pub contents: Vec<ClipboardContent>,
    /// Reads copied local files without consulting the clipboard again.
    pub file_provider: Option<Arc<dyn FileContentProvider>>,
}

/// External clipboard change. Consumers read the new snapshot explicitly.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ClipboardEvent {
    /// Native change count or sequence number.
    pub sequence: u64,
}

/// Blocking event stream; a slow consumer coalesces changes into one pending event.
pub type ClipboardEvents = mpsc::Receiver<ClipboardEvent>;

/// Identifies the connection that put a remote item on the local clipboard.
pub type ClipboardSource = [u8; 32];

/// Thread-safe synchronous access to the system clipboard.
pub trait Clipboard: Send + Sync {
    /// Reads all supported formats. Reading deferred file URLs can fetch files.
    fn read(&self) -> Result<ClipboardSnapshot>;
    /// Reads a watched change if it has not been replaced by a write from a peer.
    fn read_external_change(&self) -> Result<Option<ClipboardSnapshot>> {
        self.read().map(Some)
    }
    /// Replaces clipboard contents with plain text.
    fn write_text(&self, text: &str) -> Result<()>;
    /// Replaces contents with HTML and a plain text alternative.
    fn write_html(&self, html: &str, alt_text: &str) -> Result<()>;
    /// Replaces contents with an image supplied as PNG bytes.
    fn write_image(&self, png: &[u8]) -> Result<()>;
    /// Writes a remote text or image and identifies its connection for tab switches.
    fn write_from_peer(&self, content: ClipboardContent, _source: ClipboardSource) -> Result<()> {
        match content {
            ClipboardContent::Text(text) => self.write_text(&text),
            ClipboardContent::Html { html, alt_text } => self.write_html(&html, &alt_text),
            ClipboardContent::Image(png) => self.write_image(&png),
            ClipboardContent::Files(_) => {
                Err(Error::Invalid("use write_files_deferred for files".into()))
            }
        }
    }
    /// Reads the current item if a different connection put it on this clipboard.
    fn read_from_other_peer(&self, _source: ClipboardSource) -> Result<Option<ClipboardSnapshot>> {
        Ok(None)
    }
    /// Advertises files without opening the provider until native consumption.
    fn write_files_deferred(
        &self,
        descriptors: Vec<FileDescriptor>,
        provider: Arc<dyn FileContentProvider>,
    ) -> Result<()>;
    /// Subscribes to external changes, ignoring writes made by this crate.
    fn watch(&self) -> Result<ClipboardEvents>;
}

/// Opens a clipboard worker. macOS hosts must also keep their main run loop active.
/// Dropping the handle ends deferred ownership and waits for active transfers.
pub fn clipboard() -> Result<Box<dyn Clipboard>> {
    #[cfg(target_os = "macos")]
    return macos::start();
    #[cfg(target_os = "windows")]
    return windows::start();
    #[cfg(target_os = "linux")]
    return linux::start();
    #[cfg(not(any(target_os = "macos", target_os = "windows", target_os = "linux")))]
    Err(Error::Unsupported)
}
