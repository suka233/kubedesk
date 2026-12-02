//! Operating-system permission state for the calling bundle's identity.

use serde::Serialize;

/// Permissions required by the host process, never another application's grants.
#[derive(Clone, Copy, Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SystemPermissions {
    /// Whether this platform requires manual host permission grants.
    pub applicable: bool,
    /// Screen recording is authorized for this process.
    pub screen_recording: bool,
    /// Input injection is authorized for this process.
    pub accessibility: bool,
}

/// A host permission the user can grant in System Settings.
#[derive(Clone, Copy, Debug)]
pub enum SystemPermission {
    /// Screen capture permission.
    ScreenRecording,
    /// Keyboard and pointer control permission.
    Accessibility,
}

/// Checks whether macOS authorizes screen recording in the calling process.
#[cfg(target_os = "macos")]
pub fn screen_recording_granted() -> bool {
    // SAFETY: this system function takes no arguments.
    unsafe { CGPreflightScreenCaptureAccess() }
}

/// Checks the current process; call this inside the host helper app on macOS.
pub fn check() -> SystemPermissions {
    #[cfg(target_os = "macos")]
    {
        SystemPermissions {
            applicable: true,
            screen_recording: screen_recording_granted(),
            // SAFETY: this system function takes no arguments.
            accessibility: unsafe { AXIsProcessTrusted() },
        }
    }
    #[cfg(not(target_os = "macos"))]
    SystemPermissions {
        applicable: false,
        screen_recording: true,
        accessibility: true,
    }
}

/// Requests permission from this process and opens the corresponding settings pane.
pub fn request(permission: SystemPermission) -> crate::Result<()> {
    #[cfg(target_os = "macos")]
    {
        use core_foundation::{
            base::TCFType, boolean::CFBoolean, dictionary::CFDictionary, string::CFString,
        };
        let pane = match permission {
            SystemPermission::ScreenRecording => {
                // SAFETY: system permission API has no arguments.
                unsafe {
                    CGRequestScreenCaptureAccess();
                }
                "Privacy_ScreenCapture"
            }
            SystemPermission::Accessibility => {
                // SAFETY: the framework owns this constant CFString.
                let key = unsafe { CFString::wrap_under_get_rule(kAXTrustedCheckOptionPrompt) };
                let options = CFDictionary::from_CFType_pairs(&[(key, CFBoolean::true_value())]);
                // SAFETY: options is a live CFDictionary with the documented boolean key.
                unsafe {
                    AXIsProcessTrustedWithOptions(options.as_concrete_TypeRef().cast());
                }
                "Privacy_Accessibility"
            }
        };
        let status = std::process::Command::new("/usr/bin/open")
            .arg(format!(
                "x-apple.systempreferences:com.apple.preference.security?{pane}"
            ))
            .status()?;
        if !status.success() {
            return Err(crate::Error::Connection(
                "could not open System Settings".into(),
            ));
        }
        Ok(())
    }
    #[cfg(not(target_os = "macos"))]
    {
        let _ = permission;
        Err(crate::Error::Connection(
            "manual host permissions are unavailable on this platform".into(),
        ))
    }
}

#[cfg(target_os = "macos")]
#[link(name = "CoreGraphics", kind = "framework")]
unsafe extern "C" {
    fn CGPreflightScreenCaptureAccess() -> bool;
    fn CGRequestScreenCaptureAccess() -> bool;
}
#[cfg(target_os = "macos")]
#[link(name = "ApplicationServices", kind = "framework")]
unsafe extern "C" {
    fn AXIsProcessTrusted() -> bool;
    fn AXIsProcessTrustedWithOptions(options: *const std::ffi::c_void) -> bool;
    static kAXTrustedCheckOptionPrompt: core_foundation::string::CFStringRef;
}
