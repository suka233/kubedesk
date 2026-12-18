//! Desktop windows, bounded accessibility snapshots, and local hardware input.
//!
//! Accessibility objects live on a dedicated worker (MTA on Windows). Actions
//! address retained controls and never synthesize mouse movement. Snapshots are
//! point-in-time views: taking another snapshot invalidates earlier element IDs.

mod geometry;
mod input;
mod tree;
#[cfg(any(target_os = "macos", target_os = "windows"))]
pub mod workspace;

#[cfg(target_os = "linux")]
mod linux;
#[cfg(target_os = "macos")]
mod macos;
#[cfg(target_os = "windows")]
mod windows;

#[cfg(target_os = "linux")]
use linux as platform;
#[cfg(target_os = "macos")]
use macos as platform;
#[cfg(target_os = "windows")]
use windows as platform;

pub use geometry::{DisplayGeometry, LogicalRect, PixelBounds, Rect};
pub use input::{InputEvent, InputKind, InputMode, InputMonitor, InputStatistics};
pub use tree::{ElementId, NameMatch, Node, NodeState, Query, Snapshot, SnapshotOptions};

use std::{sync::mpsc, thread};

/// An operating-system accessibility or desktop error.
#[derive(Debug, thiserror::Error)]
pub enum Error {
    /// The necessary desktop service or bus is absent.
    #[error("desktop service unavailable: {0}")]
    Unavailable(String),
    /// The operating system has not granted access. No permission prompt is shown.
    #[error("permission denied: {0}")]
    PermissionDenied(&'static str),
    /// The control or platform does not implement the requested capability.
    #[error("unsupported operation: {0}")]
    Unsupported(&'static str),
    /// An element belongs to an earlier snapshot, another client, or a closed UI.
    #[error("accessibility element is stale; take a new snapshot")]
    StaleElement,
    /// A window is gone, or no foreground window exists.
    #[error("window not found")]
    WindowNotFound,
    /// Caller-supplied options are outside supported limits.
    #[error("invalid accessibility input: {0}")]
    InvalidInput(&'static str),
    /// macOS Accessibility could not complete a message to the application or server.
    #[cfg(target_os = "macos")]
    #[error("desktop platform error: AXError -25204 (CannotComplete)")]
    CannotComplete,
    /// A native API failed.
    #[error("desktop platform error: {0}")]
    Platform(String),
    /// A worker exited unexpectedly.
    #[error("desktop worker stopped")]
    WorkerStopped,
}

/// A desktop operation result.
pub type Result<T> = std::result::Result<T, Error>;

fn platform_error(error: impl std::fmt::Display) -> Error {
    Error::Platform(error.to_string())
}

/// A platform window identifier, valid only while that window exists.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, serde::Serialize, serde::Deserialize)]
pub struct WindowId(pub u64);

/// A visible top-level application window, including minimized windows.
#[derive(Clone, Debug, PartialEq, serde::Serialize, serde::Deserialize)]
pub struct WindowInfo {
    /// Native handle, XID, or Core Graphics window number.
    pub id: WindowId,
    /// Empty if the application or screen-recording policy hides its title.
    pub title: String,
    /// Executable or application name, empty if the process cannot be queried.
    pub process_name: String,
    /// Owning process ID; zero when the window system does not publish one.
    pub pid: u32,
    /// Physical pixel bounds in the capture display's coordinate space.
    pub bounds: PixelBounds,
    /// Whether this is the foreground window.
    pub is_foreground: bool,
    /// Whether the window is minimized; unknown without macOS accessibility access.
    pub is_minimized: Option<bool>,
}

/// The accessibility root to snapshot.
#[derive(Clone, Copy, Debug, serde::Serialize, serde::Deserialize)]
pub enum WindowTarget {
    /// The current foreground window.
    Foreground,
    /// A window returned by [`list_windows`].
    Window(WindowId),
}

/// A control-level operation. Unsupported patterns return an explicit error.
#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
pub enum Action {
    /// Activate a button or menu item.
    Invoke,
    /// Replace an editable control's text.
    SetValue(String),
    /// Give keyboard focus to the control.
    Focus,
    /// Change a checkbox or switch to its next state.
    Toggle,
    /// Open an expandable control.
    Expand,
    /// Close an expandable control.
    Collapse,
    /// Select an item.
    Select,
    /// Ask the provider to make the control visible.
    ScrollIntoView,
}

/// Whether a native permission is currently granted.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PermissionStatus {
    /// Access is currently authorized.
    Granted,
    /// Access requires authorization in system settings.
    Denied,
    /// This platform has no corresponding permission gate; service access can fail.
    NotRequired,
}

/// Permission state, queried without opening system dialogs.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Permissions {
    /// Reading and controlling accessibility elements.
    pub accessibility: PermissionStatus,
    /// Observing keyboard and pointer events.
    pub input_monitoring: PermissionStatus,
    /// Reading protected window titles on macOS.
    pub screen_recording: PermissionStatus,
}

/// Reads permission state without requesting authorization.
pub fn permissions() -> Permissions {
    platform::permissions()
}

/// Lists user-visible top-level windows in front-to-back/native stacking order.
pub fn list_windows() -> Result<Vec<WindowInfo>> {
    platform::list_windows()
}

/// Lists visible application windows with enough content to share in a cast.
#[cfg(any(target_os = "macos", windows))]
pub fn list_shareable_windows() -> Result<Vec<WindowInfo>> {
    #[cfg(windows)]
    let windows = platform::enumerate_windows(platform::WindowList::Shareable)?;
    #[cfg(target_os = "macos")]
    let windows = platform::list_windows()?;
    Ok(windows.into_iter().filter(shareable_window).collect())
}

#[cfg(any(target_os = "macos", windows, test))]
fn shareable_window(window: &WindowInfo) -> bool {
    const MIN_SIDE: u32 = 100;
    let bounds = window.bounds.rect;
    window.pid != 0
        && window.is_minimized != Some(true)
        && bounds.width >= MIN_SIDE
        && bounds.height >= MIN_SIDE
}

fn resolve_window(target: WindowTarget) -> Result<WindowInfo> {
    list_windows()?
        .into_iter()
        .find(|window| match target {
            WindowTarget::Foreground => window.is_foreground,
            WindowTarget::Window(id) => window.id == id,
        })
        .ok_or(Error::WindowNotFound)
}

enum Request {
    Snapshot(
        WindowTarget,
        SnapshotOptions,
        mpsc::Sender<Result<Snapshot>>,
    ),
    Action(ElementId, Action, mpsc::Sender<Result<()>>),
}

/// A synchronous client backed by one dedicated native accessibility thread.
///
/// Keep this client alive while using its element IDs. Native objects never
/// cross the worker boundary. Dropping the client joins its worker; unresponsive
/// accessibility providers may delay an operation until their native timeout.
pub struct Accessibility {
    sender: Option<mpsc::Sender<Request>>,
    worker: Option<thread::JoinHandle<()>>,
}

impl Accessibility {
    /// Connects to the native accessibility service, without permission prompts.
    pub fn new() -> Result<Self> {
        let (sender, receiver) = mpsc::channel();
        let (ready, started) = mpsc::sync_channel(1);
        let worker = thread::Builder::new()
            .name("a11y.tree".into())
            .spawn(move || {
                let mut backend = match platform::Backend::new() {
                    Ok(backend) => backend,
                    Err(error) => {
                        let _ = ready.send(Err(error));
                        return;
                    }
                };
                if ready.send(Ok(())).is_err() {
                    return;
                }
                for request in receiver {
                    match request {
                        Request::Snapshot(target, options, response) => {
                            let _ = response.send(backend.snapshot(target, options));
                        }
                        Request::Action(id, action, response) => {
                            let _ = response.send(backend.action(id, action));
                        }
                    }
                }
            })
            .map_err(platform_error)?;
        let client = Self {
            sender: Some(sender),
            worker: Some(worker),
        };
        started.recv().map_err(|_| Error::WorkerStopped)??;
        Ok(client)
    }

    /// Captures a bounded tree and invalidates all previous element IDs.
    pub fn snapshot(&self, target: WindowTarget, options: SnapshotOptions) -> Result<Snapshot> {
        options.validate()?;
        let (sender, receiver) = mpsc::channel();
        self.sender
            .as_ref()
            .ok_or(Error::WorkerStopped)?
            .send(Request::Snapshot(target, options, sender))
            .map_err(|_| Error::WorkerStopped)?;
        receiver.recv().map_err(|_| Error::WorkerStopped)?
    }

    /// Performs an action on a retained control without moving the pointer.
    pub fn perform(&self, element: ElementId, action: Action) -> Result<()> {
        let (sender, receiver) = mpsc::channel();
        self.sender
            .as_ref()
            .ok_or(Error::WorkerStopped)?
            .send(Request::Action(element, action, sender))
            .map_err(|_| Error::WorkerStopped)?;
        receiver.recv().map_err(|_| Error::WorkerStopped)?
    }
}

impl Drop for Accessibility {
    fn drop(&mut self) {
        self.sender.take();
        if let Some(worker) = self.worker.take()
            && worker.join().is_err()
        {
            tracing::warn!("accessibility worker panicked");
        }
    }
}

#[cfg(test)]
mod shareable_tests {
    use super::*;

    #[test]
    fn retains_only_large_enough_non_minimized_application_windows() {
        let windows = [
            (1, 10, 800, 600, Some(false)),
            (2, 10, 1920, 38, Some(false)),
            (3, 10, 16, 16, Some(false)),
            (4, 10, 99, 500, Some(false)),
            (5, 10, 800, 600, Some(true)),
            (6, 0, 800, 600, Some(false)),
            (7, 10, 100, 100, None),
        ]
        .map(|(id, pid, width, height, is_minimized)| WindowInfo {
            id: WindowId(id),
            title: String::new(),
            process_name: String::new(),
            pid,
            bounds: PixelBounds {
                rect: Rect {
                    x: 0,
                    y: 0,
                    width,
                    height,
                },
                display_id: None,
            },
            is_foreground: false,
            is_minimized,
        });
        let ids: Vec<_> = windows
            .iter()
            .filter(|window| shareable_window(window))
            .map(|window| window.id)
            .collect();
        assert_eq!(ids, [WindowId(1), WindowId(7)]);
    }
}
