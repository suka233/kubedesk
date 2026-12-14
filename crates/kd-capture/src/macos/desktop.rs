use std::{sync::atomic::AtomicUsize, thread};

use objc2_app_kit::{NSApplicationActivationOptions, NSRunningApplication};
use objc2_core_foundation::{CFArray, CFBoolean};
use tokio::sync::Semaphore;

use super::*;

pub(super) const NATIVE_QUEUE_DEPTH: usize = 5;

pub(super) struct NativeDesktop {
    display: u32,
    configuration: Mutex<DesktopConfiguration>,
    updates: Arc<AtomicUsize>,
    slots: Arc<Semaphore>,
}

struct DesktopConfiguration {
    size: (usize, usize),
    options: CaptureOptions,
    native: bool,
}

impl NativeDesktop {
    pub(super) fn new(display: u32, size: (u32, u32), options: CaptureOptions) -> Self {
        Self {
            display,
            configuration: Mutex::new(DesktopConfiguration {
                size: (size.0 as usize, size.1 as usize),
                options,
                native: false,
            }),
            updates: Arc::new(AtomicUsize::new(0)),
            // Keep two surfaces available to ScreenCaptureKit even if consumers
            // cache distinct frames or the encoder is slower than capture.
            slots: Arc::new(Semaphore::new(NATIVE_QUEUE_DEPTH - 2)),
        }
    }

    pub(super) fn leases(&self, stream: &SCStream, demand: FrameDemand) -> Option<&Arc<Semaphore>> {
        let native =
            demand.accepts_native && !annotation_filter::registry().has_overlay(self.display);
        let mut configuration = self.configuration.lock().expect("desktop configuration");
        if native != configuration.native && self.updates.load(Ordering::Acquire) == 0 {
            configuration.native = native;
            self.update(stream, &configuration);
        }
        native.then_some(&self.slots)
    }

    pub(super) fn resize(&self, stream: &SCStream, size: (u32, u32), options: CaptureOptions) {
        let mut configuration = self.configuration.lock().expect("desktop configuration");
        configuration.size = (size.0 as usize, size.1 as usize);
        configuration.options = options;
        self.update(stream, &configuration);
    }

    fn update(&self, stream: &SCStream, settings: &DesktopConfiguration) {
        let mut options = settings.options;
        options.target_fps = options.target_fps.min(120);
        if settings.native {
            options.preferred_format = PixelFormat::Nv12;
        }
        let config = stream_configuration(settings.size.0, settings.size.1, options);
        // SAFETY: Keep the same pool size on a CPU transition while old frames are leased.
        unsafe { config.setQueueDepth(NATIVE_QUEUE_DEPTH as isize) };
        if settings.native {
            // SAFETY: 420v output uses the BT.709 space and matrix for an SDR stream.
            unsafe { config.setColorSpaceName(kCGColorSpaceITUR_709) };
        }
        self.updates.fetch_add(1, Ordering::AcqRel);
        let updates = self.updates.clone();
        let native = settings.native;
        let callback = RcBlock::new(move |error: *mut NSError| {
            // SAFETY: ScreenCaptureKit owns the error for this callback, or passes null.
            if let Some(error) = unsafe { error.as_ref() } {
                tracing::warn!(%error, native, "could not change desktop capture configuration");
            }
            updates.fetch_sub(1, Ordering::AcqRel);
        });
        // SAFETY: ScreenCaptureKit retains the configuration and copies the block.
        unsafe { stream.updateConfiguration_completionHandler(&config, Some(&callback)) }
    }
}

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

/// Reads a single visible desktop window by ID and owner.
pub fn visible_window(target: WindowTarget) -> Result<Option<DesktopWindow>> {
    let id = CGWindowID::try_from(target.id).map_err(|_| CaptureError::WindowNotFound)?;
    let windows = relative_window_list(CGWindowListOption::OptionIncludingWindow, id)?;
    Ok(read_windows(windows, false, Some(target.owner_pid))
        .into_iter()
        .find(|window| window.id == target.id && window.visible))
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
