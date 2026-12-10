//! Shared ScreenCast and RemoteDesktop permissions for a Wayland user session.
#![cfg(target_os = "linux")]

mod inhibit;
mod session;
mod token;

pub use inhibit::SleepInhibitor;
pub use session::{Capabilities, InputEvent, Monitor, PortalError, PortalSession, capabilities};

/// Graphical session that owns local capture and input.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum LinuxSession {
    /// An X server owns the desktop.
    X11,
    /// The Wayland compositor owns the desktop, possibly with an Xwayland server.
    Wayland { xwayland: bool },
    /// No graphical display was found.
    NoDisplay,
}

impl LinuxSession {
    /// Detects the desktop from the process environment.
    pub fn detect() -> Self {
        Self::from_environment(
            std::env::var_os("XDG_SESSION_TYPE").as_deref(),
            std::env::var_os("WAYLAND_DISPLAY").as_deref(),
            std::env::var_os("DISPLAY").as_deref(),
        )
    }

    fn from_environment(
        session_type: Option<&std::ffi::OsStr>,
        wayland_display: Option<&std::ffi::OsStr>,
        display: Option<&std::ffi::OsStr>,
    ) -> Self {
        let xwayland = display.is_some_and(|display| !display.is_empty());
        if session_type == Some("wayland".as_ref())
            || wayland_display.is_some_and(|display| !display.is_empty())
        {
            Self::Wayland { xwayland }
        } else if xwayland {
            Self::X11
        } else {
            Self::NoDisplay
        }
    }
}

#[cfg(test)]
mod tests {
    use super::LinuxSession;

    #[test]
    fn wayland_wins_over_a_compatibility_x_server() {
        let x11 = Some(":0".as_ref());
        let wayland = Some("wayland-0".as_ref());
        assert_eq!(
            LinuxSession::from_environment(None, None, x11),
            LinuxSession::X11
        );
        assert_eq!(
            LinuxSession::from_environment(None, wayland, x11),
            LinuxSession::Wayland { xwayland: true }
        );
        assert_eq!(
            LinuxSession::from_environment(Some("wayland".as_ref()), None, x11),
            LinuxSession::Wayland { xwayland: true }
        );
        assert_eq!(
            LinuxSession::from_environment(None, wayland, None),
            LinuxSession::Wayland { xwayland: false }
        );
        assert_eq!(
            LinuxSession::from_environment(None, Some("".as_ref()), Some("".as_ref())),
            LinuxSession::NoDisplay
        );
    }
}
