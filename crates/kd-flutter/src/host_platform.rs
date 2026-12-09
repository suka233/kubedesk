#[cfg(any(target_os = "linux", test))]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum LinuxSession {
    X11,
    Wayland { xwayland: bool },
    NoDisplay,
}

#[cfg(any(target_os = "linux", test))]
fn linux_session(
    session_type: Option<&std::ffi::OsStr>,
    wayland_display: Option<&std::ffi::OsStr>,
    display: Option<&std::ffi::OsStr>,
) -> LinuxSession {
    let has_x11 = display.is_some_and(|display| !display.is_empty());
    if session_type == Some("wayland".as_ref()) || wayland_display.is_some() {
        LinuxSession::Wayland { xwayland: has_x11 }
    } else if has_x11 {
        LinuxSession::X11
    } else {
        LinuxSession::NoDisplay
    }
}

pub(crate) fn uses_app_clipboard() -> bool {
    #[cfg(target_os = "linux")]
    return matches!(session(), LinuxSession::Wayland { xwayland: false });
    #[cfg(not(target_os = "linux"))]
    cfg!(any(target_os = "android", target_os = "ios"))
}

#[cfg(target_os = "linux")]
fn session() -> LinuxSession {
    // Runtime tests model a desktop that can host, whatever display the test machine has.
    if cfg!(test) {
        return LinuxSession::X11;
    }
    static SESSION: std::sync::OnceLock<LinuxSession> = std::sync::OnceLock::new();
    *SESSION.get_or_init(|| {
        linux_session(
            std::env::var_os("XDG_SESSION_TYPE").as_deref(),
            std::env::var_os("WAYLAND_DISPLAY").as_deref(),
            std::env::var_os("DISPLAY").as_deref(),
        )
    })
}

pub(crate) fn can_host() -> bool {
    #[cfg(target_os = "linux")]
    return session() == LinuxSession::X11;
    #[cfg(not(target_os = "linux"))]
    true
}

#[cfg(target_os = "linux")]
pub(crate) fn support() -> serde_json::Value {
    let (level, session_type, reason) = match session() {
        LinuxSession::X11 => ("experimental", "x11", None),
        LinuxSession::Wayland { .. } => ("unavailable", "wayland", Some("waylandSession")),
        LinuxSession::NoDisplay => ("unavailable", "", Some("noDisplay")),
    };
    serde_json::json!({"level": level, "sessionType": session_type, "reason": reason})
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn session_detection_prefers_wayland_even_with_xwayland() {
        let x11 = Some(":0".as_ref());
        let wayland = Some("wayland-0".as_ref());
        assert_eq!(linux_session(None, None, x11), LinuxSession::X11);
        assert_eq!(
            linux_session(None, wayland, x11),
            LinuxSession::Wayland { xwayland: true }
        );
        assert_eq!(
            linux_session(Some("wayland".as_ref()), None, x11),
            LinuxSession::Wayland { xwayland: true }
        );
        assert_eq!(
            linux_session(None, wayland, None),
            LinuxSession::Wayland { xwayland: false }
        );
        assert_eq!(linux_session(None, None, None), LinuxSession::NoDisplay);
        assert_eq!(
            linux_session(Some("x11".as_ref()), None, Some("".as_ref())),
            LinuxSession::NoDisplay
        );
    }
}
