//! Process-independent resource boundaries for interactive user services.

use kd_proto::v1::Permission;
use std::{
    io::{self, Read, Write},
    path::PathBuf,
};
use tokio::sync::watch;

/// Opens a fresh clipboard adapter for each new clipboard stream.
pub type ClipboardFactory = std::sync::Arc<
    dyn Fn() -> io::Result<std::sync::Arc<dyn kd_clipboard::Clipboard>> + Send + Sync,
>;

/// Cancels a resource lease when its login user or desktop becomes unavailable.
#[async_trait::async_trait]
pub trait FeatureAvailability: Send + Sync {
    /// Pins new resources to one user context; retirement cannot select a new user.
    async fn acquire(&self) -> crate::Result<FeatureLease>;
}

/// Resources and lifetime belonging to one login, shared by a single feature stream.
pub struct FeatureLease {
    /// Changes to false when the user context is retired.
    pub available: watch::Receiver<bool>,
    /// A clipboard factory bound to this login.
    pub clipboard: ClipboardFactory,
    /// The file service bound to this login.
    pub files: std::sync::Arc<dyn FileBackend>,
    /// The PTY factory bound to this login.
    pub terminal: std::sync::Arc<dyn TerminalBackend>,
    /// Voice devices in the pinned login, when supported by the resource provider.
    #[cfg(feature = "audio")]
    pub voice: Option<std::sync::Arc<dyn kd_assist::voice::VoiceBackend>>,
    /// Cameras in the pinned login, when supported by the resource provider.
    #[cfg(feature = "screen")]
    pub camera: Option<std::sync::Arc<dyn kd_capture::camera::CameraBackend>>,
}

/// Runs the existing file protocol in another security context.
#[async_trait::async_trait]
pub trait FileBackend: Send + Sync {
    /// The adapter must preserve message ordering, root checks and live grants.
    async fn run(
        &self,
        root: Option<PathBuf>,
        grants: watch::Receiver<Vec<Permission>>,
        channel: kd_fs::MessageChannel,
    ) -> crate::Result<()>;
}

/// A PTY process with cancellation on drop.
pub trait TerminalProcess: Send {
    /// Returns an exit code once the shell has finished.
    fn poll_exit(&mut self) -> io::Result<Option<i32>>;
    /// Resizes a validated, positive terminal grid.
    fn resize(&self, rows: u16, columns: u16) -> io::Result<()>;
}

/// Native or proxied PTY resources, consumed by the shared terminal driver.
pub struct SpawnedTerminal {
    /// Owns the shell and releases it on drop.
    pub process: Box<dyn TerminalProcess>,
    /// Raw PTY output, including the native startup handshake.
    pub reader: Box<dyn Read + Send>,
    /// Raw PTY input.
    pub writer: Box<dyn Write + Send>,
}

/// Creates a shell under the resource provider's process identity.
pub trait TerminalBackend: Send + Sync {
    /// Creates the validated shell and grid; called on a blocking thread.
    fn spawn(&self, shell: &str, rows: u16, columns: u16) -> io::Result<SpawnedTerminal>;
}

/// Current-process ConPTY/PTY adapter.
pub struct NativeTerminal;

#[cfg(feature = "terminal")]
impl TerminalBackend for NativeTerminal {
    fn spawn(&self, shell: &str, rows: u16, columns: u16) -> io::Result<SpawnedTerminal> {
        super::terminal::spawn_native(shell, rows, columns)
    }
}

#[cfg(not(feature = "terminal"))]
impl TerminalBackend for NativeTerminal {
    fn spawn(&self, _: &str, _: u16, _: u16) -> io::Result<SpawnedTerminal> {
        Err(io::Error::new(io::ErrorKind::Unsupported, "terminal"))
    }
}
