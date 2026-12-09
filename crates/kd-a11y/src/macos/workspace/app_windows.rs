use std::{collections::HashMap, rc::Rc};

use core_foundation::runloop::{
    CFRunLoop, CFRunLoopRunResult, CFRunLoopSource, CFRunLoopSourceRef, kCFRunLoopDefaultMode,
};

use super::*;

const APPLICATION_NOTIFICATIONS: &[&str] = &[
    "AXWindowCreated",
    "AXFocusedWindowChanged",
    "AXMainWindowChanged",
    "AXMenuOpened",
    "AXMenuClosed",
    "AXApplicationActivated",
    "AXApplicationDeactivated",
];
const WINDOW_NOTIFICATIONS: &[&str] = &[
    "AXTitleChanged",
    "AXMoved",
    "AXResized",
    "AXUIElementDestroyed",
    "AXSheetCreated",
    "AXWindowMiniaturized",
    "AXWindowDeminiaturized",
];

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

unsafe extern "C" fn changed(_: CFTypeRef, _: CFTypeRef, _: CFStringRef, _: *mut c_void) {
    // The run loop returns after servicing the observer source.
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
    /// Attached sheets whose Quartz window IDs can be resolved.
    pub sheets: Vec<u64>,
}

fn id(element: &Element) -> Option<u64> {
    let mut id = 0;
    // SAFETY: The element is live and the output is writable.
    (unsafe { window_id_lookup()?(element.raw(), &mut id) } == 0 && id != 0)
        .then_some(u64::from(id))
}

/// Whether native AX elements can be matched to window numbers.
pub fn app_window_identity_supported() -> bool {
    window_id_lookup().is_some()
}

fn elements(app: &Element) -> Result<Vec<Element>> {
    app.elements("AXWindows", app.count("AXWindows")?.min(256))
}

/// Activates an application and raises the requested window, or its main window.
pub fn activate_application(owner: Process, window_id: Option<WindowId>) -> Result<()> {
    const AX_TIMEOUT: f32 = 0.05;
    reject_own_window(owner.pid)?;
    let app = application(owner)?;
    if app.isHidden() {
        app.unhide();
    }
    let accessibility = (|| {
        let app = Element::application(owner.pid)?;
        app.set_messaging_timeout(AX_TIMEOUT)?;
        let value = CFBoolean::true_value();
        let frontmost = app.set("AXFrontmost", &value);
        let window = match window_id {
            Some(wanted) => elements(&app)?
                .into_iter()
                .find(|window| id(window) == Some(wanted.0))
                .ok_or(Error::WindowNotFound)?,
            None => app
                .attribute("AXMainWindow")
                .ok()
                .flatten()
                .or_else(|| app.attribute("AXFocusedWindow").ok().flatten())
                .and_then(Element::from_value)
                .or_else(|| app.elements("AXWindows", 1).ok()?.into_iter().next())
                .ok_or(Error::WindowNotFound)?,
        };
        window.set_messaging_timeout(AX_TIMEOUT)?;
        if window.boolean("AXMinimized") == Some(true) {
            window.set("AXMinimized", &CFBoolean::false_value())?;
        }
        let main = window.set("AXMain", &value);
        window.perform("AXRaise").and(main).and(frontmost)
    })();
    if let Err(error) = &accessibility {
        tracing::debug!(pid = owner.pid, ?window_id, %error, "accessibility activation incomplete");
    }

    let wait_for_foreground = |timeout| {
        let deadline = Instant::now() + timeout;
        loop {
            if NSWorkspace::sharedWorkspace()
                .frontmostApplication()
                .is_some_and(|current| current.processIdentifier() == app.processIdentifier())
            {
                return true;
            }
            let remaining = deadline.saturating_duration_since(Instant::now());
            if remaining.is_zero() {
                return false;
            }
            thread::sleep(remaining.min(Duration::from_millis(4)));
        }
    };
    if !wait_for_foreground(Duration::from_millis(150)) {
        app.activateWithOptions(NSApplicationActivationOptions::empty());
        if !wait_for_foreground(Duration::from_millis(80)) {
            return Err(accessibility
                .err()
                .unwrap_or_else(|| Error::Platform("application denied activation".into())));
        }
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
    for element in elements(&app)? {
        let Some(number) = id(&element) else { continue };
        let subrole = element.text("AXSubrole");
        let dialog = matches!(
            subrole.as_deref(),
            Some("AXDialog" | "AXSystemDialog" | "AXFloatingWindow")
        );
        if subrole.as_deref() != Some("AXStandardWindow") && !(dialogs && dialog) {
            continue;
        }
        let sheets = if dialogs {
            element
                .elements(
                    "AXChildren",
                    element.count("AXChildren").unwrap_or(0).min(128),
                )
                .unwrap_or_default()
                .iter()
                .filter(|child| child.text("AXRole").as_deref() == Some("AXSheet"))
                .filter_map(id)
                .filter(|&sheet| sheet != number)
                .collect()
        } else {
            Vec::new()
        };
        results.push(AppWindow {
            window: Window {
                id: WindowId(number),
                owner,
            },
            title: if dialogs {
                element.text("AXTitle").unwrap_or_default()
            } else {
                String::new()
            },
            dialog,
            focused: Some(number) == main,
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

/// Accessibility observer bound to the calling thread's run loop.
pub struct AppWindowObserver {
    observer: CFType,
    source: CFRunLoopSource,
    run_loop: CFRunLoop,
    app: Element,
    windows: HashMap<u64, Element>,
    // The observer and run loop source must be used and released on the same thread.
    _thread: std::marker::PhantomData<Rc<()>>,
}

impl AppWindowObserver {
    /// Registers application notifications with the calling thread's run loop.
    pub fn new(owner: Process) -> Result<Self> {
        let app = Element::application(owner.pid)?;
        let mut observer = ptr::null();
        // SAFETY: The output is writable and the callback matches AXObserverCallback.
        ax_result(unsafe { AXObserverCreate(owner.pid as i32, changed, &mut observer) })?;
        if observer.is_null() {
            return Err(Error::Unavailable("application window observer".into()));
        }
        // SAFETY: AXObserverCreate transferred one reference. Its source is retained here.
        let (observer, source) = unsafe {
            let observer = CFType::wrap_under_create_rule(observer);
            let source = CFRunLoopSource::wrap_under_get_rule(AXObserverGetRunLoopSource(
                observer.as_CFTypeRef(),
            ));
            (observer, source)
        };
        let run_loop = CFRunLoop::get_current();
        // SAFETY: CoreFoundation exports the run loop mode as a process-lifetime constant.
        run_loop.add_source(&source, unsafe { kCFRunLoopDefaultMode });
        let observer = Self {
            observer,
            source,
            run_loop,
            app,
            windows: HashMap::new(),
            _thread: std::marker::PhantomData,
        };
        observer.add(&observer.app, APPLICATION_NOTIFICATIONS);
        Ok(observer)
    }

    /// Registers per-window changes as windows enter or leave the Accessibility tree.
    pub fn sync(&mut self) {
        let Ok(elements) = elements(&self.app) else {
            return;
        };
        let mut previous = std::mem::take(&mut self.windows);
        for element in elements {
            let Some(id) = id(&element) else { continue };
            if previous.remove(&id).is_none() {
                self.add(&element, WINDOW_NOTIFICATIONS);
            }
            self.windows.insert(id, element);
        }
        for (_, element) in previous {
            for name in WINDOW_NOTIFICATIONS {
                let name = CFString::new(name);
                // SAFETY: Both AX objects and the notification string are live during removal.
                unsafe {
                    AXObserverRemoveNotification(
                        self.observer.as_CFTypeRef(),
                        element.raw(),
                        name.as_concrete_TypeRef(),
                    )
                };
            }
        }
    }

    fn add(&self, element: &Element, names: &[&str]) {
        for name in names {
            let name = CFString::new(name);
            // SAFETY: Both AX objects and the notification string are live during registration.
            unsafe {
                AXObserverAddNotification(
                    self.observer.as_CFTypeRef(),
                    element.raw(),
                    name.as_concrete_TypeRef(),
                    ptr::null_mut(),
                )
            };
        }
    }

    /// Waits up to the polling interval for a native window change.
    pub fn wait(&self, timeout: Duration) -> bool {
        // SAFETY: The current thread owns the observer source in this run loop mode.
        let result = CFRunLoop::run_in_mode(unsafe { kCFRunLoopDefaultMode }, timeout, true);
        if result == CFRunLoopRunResult::Finished {
            thread::sleep(timeout);
        }
        result == CFRunLoopRunResult::HandledSource
    }
}

impl Drop for AppWindowObserver {
    fn drop(&mut self) {
        // SAFETY: The run loop and its source belong to this thread.
        self.run_loop
            .remove_source(&self.source, unsafe { kCFRunLoopDefaultMode });
    }
}
