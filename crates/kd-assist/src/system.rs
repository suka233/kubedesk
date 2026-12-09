//! Host-authorized system actions; tests inject a backend instead of affecting the desktop.
#[cfg(not(windows))]
use crate::Error;
use crate::Result;
#[path = "awake.rs"]
mod awake;
pub use awake::KeepAwake;

/// System power/session operation.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PowerAction {
    /// Lock the current interactive session.
    Lock,
    /// End the current interactive login.
    Logout,
    /// Reboot the computer; reconnect requires an installed startup service.
    Restart,
}
/// A local black-screen/input-block lifetime. Drop must restore local access.
pub trait PrivacyGuard: Send {}
/// Platform operations provided by the host, never by a network peer directly.
pub trait SystemBackend: Send + Sync {
    /// Executes an authorized operation, returning native permission errors.
    fn power(&self, action: PowerAction) -> Result<()>;
    /// Starts a capture-excluded overlay and optionally blocks physical input.
    fn privacy(&self, block_input: bool) -> Result<Box<dyn PrivacyGuard>>;
    /// Screen lock state when it can be read in the host's interactive login.
    fn macos_screen_locked(&self) -> Option<bool> {
        None
    }
    /// Optional wake-up signal to read the interactive screen lock state again.
    fn macos_screen_lock_changes(&self) -> Option<tokio::sync::watch::Receiver<()>> {
        None
    }
    /// Hardware addresses sent only inside an authenticated encrypted channel.
    fn macs(&self) -> Result<Vec<[u8; 6]>> {
        crate::wake::local_macs()
    }
}
/// Default native implementation. Windows service hosts should proxy interactive operations.
#[derive(Default)]
pub struct NativeSystem;
impl SystemBackend for NativeSystem {
    fn power(&self, action: PowerAction) -> Result<()> {
        #[cfg(windows)]
        {
            windows::power(action)
        }
        #[cfg(target_os = "macos")]
        {
            use std::process::Command;
            let status = match action {
                // Authentication on wake depends on the user's immediate-password setting.
                PowerAction::Lock => Command::new("/usr/bin/pmset")
                    .arg("displaysleepnow")
                    .status()?,
                PowerAction::Logout => Command::new("/usr/bin/osascript")
                    .args(["-e", "tell application \"System Events\" to log out"])
                    .status()?,
                PowerAction::Restart => {
                    Command::new("/sbin/shutdown").args(["-r", "+1"]).status()?
                }
            };
            if status.success() {
                Ok(())
            } else {
                Err(Error::Platform(format!(
                    "system action failed: {status}; restart requires administrator privileges"
                )))
            }
        }
        #[cfg(target_os = "linux")]
        {
            use std::process::Command;
            let status = match action {
                PowerAction::Lock => Command::new("loginctl").arg("lock-session").status()?,
                PowerAction::Logout => {
                    let session = std::env::var("XDG_SESSION_ID")
                        .map_err(|_| Error::Unsupported("no interactive login session"))?;
                    Command::new("loginctl")
                        .args(["terminate-session", &session])
                        .status()?
                }
                PowerAction::Restart => Command::new("systemctl").arg("reboot").status()?,
            };
            if status.success() {
                Ok(())
            } else {
                Err(Error::Platform(format!("system action failed: {status}")))
            }
        }
        #[cfg(not(any(windows, target_os = "macos", target_os = "linux")))]
        {
            let _ = action;
            Err(Error::Unsupported("power actions"))
        }
    }
    fn privacy(&self, block_input: bool) -> Result<Box<dyn PrivacyGuard>> {
        #[cfg(windows)]
        {
            windows::privacy(block_input)
        }
        #[cfg(target_os = "macos")]
        {
            macos::privacy(block_input)
        }
        #[cfg(not(any(windows, target_os = "macos")))]
        {
            let _ = block_input;
            Err(Error::Unsupported(
                "privacy mode is available on macOS and Windows 10 build 19041 or later",
            ))
        }
    }

    #[cfg(target_os = "macos")]
    fn macos_screen_locked(&self) -> Option<bool> {
        kd_capture::macos_screen_locked()
    }

    #[cfg(target_os = "macos")]
    fn macos_screen_lock_changes(&self) -> Option<tokio::sync::watch::Receiver<()>> {
        Some(macos::screen_lock_changes())
    }
}
#[cfg(target_os = "macos")]
#[path = "system_macos.rs"]
mod macos;
#[cfg(windows)]
#[path = "system_windows.rs"]
mod windows;

#[cfg(all(test, not(any(windows, target_os = "macos"))))]
mod tests {
    use super::*;
    #[test]
    fn privacy_reports_unsupported_without_affecting_the_desktop() {
        assert!(matches!(
            NativeSystem.privacy(false),
            Err(Error::Unsupported(_))
        ));
        assert!(matches!(
            NativeSystem.privacy(true),
            Err(Error::Unsupported(_))
        ));
    }
}
