use std::{
    collections::HashMap,
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
    },
    thread::JoinHandle,
};

use core_foundation::runloop::{
    CFRunLoop, CFRunLoopRunResult, CFRunLoopSource, CFRunLoopSourceRef, kCFRunLoopDefaultMode,
};

use super::*;

mod caret;
pub use caret::{AppCaret, app_caret};

const APPLICATION_NOTIFICATIONS: &[&str] = &[
    "AXWindowCreated",
    "AXFocusedWindowChanged",
    "AXMainWindowChanged",
    "AXMenuOpened",
    "AXMenuClosed",
    "AXApplicationActivated",
    "AXApplicationDeactivated",
];
const WINDOW_MOVED: &str = "AXMoved";
const WINDOW_NOTIFICATIONS: &[&str] = &[
    "AXTitleChanged",
    WINDOW_MOVED,
    "AXResized",
    "AXUIElementDestroyed",
    "AXSheetCreated",
    "AXWindowMiniaturized",
    "AXWindowDeminiaturized",
];
const OBSERVER_POLL: Duration = Duration::from_millis(50);
const OBSERVER_AX_TIMEOUT: f32 = 0.25;
const NOTIFICATION_UNSUPPORTED: i32 = -25207;
const NOTIFICATION_ALREADY_REGISTERED: i32 = -25209;

type Callback = unsafe extern "C" fn(CFTypeRef, CFTypeRef, CFStringRef, *mut c_void);

#[link(name = "ApplicationServices", kind = "framework")]
unsafe extern "C" {
    fn AXObserverCreate(pid: i32, callback: Callback, observer: *mut CFTypeRef) -> i32;
    fn AXObserverGetRunLoopSource(observer: CFTypeRef) -> CFRunLoopSourceRef;
    fn AXObserverAddNotification(
        observer: CFTypeRef,
        element: CFTypeRef,
        name: CFStringRef,
        context: *mut c_void,
    ) -> i32;
    fn AXObserverRemoveNotification(
        observer: CFTypeRef,
        element: CFTypeRef,
        name: CFStringRef,
    ) -> i32;
}

struct ObserverChanges {
    windows: mpsc::SyncSender<()>,
    caret: Option<Arc<AtomicBool>>,
}

unsafe extern "C" fn changed(
    _: CFTypeRef,
    element: CFTypeRef,
    name: CFStringRef,
    context: *mut c_void,
) {
    // SAFETY: The worker retains the notification context until all registrations are removed.
    let changes = unsafe { &*context.cast::<ObserverChanges>() };
    if let Some(caret) = &changes.caret {
        caret.store(true, Ordering::Release);
        // SAFETY: AX supplies the live notification name for the duration of this callback.
        if unsafe { CFString::wrap_under_get_rule(name) } == CFString::new("AXSelectedTextChanged")
        {
            return;
        }
    }
    let queued = changes.windows.try_send(()).is_ok();
    if tracing::enabled!(tracing::Level::TRACE) {
        // SAFETY: AX supplies a live notification name and element for the callback.
        let name = unsafe { CFString::wrap_under_get_rule(name) };
        if name == CFString::new(WINDOW_MOVED) {
            tracing::trace!(window_id = ?window_id(element), queued, "app view AX move notification");
        }
    }
}

/// A window identified through its owning application's accessibility tree.
pub struct AppWindow {
    /// The native target, including process launch identity.
    pub window: Window,
    /// Window title available through Accessibility.
    pub title: String,
    /// Whether the system describes this window as a dialog.
    pub dialog: bool,
    /// Whether it is the application's current focused window.
    pub focused: bool,
    /// Whether Accessibility exposes a close button for the window.
    pub has_close_button: bool,
    /// Native title bar in points from the top-left corner of the window.
    pub title_bar: Option<LogicalRect>,
    /// Bounds enclosing the native window buttons, in window-relative points.
    pub window_buttons: Option<LogicalRect>,
    /// Attached sheets whose Quartz window IDs can be resolved.
    pub sheets: Vec<u64>,
}

fn id(element: &Element) -> Option<u64> {
    window_id(element.raw())
}

fn element_attribute(element: &Element, name: &str) -> Option<Element> {
    element
        .attribute(name)
        .ok()
        .flatten()
        .and_then(Element::from_value)
}

fn window_chrome(
    window: &Element,
    title_bar: Option<&Element>,
    close: Option<&Element>,
) -> Option<(LogicalRect, Option<LogicalRect>)> {
    let title_bar = title_bar.and_then(Element::logical_bounds);
    let title =
        element_attribute(window, "AXTitleUIElement").and_then(|element| element.logical_bounds());
    if title_bar.is_none() && title.is_none() {
        return None;
    }
    let frame = window.logical_bounds()?;
    if !frame.width.is_finite() || frame.width <= 0.0 || !frame.height.is_finite() {
        return None;
    }
    let minimize = element_attribute(window, "AXMinimizeButton");
    let zoom = element_attribute(window, "AXZoomButton");
    let buttons = [close, minimize.as_ref(), zoom.as_ref()];
    let buttons = button_regions(
        frame,
        buttons
            .into_iter()
            .flatten()
            .filter_map(Element::logical_bounds),
    );
    let content_top = || {
        let count = window.count("AXContents").ok()?.min(128);
        window
            .elements("AXContents", count)
            .ok()?
            .iter()
            .filter_map(Element::logical_bounds)
            .map(|bounds| bounds.y)
            .min_by(f64::total_cmp)
    };
    let button_bottom = buttons.map_or(0.0, |bounds| bounds.y + bounds.height);
    let height = if let Some(bar) = title_bar {
        bar.y + bar.height - frame.y
    } else if let Some(top) = content_top() {
        top - frame.y
    } else {
        // Some AX trees flatten the content view into controls with arbitrary
        // top margins. Use only the extent of the measured system controls.
        let title = title?;
        (title.y + title.height - frame.y).max(button_bottom)
    };
    if !height.is_finite() || height <= 0.0 || height < button_bottom || height >= frame.height {
        return None;
    }
    Some((
        LogicalRect {
            x: 0.0,
            y: 0.0,
            width: frame.width,
            height,
        },
        buttons,
    ))
}

fn button_regions(
    frame: LogicalRect,
    buttons: impl Iterator<Item = LogicalRect>,
) -> Option<LogicalRect> {
    buttons
        .filter_map(|button| {
            let x = button.x - frame.x;
            let y = button.y - frame.y;
            (x >= 0.0
                && y >= 0.0
                && button.width > 0.0
                && button.height > 0.0
                && x + button.width <= frame.width
                && y + button.height <= frame.height)
                .then_some(LogicalRect { x, y, ..button })
        })
        .reduce(|left, right| {
            let x = left.x.min(right.x);
            let y = left.y.min(right.y);
            LogicalRect {
                x,
                y,
                width: (left.x + left.width).max(right.x + right.width) - x,
                height: (left.y + left.height).max(right.y + right.height) - y,
            }
        })
}

fn window_id(element: CFTypeRef) -> Option<u64> {
    let mut id = 0;
    // SAFETY: The element is live and the output is writable.
    (unsafe { window_id_lookup()?(element, &mut id) } == 0 && id != 0).then_some(u64::from(id))
}

/// Whether native AX elements can be matched to window numbers.
pub fn app_window_identity_supported() -> bool {
    window_id_lookup().is_some()
}

fn elements(app: &Element) -> Result<Vec<Element>> {
    app.elements("AXWindows", app.count("AXWindows")?.min(256))
}

/// Activates an application and raises its window within the supplied deadline.
pub fn activate_application(
    owner: Process,
    window_id: Option<WindowId>,
    deadline: Instant,
) -> Result<()> {
    reject_own_window(owner.pid)?;
    let app = application(owner)?;
    if app.isHidden() {
        app.unhide();
    }
    // Keep part of the attempt available for AppKit activation and foreground confirmation.
    let now = Instant::now();
    let ax_deadline = now + deadline.saturating_duration_since(now) / 2;
    let limit_ax = |element: &Element| {
        let remaining = ax_deadline.saturating_duration_since(Instant::now());
        if remaining.is_zero() {
            return Err(Error::CannotComplete);
        }
        element.set_messaging_timeout(remaining.as_secs_f32())
    };
    let accessibility = (|| {
        let app = Element::application(owner.pid)?;
        limit_ax(&app)?;
        let value = CFBoolean::true_value();
        let frontmost = app.set("AXFrontmost", &value);
        limit_ax(&app)?;
        let window = match window_id {
            Some(wanted) => {
                let count = app.count("AXWindows")?.min(256);
                limit_ax(&app)?;
                let mut selected = None;
                for window in app.elements("AXWindows", count)? {
                    limit_ax(&window)?;
                    if id(&window) == Some(wanted.0) {
                        selected = Some(window);
                        break;
                    }
                }
                selected.ok_or(Error::WindowNotFound)?
            }
            None => app
                .attribute("AXMainWindow")
                .ok()
                .flatten()
                .or_else(|| {
                    limit_ax(&app).ok()?;
                    app.attribute("AXFocusedWindow").ok().flatten()
                })
                .and_then(Element::from_value)
                .or_else(|| {
                    limit_ax(&app).ok()?;
                    app.elements("AXWindows", 1).ok()?.into_iter().next()
                })
                .ok_or(Error::WindowNotFound)?,
        };
        limit_ax(&window)?;
        if window.boolean("AXMinimized") == Some(true) {
            limit_ax(&window)?;
            window.set("AXMinimized", &CFBoolean::false_value())?;
        }
        limit_ax(&window)?;
        let main = window.set("AXMain", &value);
        limit_ax(&window)?;
        window.perform("AXRaise").and(main).and(frontmost)
    })();
    if let Err(error) = &accessibility {
        tracing::debug!(pid = owner.pid, ?window_id, %error, "accessibility activation incomplete");
    }

    let is_foreground = || {
        NSWorkspace::sharedWorkspace()
            .frontmostApplication()
            .is_some_and(|current| current.processIdentifier() == app.processIdentifier())
    };
    if !is_foreground() && Instant::now() < deadline {
        app.activateWithOptions(NSApplicationActivationOptions::empty());
    }
    while !is_foreground() {
        let remaining = deadline.saturating_duration_since(Instant::now());
        if remaining.is_zero() {
            return Err(accessibility
                .err()
                .unwrap_or_else(|| Error::Platform("application denied activation".into())));
        }
        thread::sleep(remaining.min(Duration::from_millis(4)));
    }
    if window_id.is_some() && matches!(accessibility, Err(Error::WindowNotFound)) {
        return accessibility;
    }
    Ok(())
}

/// Enumerates an application's standard windows, optionally including top-level dialogs.
pub fn app_windows(owner: Process, dialogs: bool) -> Result<Vec<AppWindow>> {
    if process(owner.pid)? != owner {
        return Err(Error::WindowNotFound);
    }
    let app = Element::application(owner.pid)?;
    app.set_messaging_timeout(0.25)?;
    let main = app
        .attribute("AXFocusedWindow")
        .ok()
        .flatten()
        .or_else(|| app.attribute("AXMainWindow").ok().flatten())
        .and_then(Element::from_value)
        .and_then(|window| id(&window));
    let mut results = Vec::new();
    let debug = tracing::enabled!(tracing::Level::DEBUG);
    for element in elements(&app)? {
        let role = element.text("AXRole");
        if role.as_deref() != Some("AXWindow") && !debug {
            continue;
        }
        let Some(number) = id(&element) else { continue };
        let subrole = element.text("AXSubrole");
        let dialog = matches!(
            subrole.as_deref(),
            Some("AXDialog" | "AXSystemDialog" | "AXFloatingWindow")
        );
        let top_level = role.as_deref() == Some("AXWindow")
            && (subrole.as_deref() == Some("AXStandardWindow") || dialogs && dialog);
        if !top_level && !debug {
            continue;
        }
        let close_button = element_attribute(&element, "AXCloseButton");
        let title = (dialogs || debug)
            .then(|| element.text("AXTitle"))
            .flatten();
        if debug {
            let parent = element_attribute(&element, "AXParent");
            tracing::debug!(
                pid = owner.pid,
                window_id = number,
                ?role,
                ?subrole,
                ?title,
                ax_main = ?element.boolean("AXMain"),
                ax_minimized = ?element.boolean("AXMinimized"),
                ax_close_button = close_button.is_some(),
                ax_minimize_button = element_attribute(&element, "AXMinimizeButton").is_some(),
                ax_size = ?element.read_logical_size().ok().map(|size| (size.width, size.height)),
                ax_parent_role = ?parent.as_ref().and_then(|parent| parent.text("AXRole")),
                ax_parent_pid = ?parent.as_ref().and_then(Element::pid),
                ax_parent_window_id = ?parent.as_ref().and_then(id),
                "app view AX window attributes"
            );
        }
        if !top_level {
            continue;
        }
        let mut sheets = Vec::new();
        let chrome = if dialogs {
            let children = element
                .elements(
                    "AXChildren",
                    element.count("AXChildren").unwrap_or(0).min(128),
                )
                .unwrap_or_default();
            let mut title_bar = None;
            for child in &children {
                match child.text("AXRole").as_deref() {
                    Some("AXTitleBar") => title_bar = Some(child),
                    Some("AXSheet") => {
                        if let Some(sheet) = id(child).filter(|&sheet| sheet != number) {
                            sheets.push(sheet);
                        }
                    }
                    _ => {}
                }
            }
            window_chrome(&element, title_bar, close_button.as_ref())
        } else {
            None
        };
        tracing::debug!(
            pid = owner.pid,
            window_id = number,
            ?chrome,
            "app view window chrome"
        );
        results.push(AppWindow {
            window: Window {
                id: WindowId(number),
                owner,
            },
            title: if dialogs {
                title.unwrap_or_default()
            } else {
                String::new()
            },
            dialog,
            focused: Some(number) == main,
            has_close_button: close_button.is_some(),
            title_bar: chrome.map(|(title_bar, _)| title_bar),
            window_buttons: chrome.and_then(|(_, window_buttons)| window_buttons),
            sheets,
        });
    }
    if dialogs {
        let sheets: Vec<_> = results
            .iter()
            .flat_map(|window| window.sheets.iter().copied())
            .collect();
        results.retain(|window| !sheets.contains(&window.window.id.0));
    }
    results.sort_by_key(|window| !window.focused);
    Ok(results)
}

pub(super) fn is_titlebar(hit: &Element, window: Window) -> bool {
    if process(window.owner.pid).ok() != Some(window.owner) {
        return false;
    }
    let Some(parent) = hit
        .attribute("AXWindow")
        .ok()
        .flatten()
        .and_then(Element::from_value)
    else {
        return false;
    };
    id(&parent) == Some(window.id.0)
        && (hit.text("AXRole").as_deref() == Some("AXTitleBar")
            || parent
                .attribute("AXTitleUIElement")
                .ok()
                .flatten()
                .is_some_and(|title| title == hit.0))
}

/// Accessibility notifications serviced by a dedicated run loop thread.
pub struct AppWindowObserver {
    changes: mpsc::Receiver<()>,
    refresh: Option<mpsc::SyncSender<()>>,
    worker: Option<JoinHandle<()>>,
}

impl AppWindowObserver {
    /// Starts the worker that registers and drains the application's notifications.
    pub fn new(owner: Process) -> Result<Self> {
        Self::with_caret(owner, None)
    }

    /// Marks the caret dirty on focus and text selection notifications.
    pub fn with_caret(owner: Process, caret: Option<Arc<AtomicBool>>) -> Result<Self> {
        Self::spawn(move |requests, changes| {
            let run = || {
                let mut observer =
                    objc2::rc::autoreleasepool(|_| NativeObserver::new(owner, &changes, caret))?;
                tracing::info!(pid = owner.pid, "app view AX observer created");
                let result = run_observer(&requests, || observer.sync());
                objc2::rc::autoreleasepool(|_| drop(observer));
                tracing::info!(pid = owner.pid, "app view AX observer stopped");
                result
            };
            if let Err(error) = run() {
                tracing::info!(pid = owner.pid, %error, "app view AX observer failed");
            }
        })
    }

    fn spawn(
        work: impl FnOnce(mpsc::Receiver<()>, mpsc::SyncSender<()>) + Send + 'static,
    ) -> Result<Self> {
        let (changed, changes) = mpsc::sync_channel(1);
        let (refresh, requests) = mpsc::sync_channel(1);
        let worker = thread::Builder::new()
            .name("accessibility-app-windows".into())
            .spawn(move || work(requests, changed))
            .map_err(platform_error)?;
        Ok(Self {
            changes,
            refresh: Some(refresh),
            worker: Some(worker),
        })
    }

    /// Schedules a refresh of per-window registrations on the observer thread.
    pub fn sync(&self) {
        if let Some(refresh) = &self.refresh {
            let _ = refresh.try_send(());
        }
    }

    /// Waits for a window change or reports that the observer stopped.
    pub fn wait(&self, timeout: Duration) -> Result<bool> {
        match self.changes.recv_timeout(timeout) {
            Ok(()) => Ok(true),
            Err(mpsc::RecvTimeoutError::Timeout) => Ok(false),
            Err(mpsc::RecvTimeoutError::Disconnected) => Err(Error::WorkerStopped),
        }
    }
}

impl Drop for AppWindowObserver {
    fn drop(&mut self) {
        self.refresh.take();
        if let Some(worker) = self.worker.take() {
            let _ = worker.join();
        }
    }
}

fn run_observer(requests: &mpsc::Receiver<()>, mut sync: impl FnMut() -> Result<()>) -> Result<()> {
    // SAFETY: CoreFoundation exports the run loop mode as a process-lifetime constant.
    let mode = unsafe { kCFRunLoopDefaultMode };
    loop {
        let mut refresh = false;
        loop {
            match requests.try_recv() {
                Ok(()) => refresh = true,
                Err(mpsc::TryRecvError::Empty) => break,
                Err(mpsc::TryRecvError::Disconnected) => return Ok(()),
            }
        }
        if refresh {
            objc2::rc::autoreleasepool(|_| sync())?;
        }
        let result =
            objc2::rc::autoreleasepool(|_| CFRunLoop::run_in_mode(mode, OBSERVER_POLL, false));
        if matches!(
            result,
            CFRunLoopRunResult::Finished | CFRunLoopRunResult::Stopped
        ) {
            return Err(Error::WorkerStopped);
        }
    }
}

struct NativeObserver {
    // Drop the registrations before detaching the source and releasing the observer.
    windows: HashMap<u64, Notifications>,
    selection: Option<Notifications>,
    app: Notifications,
    _source: ObserverSource,
    observer: CFType,
    changes: Box<ObserverChanges>,
}

impl NativeObserver {
    fn new(
        owner: Process,
        changes: &mpsc::SyncSender<()>,
        caret: Option<Arc<AtomicBool>>,
    ) -> Result<Self> {
        if process(owner.pid)? != owner {
            return Err(Error::WindowNotFound);
        }
        let app = Element::application(owner.pid)?;
        let mut observer = ptr::null();
        // SAFETY: The output is writable and the callback matches AXObserverCallback.
        ax_result(unsafe { AXObserverCreate(owner.pid as i32, changed, &mut observer) })?;
        if observer.is_null() {
            return Err(Error::Unavailable("application window observer".into()));
        }
        // SAFETY: AXObserverCreate transferred one reference. The live observer owns its source.
        let observer = unsafe { CFType::wrap_under_create_rule(observer) };
        // SAFETY: The observer remains live while borrowing its source.
        let source = unsafe { AXObserverGetRunLoopSource(observer.as_CFTypeRef()) };
        if source.is_null() {
            return Err(Error::Unavailable(
                "application window observer source".into(),
            ));
        }
        // SAFETY: The source is nonnull and retained by the observer.
        let source =
            ObserverSource::attach(unsafe { CFRunLoopSource::wrap_under_get_rule(source) });
        let mut names = APPLICATION_NOTIFICATIONS.to_vec();
        if caret.is_some() {
            names.push("AXFocusedUIElementChanged");
        }
        let changes = Box::new(ObserverChanges {
            windows: changes.clone(),
            caret,
        });
        let app = Notifications::register(&observer, app, &names, &changes)?;
        if app.names.is_empty() {
            return Err(Error::Unsupported("application window notifications"));
        }
        let mut result = Self {
            _source: source,
            app,
            observer,
            windows: HashMap::new(),
            selection: None,
            changes,
        };
        result.sync_selection();
        Ok(result)
    }

    fn sync(&mut self) -> Result<()> {
        self.sync_selection();
        let elements = elements(&self.app.element)?;
        let mut previous = std::mem::take(&mut self.windows);
        for element in elements {
            let Some(id) = id(&element) else { continue };
            if let std::collections::hash_map::Entry::Vacant(entry) = self.windows.entry(id) {
                let notifications = match previous.remove(&id) {
                    Some(notifications) => notifications,
                    None => {
                        let registration = Notifications::register(
                            &self.observer,
                            element,
                            WINDOW_NOTIFICATIONS,
                            &self.changes,
                        )?;
                        tracing::trace!(
                            window_id = id,
                            moves = registration.names.contains(&CFString::new(WINDOW_MOVED)),
                            "app view window AX notifications registered"
                        );
                        registration
                    }
                };
                entry.insert(notifications);
            }
        }
        Ok(())
    }

    fn sync_selection(&mut self) {
        if self.changes.caret.is_none() {
            return;
        }
        let focused = caret::focused(&self.app.element);
        if let (Some(registration), Some(element)) = (&self.selection, &focused)
            && registration.element.0 == element.0
        {
            return;
        }
        if let Some(caret) = &self.changes.caret {
            caret.store(true, Ordering::Release);
        }
        self.selection = focused.and_then(|element| {
            Notifications::register(
                &self.observer,
                element,
                &["AXSelectedTextChanged"],
                &self.changes,
            )
            .ok()
            .filter(|registration| !registration.names.is_empty())
        });
    }
}

struct Notifications {
    observer: CFType,
    element: Element,
    names: Vec<CFString>,
}

impl Notifications {
    fn register(
        observer: &CFType,
        element: Element,
        names: &[&str],
        changes: &ObserverChanges,
    ) -> Result<Self> {
        element.set_messaging_timeout(OBSERVER_AX_TIMEOUT)?;
        let mut registration = Self {
            observer: observer.clone(),
            element,
            names: Vec::new(),
        };
        for name in names {
            let name = CFString::new(name);
            // SAFETY: Both AX objects and the name are live. The sender stays on the worker until
            // after the source and every registration have been released.
            let status = unsafe {
                AXObserverAddNotification(
                    observer.as_CFTypeRef(),
                    registration.element.raw(),
                    name.as_concrete_TypeRef(),
                    ptr::from_ref(changes).cast_mut().cast(),
                )
            };
            match status {
                0 | NOTIFICATION_ALREADY_REGISTERED => registration.names.push(name),
                NOTIFICATION_UNSUPPORTED => {}
                status => ax_result(status)?,
            }
        }
        Ok(registration)
    }
}

impl Drop for Notifications {
    fn drop(&mut self) {
        for name in &self.names {
            // SAFETY: Both AX objects and the registered name remain live during removal.
            let status = unsafe {
                AXObserverRemoveNotification(
                    self.observer.as_CFTypeRef(),
                    self.element.raw(),
                    name.as_concrete_TypeRef(),
                )
            };
            if status != 0 {
                tracing::debug!(status, "could not remove app view AX notification");
            }
        }
    }
}

struct ObserverSource {
    source: CFRunLoopSource,
    run_loop: CFRunLoop,
}

impl ObserverSource {
    fn attach(source: CFRunLoopSource) -> Self {
        let run_loop = CFRunLoop::get_current();
        // SAFETY: CoreFoundation exports the run loop mode as a process-lifetime constant.
        run_loop.add_source(&source, unsafe { kCFRunLoopDefaultMode });
        Self { source, run_loop }
    }
}

impl Drop for ObserverSource {
    fn drop(&mut self) {
        // SAFETY: The run loop and its source belong to this thread.
        self.run_loop
            .remove_source(&self.source, unsafe { kCFRunLoopDefaultMode });
    }
}

#[cfg(test)]
mod tests {
    use core_foundation::{
        base::kCFAllocatorDefault,
        runloop::{CFRunLoopSourceContext, CFRunLoopSourceCreate, CFRunLoopSourceSignal},
    };

    use super::*;

    #[test]
    fn native_buttons_are_enclosed_in_window_relative_points() {
        let frame = LogicalRect {
            x: -620.0,
            y: 124.0,
            width: 400.0,
            height: 300.0,
        };
        let button = |x, y| LogicalRect {
            x,
            y,
            width: 14.0,
            height: 14.0,
        };
        let buttons = [
            button(-612.0, 129.0),
            button(-590.0, 130.0),
            button(-568.0, 131.0),
        ];
        assert_eq!(
            button_regions(frame, buttons.into_iter()),
            Some(LogicalRect {
                x: 8.0,
                y: 5.0,
                width: 58.0,
                height: 16.0,
            })
        );
        assert_eq!(button_regions(frame, [button(0.0, 0.0)].into_iter()), None);
    }

    #[test]
    fn observer_services_and_removes_its_source_on_the_worker_thread() {
        struct Context {
            changes: ObserverChanges,
            performed: mpsc::Sender<thread::ThreadId>,
        }

        extern "C" fn perform(info: *const c_void) {
            // SAFETY: The worker keeps Context live until the source has been detached.
            let context = unsafe { &*info.cast::<Context>() };
            let _ = context.performed.send(thread::current().id());
            // SAFETY: The callback sees the live observer context. This test registers no caret.
            unsafe {
                changed(
                    ptr::null(),
                    ptr::null(),
                    ptr::null(),
                    ptr::from_ref(&context.changes).cast_mut().cast(),
                );
            }
        }

        let caller = thread::current().id();
        let (performed, callback) = mpsc::channel();
        let (removed, cleanup) = mpsc::channel();
        let observer = AppWindowObserver::spawn(move |requests, changes| {
            let context = Context {
                changes: ObserverChanges {
                    windows: changes,
                    caret: None,
                },
                performed,
            };
            let mut source_context = CFRunLoopSourceContext {
                version: 0,
                info: ptr::from_ref(&context).cast_mut().cast(),
                retain: None,
                release: None,
                copyDescription: None,
                equal: None,
                hash: None,
                schedule: None,
                cancel: None,
                perform,
            };
            // SAFETY: The context and its referent outlive the test source.
            let raw = unsafe { CFRunLoopSourceCreate(kCFAllocatorDefault, 0, &mut source_context) };
            assert!(!raw.is_null());
            // SAFETY: The create-rule reference is nonnull and owned by this worker.
            let source = unsafe { CFRunLoopSource::wrap_under_create_rule(raw) };
            let registered = ObserverSource::attach(source.clone());
            let run_loop = CFRunLoop::get_current();
            // SAFETY: The mode is a process-lifetime constant.
            let mode = unsafe { kCFRunLoopDefaultMode };
            assert!(run_loop.contains_source(&source, mode));
            run_observer(&requests, || {
                // SAFETY: The worker owns this still-registered source.
                unsafe { CFRunLoopSourceSignal(raw) };
                Ok(())
            })
            .unwrap();
            drop(registered);
            assert!(!run_loop.contains_source(&source, mode));
            removed.send(thread::current().id()).unwrap();
        })
        .unwrap();

        observer.sync();
        assert!(observer.wait(Duration::from_secs(5)).unwrap());
        let worker = callback.try_recv().unwrap();
        assert_ne!(worker, caller);
        drop(observer);
        assert_eq!(cleanup.try_recv().unwrap(), worker);
    }

    #[test]
    fn observer_reports_when_its_worker_stops() {
        let observer = AppWindowObserver::spawn(|_, _| {}).unwrap();
        assert!(matches!(
            observer.wait(Duration::from_secs(5)),
            Err(Error::WorkerStopped)
        ));
    }
}
