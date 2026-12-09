#[cfg(target_os = "linux")]
use kd_sdk::unstable_internal::internal::kd_capture::portal::{self, Capabilities, LinuxSession};

pub(crate) fn uses_app_clipboard() -> bool {
    #[cfg(target_os = "linux")]
    return matches!(session(), LinuxSession::Wayland { xwayland: false });
    #[cfg(not(target_os = "linux"))]
    cfg!(any(target_os = "android", target_os = "ios"))
}

#[cfg(target_os = "linux")]
fn session() -> LinuxSession {
    // Runtime tests model a desktop that can host on any test machine.
    if cfg!(test) {
        LinuxSession::X11
    } else {
        LinuxSession::detect()
    }
}

pub(crate) fn can_host() -> bool {
    #[cfg(target_os = "linux")]
    return match session() {
        LinuxSession::X11 => true,
        LinuxSession::Wayland { .. } => portal::capabilities().is_some(),
        LinuxSession::NoDisplay => false,
    };
    #[cfg(not(target_os = "linux"))]
    true
}

#[cfg(target_os = "linux")]
pub(crate) fn support() -> serde_json::Value {
    let session = session();
    let portal = matches!(session, LinuxSession::Wayland { .. })
        .then(portal::capabilities)
        .flatten();
    support_for(session, portal)
}

#[cfg(target_os = "linux")]
fn support_for(session: LinuxSession, portal: Option<Capabilities>) -> serde_json::Value {
    use serde_json::json;
    match session {
        LinuxSession::X11 => json!({
            "level": "experimental", "sessionType": "x11", "reason": null,
            "backend": "x11", "consent": "none", "viewOnly": false,
        }),
        LinuxSession::Wayland { .. } => match portal {
            Some(portal) => json!({
                "level": "experimental", "sessionType": "wayland", "reason": null,
                "backend": "portal",
                "consent": if portal.remote_desktop_version.is_some_and(|version| version >= 2) { "once" } else { "eachTime" },
                "viewOnly": portal.remote_desktop_version.is_none(),
            }),
            None => {
                json!({"level": "unavailable", "sessionType": "wayland", "reason": "portalUnavailable"})
            }
        },
        LinuxSession::NoDisplay => {
            json!({"level": "unavailable", "sessionType": "", "reason": "noDisplay"})
        }
    }
}

#[cfg(all(test, target_os = "linux"))]
mod tests {
    use super::*;

    #[test]
    fn wayland_reports_available_portal_capabilities() {
        let wayland = LinuxSession::Wayland { xwayland: true };
        for (version, consent, view_only) in [
            (Some(2), "once", false),
            (Some(1), "eachTime", false),
            (None, "eachTime", true),
        ] {
            let support = support_for(
                wayland,
                Some(Capabilities {
                    remote_desktop_version: version,
                    cursor_metadata: false,
                }),
            );
            assert_eq!(support["level"], "experimental");
            assert_eq!(support["backend"], "portal");
            assert_eq!(support["consent"], consent);
            assert_eq!(support["viewOnly"], view_only);
        }
        assert_eq!(support_for(wayland, None)["reason"], "portalUnavailable");
        assert_eq!(support_for(LinuxSession::X11, None)["consent"], "none");
    }
}
