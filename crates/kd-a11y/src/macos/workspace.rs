use super::*;
use crate::workspace::{
    InstalledApp, Placement, Process, RunningApp, Window, WindowMode, ZoomApp, application_paths,
};
use core_foundation::{bundle::CFBundle, url::CFURL};
use core_graphics::{
    event::{CGEvent, CGEventFlags},
    event_source::{CGEventSource, CGEventSourceStateID},
};
use objc2_app_kit::{
    NSApplicationActivationOptions, NSApplicationActivationPolicy, NSRunningApplication,
    NSWorkspace,
};
use std::{
    ffi::c_char,
    path::Path,
    sync::{OnceLock, mpsc},
    thread,
    time::{Duration, Instant},
};

mod app_activity;
mod app_windows;
pub use app_activity::{AppActivity, AppNotification, read_app_activity};
pub use app_windows::{
    AppCaret, AppWindow, AppWindowObserver, AppWindowScan, activate_application, app_caret,
    app_window_identity_supported, app_windows, can_open_app_window, press_app_new_window,
};

const INPUT_LOOKUP_WAIT: Duration = Duration::from_millis(16);
const FRAME_RESTORE_BUDGET: Duration = Duration::from_millis(160);
const FRAME_RESTORE_INTERVAL: Duration = Duration::from_millis(30);
const FRAME_RESTORE_ATTEMPTS: usize = 4;

enum InputElement {
    AtPoint {
        x: f32,
        y: f32,
        titlebar: Option<Window>,
    },
    Focused,
}

struct InputLookup {
    element: InputElement,
    deadline: Instant,
    result: mpsc::Sender<Option<Hit>>,
}

struct Hit {
    pid: u32,
    name: String,
    titlebar: bool,
}

/// Looks up the AX hit owner in global desktop points, within a short input latency budget.
pub fn application_at_position(x: f64, y: f64) -> Option<(u32, String)> {
    hit_at_position(x, y, None).map(|hit| (hit.pid, hit.name))
}

/// Looks up the owner of the system-wide AX keyboard focus within the input latency budget.
pub fn keyboard_focus_application() -> Option<(u32, String)> {
    lookup_input_element(InputElement::Focused).map(|hit| (hit.pid, hit.name))
}

/// Checks whether the hit belongs to the identified window's native title bar.
pub fn native_titlebar(window: Window, x: f64, y: f64) -> bool {
    hit_at_position(x, y, Some(window)).is_some_and(|hit| hit.titlebar)
}

fn hit_at_position(x: f64, y: f64, titlebar: Option<Window>) -> Option<Hit> {
    lookup_input_element(InputElement::AtPoint {
        x: x as f32,
        y: y as f32,
        titlebar,
    })
}

fn lookup_input_element(element: InputElement) -> Option<Hit> {
    static WORKER: OnceLock<Option<mpsc::SyncSender<InputLookup>>> = OnceLock::new();
    let deadline = Instant::now() + INPUT_LOOKUP_WAIT;
    let worker = WORKER.get_or_init(|| {
        // A busy AX connection can outlast the input deadline. Bound its queue and
        // leave the process-wide AX messaging timeout used by other operations alone.
        let (sender, requests) = mpsc::sync_channel::<InputLookup>(1);
        thread::Builder::new()
            .name("accessibility-input-lookup".into())
            .spawn(move || {
                let system = Element::system_wide();
                for request in requests {
                    if Instant::now() >= request.deadline {
                        continue;
                    }
                    let owner = objc2::rc::autoreleasepool(|_| {
                        let system = system.as_ref()?;
                        let (element, titlebar) = match request.element {
                            InputElement::AtPoint { x, y, titlebar } => {
                                (system.at_position(x, y)?, titlebar)
                            }
                            InputElement::Focused => (
                                system
                                    .attribute("AXFocusedUIElement")
                                    .ok()
                                    .flatten()
                                    .and_then(Element::from_value)?,
                                None,
                            ),
                        };
                        let pid = element.pid()?;
                        let name =
                            NSRunningApplication::runningApplicationWithProcessIdentifier(pid)
                                .and_then(|app| {
                                    app.localizedName().or_else(|| app.bundleIdentifier())
                                })
                                .map_or_else(|| format!("PID {pid}"), |name| name.to_string());
                        let titlebar = titlebar.is_some_and(|window| {
                            window.owner.pid == pid as u32
                                && app_windows::is_titlebar(&element, window)
                        });
                        Some(Hit {
                            pid: pid as u32,
                            name,
                            titlebar,
                        })
                    });
                    let _ = request.result.send(owner);
                }
            })
            .ok()?;
        Some(sender)
    });
    let (result, response) = mpsc::channel();
    worker
        .as_ref()?
        .try_send(InputLookup {
            element,
            deadline,
            result,
        })
        .ok()?;
    response
        .recv_timeout(deadline.saturating_duration_since(Instant::now()))
        .ok()
        .flatten()
}

type GetWindowId = unsafe extern "C" fn(CFTypeRef, *mut window::CGWindowID) -> i32;

fn window_id_lookup() -> Option<GetWindowId> {
    unsafe extern "C" {
        fn dlsym(handle: *mut c_void, symbol: *const c_char) -> *mut c_void;
    }

    static LOOKUP: OnceLock<Option<GetWindowId>> = OnceLock::new();
    *LOOKUP.get_or_init(|| {
        // Darwin's special handle for looking up a symbol in loaded images.
        const RTLD_DEFAULT: *mut c_void = ptr::without_provenance_mut((-2_isize) as usize);
        // SAFETY: RTLD_DEFAULT is a valid dlsym handle and the symbol name is NUL-terminated.
        let symbol = unsafe { dlsym(RTLD_DEFAULT, c"_AXUIElementGetWindow".as_ptr()) };
        if symbol.is_null() {
            return None;
        }
        // SAFETY: ApplicationServices exports this symbol with the GetWindowId ABI.
        Some(unsafe { std::mem::transmute::<*mut c_void, GetWindowId>(symbol) })
    })
}

/// Resolves the launch identity of an application process.
pub fn process(pid: u32) -> Result<Process> {
    let app = NSRunningApplication::runningApplicationWithProcessIdentifier(pid as i32)
        .ok_or(Error::WindowNotFound)?;
    identity(&app).ok_or(Error::WindowNotFound)
}

fn identity(app: &NSRunningApplication) -> Option<Process> {
    let pid = u32::try_from(app.processIdentifier()).ok()?;
    let started = app.launchDate()?.timeIntervalSince1970().to_bits();
    Some(Process { pid, started })
}

fn bounds(dictionary: &CFDictionary) -> Option<LogicalRect> {
    let rect = dictionary_get(dictionary, "kCGWindowBounds")?.downcast::<CFDictionary>()?;
    Some(LogicalRect {
        x: dictionary_number(&rect, "X")?,
        y: dictionary_number(&rect, "Y")?,
        width: dictionary_number(&rect, "Width")?,
        height: dictionary_number(&rect, "Height")?,
    })
}

fn live(target: Window) -> Result<(LogicalRect, String)> {
    let id = u32::try_from(target.id.0).map_err(|_| Error::WindowNotFound)?;
    let raw = window::copy_window_info(window::kCGWindowListOptionIncludingWindow, id)
        .ok_or_else(|| Error::Unavailable("Core Graphics window server".into()))?;
    // SAFETY: The window server returns an array of CFDictionary values.
    let windows = unsafe { CFArray::<CFType>::wrap_under_get_rule(raw.as_concrete_TypeRef()) };
    for value in windows.iter() {
        if let Some(dictionary) = value.downcast::<CFDictionary>()
            && dictionary_number(&dictionary, "kCGWindowNumber") == Some(f64::from(id))
            && dictionary_number(&dictionary, "kCGWindowOwnerPID")
                == Some(f64::from(target.owner.pid))
            && process(target.owner.pid)? == target.owner
            && let Some(rect) = bounds(&dictionary)
        {
            let title = dictionary_get(&dictionary, "kCGWindowName")
                .as_ref()
                .and_then(cf_text)
                .unwrap_or_default();
            return Ok((rect, title));
        }
    }
    Err(Error::WindowNotFound)
}

fn element(target: Window) -> Result<Element> {
    reject_own_window(target.owner.pid)?;
    let (bounds, title) = live(target)?;
    if permissions().accessibility != PermissionStatus::Granted {
        return Err(Error::PermissionDenied("macOS accessibility"));
    }
    let app = Element::application(target.owner.pid)?;
    let windows = app.elements("AXWindows", app.count("AXWindows")?.min(10_000))?;
    // Window IDs distinguish windows with identical frames or missing titles.
    // Look up the private API at runtime so frame matching is still available on other releases.
    let exact_id = window_id_lookup().map(|get_window_id| {
        move |element: &Element| {
            let mut id = window::kCGNullWindowID;
            // SAFETY: The AX element is live and id is a writable CGWindowID output.
            ax_result(unsafe { get_window_id(element.raw(), &mut id) })?;
            Ok(id)
        }
    });
    select_window(
        windows,
        target.id,
        bounds,
        &title,
        exact_id,
        Element::logical_bounds,
        |window| window.text("AXTitle"),
    )
}

fn select_window<W>(
    windows: Vec<W>,
    id: WindowId,
    bounds: LogicalRect,
    title: &str,
    exact_id: Option<impl Fn(&W) -> Result<window::CGWindowID>>,
    logical_bounds: impl Fn(&W) -> Option<LogicalRect>,
    window_title: impl Fn(&W) -> Option<String>,
) -> Result<W> {
    let unidentified =
        || Error::Unavailable("could not uniquely identify the accessibility window".into());
    if let Some(exact_id) = exact_id {
        let mut failed = None;
        for window in windows {
            match exact_id(&window) {
                Ok(candidate)
                    if candidate != window::kCGNullWindowID && u64::from(candidate) == id.0 =>
                {
                    return Ok(window);
                }
                Err(error @ Error::PermissionDenied(_)) => return Err(error),
                Err(error @ Error::CannotComplete) => failed = Some(error),
                _ => {}
            }
        }
        return Err(failed.unwrap_or_else(unidentified));
    }

    let matches_bounds = |rect: LogicalRect| {
        (rect.x - bounds.x).abs() <= 1.0
            && (rect.y - bounds.y).abs() <= 1.0
            && (rect.width - bounds.width).abs() <= 1.0
            && (rect.height - bounds.height).abs() <= 1.0
    };
    let mut candidates: Vec<_> = windows
        .into_iter()
        .filter(|window| logical_bounds(window).is_some_and(matches_bounds))
        .collect();
    if candidates.len() > 1 && !title.is_empty() {
        candidates.retain(|window| window_title(window).as_deref() == Some(title));
    }
    if candidates.len() == 1 {
        Ok(candidates.remove(0))
    } else {
        Err(unidentified())
    }
}

/// Reads the current capture rectangle in desktop points.
pub fn rect(window: Window) -> Result<LogicalRect> {
    Ok(live(window)?.0)
}

fn application(owner: Process) -> Result<impl std::ops::Deref<Target = NSRunningApplication>> {
    let app = NSRunningApplication::runningApplicationWithProcessIdentifier(owner.pid as i32)
        .ok_or(Error::WindowNotFound)?;
    if identity(&app) != Some(owner) {
        return Err(Error::WindowNotFound);
    }
    Ok(app)
}

/// Unminimizes and raises a window using the Accessibility API when available.
pub fn activate(window: Window, _allow_input: bool) -> Result<()> {
    reject_own_window(window.owner.pid)?;
    live(window)?;
    let app = application(window.owner)?;
    if app.isHidden() {
        app.unhide();
    }
    let raised = app.isActive() || app.activateWithOptions(NSApplicationActivationOptions::empty());
    match element(window) {
        Ok(element) => {
            if element.boolean("AXMinimized") == Some(true) {
                element.set("AXMinimized", &CFBoolean::false_value())?;
            }
            element.perform("AXRaise")?;
            if raised || app.isActive() {
                Ok(())
            } else {
                Err(Error::Platform("application denied activation".into()))
            }
        }
        Err(Error::PermissionDenied(_))
            if raised
                && list_windows()?
                    .iter()
                    .any(|item| item.id == window.id && item.is_foreground) =>
        {
            Ok(())
        }
        Err(error) => Err(error),
    }
}

/// Reads geometry and fullscreen state before changing the window.
pub fn placement(window: Window) -> Result<Placement> {
    WindowGeometry::resolve(window)?.placement()
}

/// Reads a window's minimized state through Accessibility.
pub fn window_minimized(window: Window) -> Result<bool> {
    Ok(element(window)?.boolean("AXMinimized") == Some(true))
}

/// Changes a selected window's minimized state without raising another window.
pub fn set_window_minimized(window: Window, minimized: bool) -> Result<()> {
    let window = element(window)?;
    if window.boolean("AXMinimized") != Some(minimized) {
        window.set("AXMinimized", &CFBoolean::from(minimized))?;
    }
    Ok(())
}

fn fullscreen(element: &Element, enabled: bool) -> Result<()> {
    if element.boolean("AXFullScreen") == Some(enabled) {
        return Ok(());
    }
    element.set("AXFullScreen", &CFBoolean::from(enabled))?;
    for _ in 0..20 {
        if element.boolean("AXFullScreen") == Some(enabled) {
            return Ok(());
        }
        std::thread::sleep(Duration::from_millis(30));
    }
    Err(Error::Platform(
        "window fullscreen transition timed out".into(),
    ))
}

/// Leaves fullscreen before resizing and returns the normal geometry.
pub fn exit_special(window: Window) -> Result<LogicalRect> {
    WindowGeometry::resolve(window)?.exit_fullscreen()
}

/// A resolved Accessibility window for reading and requesting its geometry.
pub struct WindowGeometry(Element);

impl WindowGeometry {
    /// Resolves the window and verifies its owning process.
    pub fn resolve(window: Window) -> Result<Self> {
        element(window).map(Self)
    }

    /// Reads the current frame and mode from this resolved window.
    pub fn placement(&self) -> Result<Placement> {
        let bounds = self.0.read_logical_bounds()?;
        let mode = if self
            .0
            .attribute("AXFullScreen")?
            .as_ref()
            .and_then(cf_boolean)
            == Some(true)
        {
            WindowMode::Fullscreen
        } else {
            WindowMode::Normal
        };
        Ok(Placement {
            bounds,
            normal_bounds: None,
            mode,
        })
    }

    /// Leaves fullscreen and reads the normal window bounds.
    pub fn exit_fullscreen(&self) -> Result<LogicalRect> {
        if self
            .0
            .attribute("AXFullScreen")?
            .as_ref()
            .and_then(cf_boolean)
            == Some(true)
        {
            fullscreen(&self.0, false)?;
        }
        self.0.read_logical_bounds()
    }

    /// Requests a frame without reading it back through Accessibility.
    pub fn request_frame(&self, rect: LogicalRect, preserve_size: bool) -> Result<()> {
        set_bounds(&self.0, rect, !preserve_size && self.0.can_resize()?)
    }
}

trait WindowFrame {
    fn can_resize(&self) -> Result<bool>;
    fn bounds(&self) -> Result<LogicalRect>;
    fn set_position(&self, position: CGPoint) -> Result<()>;
    fn set_size(&self, size: CGSize) -> Result<()>;
}

impl WindowFrame for Element {
    fn can_resize(&self) -> Result<bool> {
        Ok(self.settable("AXSize")? == Some(true))
    }

    fn bounds(&self) -> Result<LogicalRect> {
        self.read_logical_bounds()
    }

    fn set_position(&self, position: CGPoint) -> Result<()> {
        // SAFETY: AXValue type 1 expects a CGPoint.
        set_geometry(self, "AXPosition", unsafe {
            AXValueCreate(1, ptr::from_ref(&position).cast())
        })
    }

    fn set_size(&self, size: CGSize) -> Result<()> {
        // SAFETY: AXValue type 2 expects a CGSize.
        set_geometry(self, "AXSize", unsafe {
            AXValueCreate(2, ptr::from_ref(&size).cast())
        })
    }
}

fn set_geometry(element: &Element, name: &str, value: CFTypeRef) -> Result<()> {
    if value.is_null() {
        return Err(Error::Unsupported("window geometry"));
    }
    // SAFETY: The nonnull value was returned by AXValueCreate and transfers ownership.
    let value = unsafe { CFType::wrap_under_create_rule(value) };
    element.set(name, &value)
}

fn set_bounds(frame: &impl WindowFrame, rect: LogicalRect, resizable: bool) -> Result<()> {
    let position = CGPoint::new(rect.x, rect.y);
    // An application can clamp size to the current display and shift the origin while resizing.
    frame.set_position(position)?;
    if resizable {
        frame.set_size(CGSize::new(rect.width, rect.height))?;
        frame.set_position(position)?;
    }
    Ok(())
}

fn change_bounds(
    frame: &impl WindowFrame,
    rect: LogicalRect,
    require_resizable: bool,
) -> Result<(LogicalRect, bool)> {
    let resizable = frame.can_resize()?;
    if require_resizable && !resizable {
        return Err(Error::Unsupported("window resizing"));
    }
    set_bounds(frame, rect, resizable)?;
    Ok((frame.bounds()?, resizable))
}

/// Attempts to set a window's frame; the application may impose a minimum size.
pub fn resize(window: Window, rect: LogicalRect) -> Result<LogicalRect> {
    change_bounds(&element(window)?, rect, true).map(|(actual, _)| actual)
}

/// Sets a window's position while preserving its size.
pub fn move_window(window: Window, x: f64, y: f64) -> Result<()> {
    element(window)?.set_position(CGPoint::new(x, y))
}

/// Requests a new size without moving the window.
pub fn resize_window(window: Window, width: f64, height: f64) -> Result<()> {
    element(window)?.set_size(CGSize::new(width, height))
}

/// Moves a window and resizes it when possible. Returns its actual frame and whether it is resizable.
pub fn move_and_resize(window: Window, rect: LogicalRect) -> Result<(LogicalRect, bool)> {
    change_bounds(&element(window)?, rect, false)
}

fn restore_frame(
    frame: &impl WindowFrame,
    rect: LogicalRect,
    display: Option<LogicalRect>,
) -> Result<()> {
    let close = |actual: f64, saved: f64| (actual - saved).abs() <= 2.0;
    let position_matches = |actual: LogicalRect| close(actual.x, rect.x) && close(actual.y, rect.y);
    let size_matches =
        |actual: LogicalRect| close(actual.width, rect.width) && close(actual.height, rect.height);
    let mismatch = |step, actual| {
        Error::Platform(format!(
            "could not {step}: requested {rect:?}, observed {actual:?}"
        ))
    };
    let position = CGPoint::new(rect.x, rect.y);
    let mut actual = frame.bounds()?;
    if !position_matches(actual) {
        frame.set_position(position)?;
        actual = frame.bounds()?;
        if !position_matches(actual)
            && display.is_some_and(|area| {
                // An oversized window can land with a clamped origin before it can shrink.
                let title_x = actual.x + actual.width.min(area.width) / 2.0;
                let title_y = actual.y + actual.height.min(24.0) / 2.0;
                !(area.x..area.x + area.width).contains(&title_x)
                    || !(area.y..area.y + area.height).contains(&title_y)
            })
        {
            return Err(mismatch(
                "move the window to the destination display",
                actual,
            ));
        }
    }
    if !size_matches(actual) && frame.can_resize()? {
        frame.set_size(CGSize::new(rect.width, rect.height))?;
        actual = frame.bounds()?;
        if !size_matches(actual) {
            return Err(mismatch("restore the window size", actual));
        }
    }
    if !position_matches(actual) {
        frame.set_position(position)?;
        actual = frame.bounds()?;
    }
    if !position_matches(actual) || !size_matches(actual) {
        return Err(mismatch("restore the window frame", actual));
    }
    Ok(())
}

fn restore_bounds(
    frame: &impl WindowFrame,
    rect: LogicalRect,
    display: Option<LogicalRect>,
) -> Result<()> {
    restore_bounds_with_clock(frame, rect, display, Instant::now, thread::sleep)
}

fn restore_bounds_with_clock(
    frame: &impl WindowFrame,
    rect: LogicalRect,
    display: Option<LogicalRect>,
    mut now: impl FnMut() -> Instant,
    mut sleep: impl FnMut(Duration),
) -> Result<()> {
    let deadline = now() + FRAME_RESTORE_BUDGET;
    let mut result = restore_frame(frame, rect, display);
    for _ in 1..FRAME_RESTORE_ATTEMPTS {
        let error = match &result {
            Err(error @ (Error::CannotComplete | Error::Platform(_))) => error,
            _ => break,
        };
        if deadline.saturating_duration_since(now()) <= FRAME_RESTORE_INTERVAL {
            break;
        }
        tracing::debug!(%error, "retrying window frame restoration");
        sleep(FRAME_RESTORE_INTERVAL);
        if now() >= deadline {
            break;
        }
        result = restore_frame(frame, rect, display);
    }
    result
}

/// Restores the saved frame and fullscreen state.
pub fn restore(window: Window, saved: Placement) -> Result<()> {
    restore_placement(window, saved, None)
}

/// Restores a frame after moving onto the given display in desktop points.
pub fn restore_on_display(window: Window, saved: Placement, display: LogicalRect) -> Result<()> {
    restore_placement(window, saved, Some(display))
}

fn restore_placement(window: Window, saved: Placement, display: Option<LogicalRect>) -> Result<()> {
    let element = element(window)?;
    if saved.mode == WindowMode::Fullscreen {
        if let Some(bounds) = saved.normal_bounds {
            if element.boolean("AXFullScreen") == Some(true) {
                return Ok(());
            }
            restore_bounds(&element, bounds, display)?;
        }
        fullscreen(&element, true)
    } else {
        if element.boolean("AXFullScreen") == Some(true) {
            fullscreen(&element, false)?;
        }
        restore_bounds(&element, saved.bounds, display)
    }
}

/// Requests a normal close through the application's window close button.
pub fn close(window: Window) -> Result<()> {
    let element = element(window)?;
    if let Some(button) = element
        .attribute("AXCloseButton")?
        .and_then(Element::from_value)
    {
        button.perform("AXPress")
    } else {
        element.perform("AXClose")
    }
}

/// Requests that the app quit through AppKit, including its normal save handling.
pub fn quit(owner: Process, _windows: &[Window]) -> Result<()> {
    reject_own_window(owner.pid)?;
    if application(owner)?.terminate() {
        Ok(())
    } else {
        Err(Error::Platform("application denied termination".into()))
    }
}

/// Posts Cmd+N to the resolved application process and checks for a new window.
pub fn new_window(owner: Process, _window: Option<Window>) -> Result<()> {
    reject_own_window(owner.pid)?;
    if permissions().accessibility != PermissionStatus::Granted {
        return Err(Error::PermissionDenied("macOS accessibility"));
    }
    application(owner)?;
    let app = Element::application(owner.pid)?;
    let before = app.count("AXWindows")?;
    post_shortcut(owner, 45, CGEventFlags::CGEventFlagCommand)?;
    for _ in 0..12 {
        std::thread::sleep(Duration::from_millis(60));
        if app.count("AXWindows")? > before {
            return Ok(());
        }
    }
    Err(Error::Unsupported("new window was not observed"))
}

/// Sends one app zoom shortcut only while the resolved window is foreground.
pub fn zoom_step(window: Window, app: ZoomApp, increase: bool) -> Result<()> {
    let target = element(window)?;
    let mut flags = CGEventFlags::CGEventFlagCommand;
    let key = match (app, increase) {
        (ZoomApp::MacTerminal | ZoomApp::ITerm2, true) => {
            flags |= CGEventFlags::CGEventFlagShift;
            24 // Equal key with Shift produces Plus.
        }
        (ZoomApp::MacVsCode, true) => 24,
        (ZoomApp::MacTerminal | ZoomApp::ITerm2 | ZoomApp::MacVsCode, false) => 27,
        _ => return Err(Error::Unsupported("application zoom")),
    };
    if !application(window.owner)?.isActive()
        || Element::application(window.owner.pid)?.attribute("AXFocusedWindow")? != Some(target.0)
    {
        return Err(Error::Platform("workspace window is not foreground".into()));
    }
    post_shortcut(window.owner, key, flags)
}

fn post_shortcut(owner: Process, key: u16, flags: CGEventFlags) -> Result<()> {
    let source = CGEventSource::new(CGEventSourceStateID::HIDSystemState)
        .map_err(|()| Error::Platform("keyboard event source unavailable".into()))?;
    let down = CGEvent::new_keyboard_event(source.clone(), key, true);
    let up = CGEvent::new_keyboard_event(source, key, false);
    let (Ok(down), Ok(up)) = (down, up) else {
        return Err(Error::Platform("keyboard event creation failed".into()));
    };
    for event in [down, up] {
        event.set_flags(flags);
        event.post_to_pid(owner.pid as i32);
    }
    Ok(())
}

/// Enumerates running regular applications using the local workspace.
pub fn running_apps(_: &[WindowInfo], _: &[InstalledApp]) -> Vec<RunningApp> {
    NSWorkspace::sharedWorkspace()
        .runningApplications()
        .iter()
        .filter_map(|app| running_app(&app, |_| true))
        .collect()
}

/// Finds the first running regular application at the given bundle path.
pub fn running_app_at(path: &Path) -> Option<RunningApp> {
    NSWorkspace::sharedWorkspace()
        .runningApplications()
        .iter()
        .find_map(|app| running_app(&app, |bundle| bundle == path))
}

fn running_app(
    app: &NSRunningApplication,
    matches_path: impl FnOnce(&Path) -> bool,
) -> Option<RunningApp> {
    if app.activationPolicy() != NSApplicationActivationPolicy::Regular
        || app.processIdentifier() as u32 == std::process::id()
    {
        return None;
    }
    let url = app.bundleURL()?;
    // SAFETY: NSURL is toll-free bridged to CFURL and retained for this scope.
    let url = unsafe { CFURL::wrap_under_get_rule(std::ptr::from_ref(&*url).cast()) };
    let path = url.to_path()?;
    if !matches_path(&path) {
        return None;
    }
    Some(RunningApp {
        path,
        name: app.localizedName()?.to_string(),
        process: identity(app)?,
        identifier: app.bundleIdentifier().map(|value| value.to_string()),
    })
}

/// Lists application bundles under the system application library.
pub fn installed_apps() -> Vec<InstalledApp> {
    application_paths(&["/Applications".into()], "app", |_| {})
        .into_iter()
        .filter(|path| path.is_dir())
        .filter_map(|path| {
            let name = path.file_stem()?.to_string_lossy().into_owned();
            let identifier = CFURL::from_path(&path, true)
                .and_then(CFBundle::new)
                .and_then(|bundle| {
                    bundle
                        .info_dictionary()
                        .find(CFString::from_static_string("CFBundleIdentifier"))?
                        .downcast::<CFString>()
                })
                .map(|value| value.to_string());
            Some(InstalledApp {
                path,
                name,
                executable: None,
                identifier,
            })
        })
        .collect()
}

/// Opens a locally discovered application bundle using Launch Services.
pub fn launch(path: &Path) -> Result<()> {
    let url = CFURL::from_path(path, true).ok_or(Error::InvalidInput("application bundle URL"))?;
    // SAFETY: CFURL is toll-free bridged to NSURL; the owned URL lives through the call.
    if NSWorkspace::sharedWorkspace().openURL(unsafe { &*url.as_concrete_TypeRef().cast() }) {
        Ok(())
    } else {
        Err(Error::Platform(
            "Launch Services rejected the application".into(),
        ))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::cell::{Cell, RefCell};

    const FRAME: LogicalRect = LogicalRect {
        x: 10.0,
        y: 20.0,
        width: 800.0,
        height: 600.0,
    };

    #[derive(Debug, PartialEq)]
    enum FrameCall {
        CheckSize,
        ReadBounds,
        SetPosition(f64, f64),
        SetSize(f64, f64),
    }

    struct FakeFrame {
        actual: Cell<LogicalRect>,
        calls: RefCell<Vec<FrameCall>>,
        resizable: bool,
        y_offset: f64,
        ignored_moves: Cell<u32>,
        ignored_widths: Cell<u32>,
    }

    impl FakeFrame {
        fn new(actual: LogicalRect, resizable: bool) -> Self {
            Self {
                actual: Cell::new(actual),
                calls: RefCell::default(),
                resizable,
                y_offset: 0.0,
                ignored_moves: Cell::new(0),
                ignored_widths: Cell::new(0),
            }
        }
    }

    impl WindowFrame for FakeFrame {
        fn can_resize(&self) -> Result<bool> {
            self.calls.borrow_mut().push(FrameCall::CheckSize);
            Ok(self.resizable)
        }

        fn bounds(&self) -> Result<LogicalRect> {
            self.calls.borrow_mut().push(FrameCall::ReadBounds);
            Ok(self.actual.get())
        }

        fn set_position(&self, position: CGPoint) -> Result<()> {
            self.calls
                .borrow_mut()
                .push(FrameCall::SetPosition(position.x, position.y));
            if self.ignored_moves.get() > 0 {
                self.ignored_moves.set(self.ignored_moves.get() - 1);
                return Ok(());
            }
            self.actual.set(LogicalRect {
                x: position.x,
                y: position.y + self.y_offset,
                ..self.actual.get()
            });
            Ok(())
        }

        fn set_size(&self, size: CGSize) -> Result<()> {
            assert!(self.resizable);
            self.calls
                .borrow_mut()
                .push(FrameCall::SetSize(size.width, size.height));
            let actual = self.actual.get();
            let width = if self.ignored_widths.get() > 0 {
                self.ignored_widths.set(self.ignored_widths.get() - 1);
                actual.width
            } else {
                size.width
            };
            self.actual.set(LogicalRect {
                y: actual.y + 4.0,
                width,
                height: size.height.min(1060.0 - actual.y),
                ..actual
            });
            Ok(())
        }
    }

    #[test]
    fn own_window_is_rejected_before_native_lookup() {
        let owner = Process {
            pid: std::process::id(),
            started: 0,
        };
        let window = Window {
            id: WindowId(u64::MAX),
            owner,
        };
        let saved = Placement {
            bounds: FRAME,
            normal_bounds: None,
            mode: WindowMode::Normal,
        };
        for (action, result) in [
            ("AX application", Element::application(owner.pid).map(drop)),
            ("activation", activate(window, true)),
            ("placement", placement(window).map(drop)),
            ("leave fullscreen", exit_special(window).map(drop)),
            ("resize", resize(window, FRAME).map(drop)),
            ("move", move_and_resize(window, FRAME).map(drop)),
            ("restore", restore(window, saved)),
            ("close", close(window)),
            ("zoom", zoom_step(window, ZoomApp::MacTerminal, true)),
            ("new window", new_window(owner, Some(window))),
            ("quit", quit(owner, &[window])),
        ] {
            assert!(
                matches!(result, Err(Error::Unsupported("own window"))),
                "{action}: {result:?}"
            );
        }
    }

    #[test]
    fn restore_positions_before_and_after_sizing() {
        use FrameCall::*;

        let saved = LogicalRect {
            x: 0.0,
            y: 67.0,
            width: 1728.0,
            height: 988.0,
        };
        let frame = FakeFrame::new(
            LogicalRect {
                y: 207.0,
                height: 853.0,
                ..saved
            },
            true,
        );

        restore_bounds(&frame, saved, None).unwrap();

        assert_eq!(frame.actual.get(), saved);
        assert_eq!(
            *frame.calls.borrow(),
            [
                ReadBounds,
                SetPosition(0.0, 67.0),
                ReadBounds,
                CheckSize,
                SetSize(1728.0, 988.0),
                ReadBounds,
                SetPosition(0.0, 67.0),
                ReadBounds
            ]
        );
    }

    #[test]
    fn restore_waits_for_the_destination_display_and_retries_a_partial_resize() {
        use FrameCall::*;

        let saved = LogicalRect {
            x: 0.0,
            y: 33.0,
            width: 680.0,
            height: 512.0,
        };
        let display = LogicalRect {
            x: 0.0,
            y: 0.0,
            width: 1728.0,
            height: 1117.0,
        };
        let frame = FakeFrame::new(
            LogicalRect {
                x: 3648.0,
                y: 30.0,
                width: 800.0,
                height: 570.0,
            },
            true,
        );
        frame.ignored_moves.set(1);
        frame.ignored_widths.set(1);

        let started = Instant::now();
        let elapsed = Cell::new(Duration::ZERO);
        restore_bounds_with_clock(
            &frame,
            saved,
            Some(display),
            || started + elapsed.get(),
            |delay| elapsed.set(elapsed.get() + delay),
        )
        .unwrap();

        assert_eq!(frame.actual.get(), saved);
        assert_eq!(elapsed.get(), 2 * FRAME_RESTORE_INTERVAL);
        let calls = frame.calls.borrow();
        assert!(calls.starts_with(&[
            ReadBounds,
            SetPosition(0.0, 33.0),
            ReadBounds,
            ReadBounds,
            SetPosition(0.0, 33.0),
            ReadBounds,
            CheckSize,
            SetSize(680.0, 512.0),
            ReadBounds,
        ]));
        assert_eq!(
            calls
                .iter()
                .filter(|call| **call == SetSize(680.0, 512.0))
                .count(),
            2
        );
    }

    #[test]
    fn move_positions_before_and_after_sizing() {
        use FrameCall::*;

        let frame = FakeFrame::new(FRAME, true);
        let target = LogicalRect {
            x: 1904.0,
            y: 40.0,
            width: 900.0,
            height: 700.0,
        };

        assert_eq!(
            change_bounds(&frame, target, false).unwrap(),
            (target, true)
        );
        assert_eq!(
            *frame.calls.borrow(),
            [
                CheckSize,
                SetPosition(1904.0, 40.0),
                SetSize(900.0, 700.0),
                SetPosition(1904.0, 40.0),
                ReadBounds
            ]
        );
    }

    #[test]
    fn fixed_size_window_moves_and_restores_by_position_only() {
        use FrameCall::*;

        let original = LogicalRect {
            x: 0.0,
            y: 213.0,
            ..FRAME
        };
        let frame = FakeFrame::new(original, false);
        let target = LogicalRect {
            x: 1904.0,
            y: 40.0,
            width: 500.0,
            height: 500.0,
        };
        let moved = LogicalRect {
            x: target.x,
            y: target.y,
            ..original
        };

        assert_eq!(
            change_bounds(&frame, target, false).unwrap(),
            (moved, false)
        );
        assert_eq!(
            *frame.calls.borrow(),
            [CheckSize, SetPosition(1904.0, 40.0), ReadBounds]
        );
        frame.calls.borrow_mut().clear();

        restore_bounds(&frame, original, None).unwrap();

        assert_eq!(frame.actual.get(), original);
        assert_eq!(
            *frame.calls.borrow(),
            [ReadBounds, SetPosition(0.0, 213.0), ReadBounds]
        );

        let different_size = LogicalRect {
            height: 700.0,
            ..original
        };
        assert!(matches!(
            restore_bounds(&frame, different_size, None),
            Err(Error::Platform(_))
        ));
    }

    #[test]
    fn restore_verifies_the_actual_frame_with_two_point_tolerance() {
        let saved = LogicalRect {
            y: FRAME.y + 10.0,
            ..FRAME
        };
        for resizable in [true, false] {
            let mut frame = FakeFrame::new(FRAME, resizable);
            frame.y_offset = 2.0;
            restore_bounds(&frame, saved, None).unwrap();
            frame.actual.set(FRAME);
            frame.y_offset = 2.25;
            assert!(matches!(
                restore_bounds(&frame, saved, None),
                Err(Error::Platform(_))
            ));
        }

        let frame = FakeFrame::new(FRAME, true);
        let too_tall = LogicalRect {
            height: 1033.0,
            ..saved
        };
        assert!(matches!(
            restore_bounds(&frame, too_tall, None),
            Err(Error::Platform(_))
        ));
        assert!(
            frame
                .calls
                .borrow()
                .iter()
                .filter(|call| matches!(call, FrameCall::SetSize(..)))
                .count()
                <= FRAME_RESTORE_ATTEMPTS
        );
    }

    #[test]
    fn identical_untitled_windows_are_selected_by_id() {
        let windows = vec![41, 42];
        assert_eq!(
            select_window(
                windows,
                WindowId(42),
                FRAME,
                "",
                Some(|id: &u32| Ok(*id)),
                |_| Some(FRAME),
                |_| None,
            )
            .unwrap(),
            42
        );
    }

    #[test]
    fn missing_id_lookup_uses_the_frame_and_title() {
        let windows = vec![
            (FRAME, "Other"),
            (LogicalRect { x: 11.0, ..FRAME }, "Target"),
            (LogicalRect { x: 12.0, ..FRAME }, "Target"),
        ];
        assert_eq!(
            select_window(
                windows,
                WindowId(42),
                FRAME,
                "Target",
                None::<fn(&(LogicalRect, &str)) -> Result<window::CGWindowID>>,
                |window| Some(window.0),
                |window| Some(window.1.to_owned()),
            )
            .unwrap()
            .0
            .x,
            11.0
        );
    }

    #[test]
    fn an_id_lookup_with_no_match_does_not_guess_from_the_frame() {
        let result = select_window(
            vec![41],
            WindowId(42),
            FRAME,
            "",
            Some(|id: &u32| Ok(*id)),
            |_| Some(FRAME),
            |_| None,
        );
        assert!(matches!(result, Err(Error::Unavailable(_))));
    }
}
