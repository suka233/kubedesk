use std::thread;

use objc2_app_kit::{NSApplicationActivationOptions, NSRunningApplication};
use objc2_core_foundation::{CFArray, CFBoolean};

use super::*;

pub(super) fn window_list(
    options: CGWindowListOption,
) -> Result<CFRetained<CFArray<CFDictionary<CFString, CFType>>>> {
    relative_window_list(options, kCGNullWindowID)
}

fn relative_window_list(
    options: CGWindowListOption,
    relative: CGWindowID,
) -> Result<CFRetained<CFArray<CFDictionary<CFString, CFType>>>> {
    let windows = CGWindowListCopyWindowInfo(
        options | CGWindowListOption::ExcludeDesktopElements,
        relative,
    )
    .ok_or_else(|| CaptureError::Platform("Core Graphics window server unavailable".into()))?;
    // SAFETY: Quartz returns an array of window dictionaries with CFString keys.
    Ok(unsafe { windows.cast_unchecked() }.into())
}

/// Lists visible windows from front to back, excluding this process and the desktop wallpaper.
pub fn desktop_windows() -> Result<Vec<DesktopWindow>> {
    Ok(read_windows(
        window_list(CGWindowListOption::OptionOnScreenOnly)?,
        true,
        None,
    ))
}

/// Lists desktop windows including those that are hidden or on another Space.
pub fn all_desktop_windows() -> Result<Vec<DesktopWindow>> {
    Ok(read_windows(
        window_list(CGWindowListOption::OptionAll)?,
        false,
        None,
    ))
}

/// Reads the given on-screen window and windows above it belonging to the same process.
pub fn windows_above(target: WindowTarget) -> Result<Vec<DesktopWindow>> {
    let id = CGWindowID::try_from(target.id).map_err(|_| CaptureError::WindowNotFound)?;
    let windows = relative_window_list(
        CGWindowListOption::OptionOnScreenAboveWindow | CGWindowListOption::OptionIncludingWindow,
        id,
    )?;
    Ok(read_windows(windows, true, Some(target.owner_pid)))
}

fn read_windows(
    windows: CFRetained<CFArray<CFDictionary<CFString, CFType>>>,
    only_visible: bool,
    owner_pid: Option<u32>,
) -> Vec<DesktopWindow> {
    windows
        .iter()
        .filter_map(|window| {
            let number = |key| window.get(key)?.downcast::<CFNumber>().ok();
            // SAFETY: The dictionary keys are static Core Graphics strings.
            let pid = u32::try_from(number(unsafe { kCGWindowOwnerPID })?.as_i64()?).ok()?;
            if pid == std::process::id() || owner_pid.is_some_and(|owner| pid != owner) {
                return None;
            }
            // SAFETY: The dictionary keys are static Core Graphics strings.
            let (id, layer, bounds, owner, alpha) = unsafe {
                (
                    u64::try_from(number(kCGWindowNumber)?.as_i64()?).ok()?,
                    i32::try_from(number(kCGWindowLayer)?.as_i64()?).ok()?,
                    window
                        .get(kCGWindowBounds)?
                        .downcast::<CFDictionary>()
                        .ok()?,
                    window
                        .get(kCGWindowOwnerName)
                        .and_then(|name| name.downcast::<CFString>().ok()),
                    number(kCGWindowAlpha).and_then(|alpha| alpha.as_f64()),
                )
            };
            // SAFETY: This is a static Quartz dictionary key.
            let visible = (only_visible
                || window
                    .get(unsafe { kCGWindowIsOnscreen })
                    .and_then(|value| value.downcast::<CFBoolean>().ok())
                    .is_some_and(|onscreen| onscreen.value()))
                && alpha.is_none_or(|alpha| alpha > 0.0);
            if only_visible && !visible {
                return None;
            }
            let mut rect = CGRect::default();
            // SAFETY: This is the bounds dictionary from Quartz and rect is writable.
            if !unsafe { CGRectMakeWithDictionaryRepresentation(Some(&bounds), &mut rect) }
                || only_visible && (rect.size.width <= 0.0 || rect.size.height <= 0.0)
            {
                return None;
            }
            Some(DesktopWindow {
                id,
                // SAFETY: This is a static Quartz dictionary key.
                title: window
                    .get(unsafe { kCGWindowName })
                    .and_then(|name| name.downcast::<CFString>().ok())
                    .map_or_else(String::new, |name| name.to_string()),
                owner: DesktopApplication {
                    pid,
                    name: owner.map_or_else(String::new, |name| name.to_string()),
                },
                layer,
                visible,
                origin: LogicalPoint {
                    x: rect.origin.x,
                    y: rect.origin.y,
                },
                size: (rect.size.width, rect.size.height),
            })
        })
        .collect()
}

/// Returns the active display with the largest portion of a window.
pub fn window_display(window: &DesktopWindow) -> Option<String> {
    let overlap = |id| {
        let bounds = CGDisplayBounds(id);
        let width = (window.origin.x + window.size.0).min(bounds.origin.x + bounds.size.width)
            - window.origin.x.max(bounds.origin.x);
        let height = (window.origin.y + window.size.1).min(bounds.origin.y + bounds.size.height)
            - window.origin.y.max(bounds.origin.y);
        width.max(0.0) * height.max(0.0)
    };
    active_display_ids()
        .ok()?
        .into_iter()
        .map(|id| (id, overlap(id)))
        .filter(|&(_, area)| area > 0.0)
        .max_by(|a, b| a.1.total_cmp(&b.1))
        .and_then(|(id, _)| native_display_id(id).ok())
}

/// Returns the application currently receiving keyboard input.
pub fn foreground_application() -> Option<DesktopApplication> {
    let app = NSWorkspace::sharedWorkspace().frontmostApplication()?;
    Some(DesktopApplication {
        pid: app.processIdentifier().try_into().ok()?,
        name: app
            .localizedName()
            .map_or_else(String::new, |name| name.to_string()),
    })
}

/// Activates the process and waits briefly for the workspace to confirm the change.
pub fn activate_application(pid: u32) -> bool {
    let Ok(native_pid) = i32::try_from(pid) else {
        return false;
    };
    let Some(app) = NSRunningApplication::runningApplicationWithProcessIdentifier(native_pid)
    else {
        return false;
    };
    let is_foreground = || {
        NSWorkspace::sharedWorkspace()
            .frontmostApplication()
            .is_some_and(|current| current.processIdentifier() == native_pid)
    };
    if is_foreground() {
        return true;
    }
    if !app.activateWithOptions(NSApplicationActivationOptions::empty()) {
        return false;
    }
    let deadline = Instant::now() + Duration::from_millis(80);
    while !is_foreground() {
        if Instant::now() >= deadline {
            return false;
        }
        thread::sleep(Duration::from_millis(4));
    }
    true
}
