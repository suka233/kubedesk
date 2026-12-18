//! Native desktop actions on windows and applications supplied by local discovery.

use crate::{LogicalRect, WindowId, WindowInfo};
use std::path::{Path, PathBuf};

#[cfg(target_os = "macos")]
pub use crate::platform::workspace::{
    AppActivity, AppCaret, AppNotification, AppWindow, AppWindowObserver, AppWindowScan,
    WindowGeometry, activate_application, app_caret, app_window_identity_supported, app_windows,
    application_at_position, can_open_app_window, keyboard_focus_application, move_and_resize,
    move_window, native_titlebar, press_app_new_window, read_app_activity, resize_window,
    restore_on_display, running_app_at, set_window_minimized, window_minimized,
};
pub use crate::platform::workspace::{
    activate, close, exit_special, installed_apps, launch, new_window, placement, process, quit,
    rect, resize, restore, running_apps, zoom_step,
};
#[cfg(target_os = "windows")]
pub use crate::platform::workspace::{icon, launch_in_user_shell};

/// Enumerates user-facing windows available to the workspace catalog.
pub fn list_windows() -> crate::Result<Vec<WindowInfo>> {
    #[cfg(target_os = "windows")]
    return crate::platform::enumerate_windows(crate::platform::WindowList::Workspace);
    #[cfg(target_os = "macos")]
    crate::platform::enumerate_windows(Some(std::process::id()))
}

#[cfg(any(target_os = "windows", test))]
pub(crate) fn shell_window_class(class: &str) -> bool {
    matches!(
        class,
        "Progman"
            | "WorkerW"
            | "Shell_TrayWnd"
            | "Shell_SecondaryTrayWnd"
            | "NotifyIconOverflowWindow"
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn filters_shell_surfaces_by_class() {
        for class in [
            "Progman",
            "WorkerW",
            "Shell_TrayWnd",
            "Shell_SecondaryTrayWnd",
            "NotifyIconOverflowWindow",
        ] {
            assert!(shell_window_class(class), "{class}");
        }
        for class in ["Notepad", "ApplicationFrameWindow", "CabinetWClass"] {
            assert!(!shell_window_class(class), "{class}");
        }
    }

    #[test]
    fn zoom_shortcuts_use_exact_native_app_identifiers() {
        for (identifier, app) in [
            ("com.apple.Terminal", ZoomApp::MacTerminal),
            ("com.googlecode.iterm2", ZoomApp::ITerm2),
            ("com.microsoft.VSCode", ZoomApp::MacVsCode),
            ("windowsterminal.exe", ZoomApp::WindowsTerminal),
            ("code.exe", ZoomApp::WindowsVsCode),
        ] {
            assert_eq!(ZoomApp::from_identifier(identifier), Some(app));
        }
        for other in [
            "Terminal",
            "Code.exe",
            "Applications/code.exe",
            "com.microsoft.VSCodeInsiders",
        ] {
            assert_eq!(ZoomApp::from_identifier(other), None);
        }
    }
}

/// Process identity pairs a PID with the operating system's creation timestamp.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, serde::Serialize, serde::Deserialize)]
pub struct Process {
    pub pid: u32,
    pub started: u64,
}

/// Owner identity is checked before operating on a window number or handle.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, serde::Serialize, serde::Deserialize)]
pub struct Window {
    pub id: WindowId,
    pub owner: Process,
}

/// Running application with a locally resolved launch entry.
pub struct RunningApp {
    pub path: PathBuf,
    pub name: String,
    pub process: Process,
    /// Stable bundle identifier or executable basename.
    pub identifier: Option<String>,
}

/// Launch entry from local application directories or menu shortcuts.
#[derive(Clone)]
pub struct InstalledApp {
    pub path: PathBuf,
    pub name: String,
    /// An executable path, when it can be matched to a running process.
    pub executable: Option<PathBuf>,
    /// Stable bundle identifier or executable basename, if available.
    pub identifier: Option<String>,
}

/// App families with a verified default zoom shortcut.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ZoomApp {
    MacTerminal,
    ITerm2,
    MacVsCode,
    WindowsTerminal,
    WindowsVsCode,
}

impl ZoomApp {
    /// Looks up an exact platform identifier from local application discovery.
    pub fn from_identifier(identifier: &str) -> Option<Self> {
        Some(match identifier {
            "com.apple.Terminal" => Self::MacTerminal,
            "com.googlecode.iterm2" => Self::ITerm2,
            "com.microsoft.VSCode" => Self::MacVsCode,
            "windowsterminal.exe" => Self::WindowsTerminal,
            "code.exe" => Self::WindowsVsCode,
            _ => return None,
        })
    }
}

/// Comparison key for an application's native path.
pub fn application_key(path: &Path) -> PathBuf {
    #[cfg(target_os = "windows")]
    {
        let path = path.to_string_lossy().replace('/', "\\").to_lowercase();
        if let Some(path) = path.strip_prefix(r"\\?\unc\") {
            format!(r"\\{path}").into()
        } else {
            path.strip_prefix(r"\\?\").unwrap_or(&path).into()
        }
    }
    #[cfg(target_os = "macos")]
    path.to_owned()
}

/// Restorable native placement. Windows stores normal geometry in the OS's
/// placement coordinates, which can differ from desktop pixels.
#[derive(Clone, Copy, Debug, serde::Serialize, serde::Deserialize)]
pub struct Placement {
    pub bounds: LogicalRect,
    pub normal_bounds: Option<LogicalRect>,
    pub mode: WindowMode,
}

/// Platform-managed window state at the time the placement was saved.
#[derive(Clone, Copy, Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
pub enum WindowMode {
    Normal,
    Maximized,
    Fullscreen,
}

/// Usable display area for a window, excluding system bars.
#[cfg(target_os = "windows")]
pub fn work_area(window: Window) -> crate::Result<LogicalRect> {
    crate::platform::workspace::work_area(window)
}

/// Recursively visits shallow application directories without following symlinks.
pub(crate) fn application_paths(
    roots: &[PathBuf],
    extension: &str,
    mut visit_directory: impl FnMut(&Path),
) -> Vec<PathBuf> {
    fn scan(
        root: &Path,
        extension: &str,
        depth: u8,
        paths: &mut Vec<PathBuf>,
        visit_directory: &mut impl FnMut(&Path),
    ) {
        if depth == 0 || paths.len() >= 1024 {
            return;
        }
        visit_directory(root);
        let Ok(entries) = std::fs::read_dir(root) else {
            return;
        };
        for entry in entries.flatten() {
            let path = entry.path();
            let Ok(kind) = entry.file_type() else {
                continue;
            };
            if kind.is_symlink() {
                continue;
            }
            if path
                .extension()
                .and_then(|value| value.to_str())
                .is_some_and(|value| value.eq_ignore_ascii_case(extension))
            {
                paths.push(path);
            } else if kind.is_dir() {
                scan(&path, extension, depth - 1, paths, visit_directory);
            }
            if paths.len() >= 1024 {
                break;
            }
        }
    }
    let mut paths = Vec::new();
    for root in roots {
        scan(root, extension, 5, &mut paths, &mut visit_directory);
    }
    paths.sort();
    paths.dedup();
    paths
}
