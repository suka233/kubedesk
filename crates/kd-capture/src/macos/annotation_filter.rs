use super::*;
use std::collections::BTreeMap;

static REGISTRY: Mutex<Registry> = Mutex::new(Registry {
    windows: BTreeMap::new(),
    streams: BTreeMap::new(),
    next_stream: 0,
});
static FILTER_UPDATES: Mutex<()> = Mutex::new(());

pub(super) struct Registry {
    windows: BTreeMap<u32, ExcludedWindow>,
    streams: BTreeMap<u64, RegisteredStream>,
    next_stream: u64,
}

struct RegisteredStream {
    display: Shared<SCDisplay>,
    stream: Shared<SCStream>,
    output: Shared<Output>,
    starting: Arc<Mutex<()>>,
}

struct ExcludedWindow {
    display: Option<u32>,
    window: Option<Shared<SCWindow>>,
    second_screen: bool,
}

impl ExcludedWindow {
    fn applies_to(&self, display: &SCDisplay) -> bool {
        // SAFETY: The display is retained capture metadata.
        self.display
            .is_none_or(|id| id == unsafe { display.displayID() })
    }
}

// SAFETY: SCWindow and SCDisplay are immutable capture metadata. SCStream's
// asynchronous filter updates may be submitted from a different queue than
// its sample handler. A lifecycle lock serializes startup, filter updates and
// shutdown for each stream. Output uses synchronized
// frame state and is already shared with ScreenCaptureKit's callback queues.
struct Shared<T: objc2::Message>(Retained<T>);
unsafe impl Send for Shared<SCWindow> {}
unsafe impl Send for Shared<SCDisplay> {}
unsafe impl Send for Shared<SCStream> {}
unsafe impl Send for Shared<Output> {}

pub(super) fn registry() -> std::sync::MutexGuard<'static, Registry> {
    REGISTRY
        .lock()
        .expect("capture exclusion registry poisoned")
}

pub(super) fn is_excluded(id: u64) -> bool {
    u32::try_from(id).is_ok_and(|id| registry().windows.contains_key(&id))
}

impl Registry {
    pub(super) fn has_overlay(&self, display: u32) -> bool {
        self.windows
            .values()
            .any(|window| window.display.is_none_or(|id| id == display))
    }

    pub fn filter(&self, display: &SCDisplay) -> Retained<SCContentFilter> {
        display_filter(display, self.exclusions(display))
    }

    pub(super) fn application_filter(
        &self,
        display: &SCDisplay,
        app: Retained<SCRunningApplication>,
        pid: u32,
        windows: &NSArray<SCWindow>,
        excluded: &[u64],
    ) -> Retained<SCContentFilter> {
        // SAFETY: The display, application and windows are retained snapshot objects.
        unsafe {
            let exceptions = windows
                .iter()
                .filter(|window| {
                    (excluded.contains(&u64::from(window.windowID()))
                        || self
                            .windows
                            .get(&window.windowID())
                            .is_some_and(|window| window.applies_to(display)))
                        && is_application_exception(
                            pid,
                            window.owningApplication().as_deref().map(application_pid),
                        )
                })
                .collect::<Vec<_>>();
            let filter = SCContentFilter::initWithDisplay_includingApplications_exceptingWindows(
                SCContentFilter::alloc(),
                display,
                &NSArray::from_retained_slice(&[app]),
                &NSArray::from_retained_slice(&exceptions),
            );
            if objc2::available!(macos = 14.2) {
                filter.setIncludeMenuBar(false);
            }
            filter
        }
    }

    pub(super) fn exclusions<'a>(
        &'a self,
        display: &'a SCDisplay,
    ) -> impl Iterator<Item = &'a Retained<SCWindow>> {
        self.windows
            .values()
            .filter(|window| window.applies_to(display))
            .filter_map(|window| window.window.as_ref().map(|window| &window.0))
    }

    pub fn add(
        &mut self,
        display: Retained<SCDisplay>,
        stream: Retained<SCStream>,
        output: Retained<Output>,
        starting: Arc<Mutex<()>>,
    ) -> DisplayStream {
        self.next_stream += 1;
        self.streams.insert(
            self.next_stream,
            RegisteredStream {
                display: Shared(display),
                stream: Shared(stream),
                output: Shared(output),
                starting: starting.clone(),
            },
        );
        DisplayStream(self.next_stream, starting)
    }
}

fn is_application_exception(pid: u32, window_owner: Option<u32>) -> bool {
    // Exceptions toggle inclusion. A window owned by any other app would be added.
    window_owner == Some(pid)
}

fn display_filter<'a>(
    display: &SCDisplay,
    windows: impl Iterator<Item = &'a Retained<SCWindow>>,
) -> Retained<SCContentFilter> {
    let windows = windows.cloned().collect::<Vec<_>>();
    // SAFETY: All arguments are retained ScreenCaptureKit snapshot objects.
    unsafe {
        SCContentFilter::initWithDisplay_excludingWindows(
            SCContentFilter::alloc(),
            display,
            &NSArray::from_retained_slice(&windows),
        )
    }
}

pub(super) struct DisplayStream(u64, Arc<Mutex<()>>);

impl DisplayStream {
    pub(super) fn lock(&self) -> std::sync::MutexGuard<'_, ()> {
        self.1.lock().expect("display capture lifecycle")
    }
}

impl Drop for DisplayStream {
    fn drop(&mut self) {
        registry().streams.remove(&self.0);
    }
}

pub(super) fn stop_captures_for_virtual_display(id: u32) {
    let streams: Vec<_> = {
        let mut registry = registry();
        virtual_display::mark_releasing(id);
        let ids: Vec<_> = registry
            .streams
            .iter()
            .filter_map(|(&key, stream)| {
                // SAFETY: The display is retained capture metadata.
                (unsafe { stream.display.0.displayID() } == id).then_some(key)
            })
            .collect();
        ids.into_iter()
            .filter_map(|key| registry.streams.remove(&key))
            .collect()
    };
    for stream in streams {
        let _lifecycle = stream.starting.lock().expect("display capture lifecycle");
        if let Err(error) = stop_stream(&stream.stream.0, &stream.output.0) {
            tracing::warn!(display_id = id, %error, "could not stop capture before virtual display release");
        }
    }
}

/// Keeps an AppKit window excluded from this process's display capture streams.
/// Order the window out before dropping this guard.
pub struct AnnotationWindow(u32);

impl Drop for AnnotationWindow {
    fn drop(&mut self) {
        registry().windows.remove(&self.0);
    }
}

/// Registers an AppKit window before ordering it on screen.
pub fn reserve_annotation_window(id: u32) -> AnnotationWindow {
    reserve_window(id, None, false)
}

/// Registers an AppKit overlay contained within one Quartz display before ordering it on screen.
pub fn reserve_display_overlay(id: u32, display: u32) -> AnnotationWindow {
    reserve_window(id, Some(display), false)
}

/// Reserves a second-screen playback window before displaying its first frame.
pub fn reserve_second_screen_window(id: u32) -> AnnotationWindow {
    reserve_window(id, None, true)
}

/// Whether window matching must leave this local playback window on its physical display.
pub fn is_second_screen_window(id: u64) -> bool {
    u32::try_from(id).is_ok_and(|id| {
        registry()
            .windows
            .get(&id)
            .is_some_and(|window| window.second_screen)
    })
}

fn reserve_window(id: u32, display: Option<u32>, second_screen: bool) -> AnnotationWindow {
    registry().windows.insert(
        id,
        ExcludedWindow {
            display,
            window: None,
            second_screen,
        },
    );
    AnnotationWindow(id)
}

impl AnnotationWindow {
    /// Excludes the transparent window from all live display streams before it can draw.
    pub fn exclude(&self) -> Result<()> {
        let mut window = None;
        // AppKit can order the new surface before WindowServer lists it in a snapshot.
        for attempt in 0..4 {
            if attempt != 0 {
                std::thread::sleep(Duration::from_millis(40));
            }
            let content = shareable_content()?;
            // SAFETY: The retained snapshot supplies live window records.
            window = unsafe { content.windows() }
                .into_iter()
                .find(|window| unsafe { window.windowID() } == self.0);
            if window.is_some() {
                break;
            }
        }
        let window = window.ok_or_else(|| {
            CaptureError::Platform("overlay window absent from capture inventory".into())
        })?;
        let _updates = FILTER_UPDATES.lock().expect("capture filter updates");
        let streams = {
            let mut registry = registry();
            // A stream that starts during the updates already gets the new exclusion.
            let reserved = registry.windows.get_mut(&self.0).expect("reserved window");
            reserved.window = Some(Shared(window));
            let reserved = &registry.windows[&self.0];
            registry
                .streams
                .iter()
                .filter(|(_, stream)| reserved.applies_to(&stream.display.0))
                .map(|(&id, stream)| {
                    (
                        id,
                        stream.stream.0.clone(),
                        registry.filter(&stream.display.0),
                        stream.starting.clone(),
                    )
                })
                .collect::<Vec<_>>()
        };
        for (id, stream, filter, starting) in streams {
            // Starting streams join the registry before waiting for the native callback.
            // Wait to update them here, on the exclusion worker and outside the registry.
            let _started = starting.lock().expect("display capture startup");
            if !registry().streams.contains_key(&id) {
                continue;
            }
            if let Err(error) = update_filter(&stream, &filter)
                && registry().streams.contains_key(&id)
            {
                return Err(error);
            }
        }
        Ok(())
    }
}

fn update_filter(stream: &SCStream, filter: &SCContentFilter) -> Result<()> {
    let (sender, receiver) = mpsc::sync_channel(1);
    let callback = RcBlock::new(move |error: *mut NSError| {
        // SAFETY: The framework provides a live error for the callback, or null.
        let error =
            unsafe { error.as_ref() }.map(|error| CaptureError::Platform(error.to_string()));
        let _ = sender.send(error.map_or(Ok(()), Err));
    });
    // SAFETY: The stream and filter are retained and ScreenCaptureKit copies the block.
    unsafe {
        stream.updateContentFilter_completionHandler(filter, Some(&callback));
    }
    receiver
        .recv_timeout(CALLBACK_TIMEOUT)
        .map_err(|_| CaptureError::Timeout("excluding overlay from capture"))?
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_reserved_window_is_unavailable_to_direct_capture_before_it_is_visible() {
        let id = u32::MAX;
        assert!(!is_excluded(u64::from(id)));
        let reservation = reserve_annotation_window(id);
        assert!(is_excluded(u64::from(id)));
        assert!(registry().windows[&id].window.is_none());
        drop(reservation);
        assert!(!is_excluded(u64::from(id)));
    }

    #[test]
    fn a_second_screen_window_is_excluded_and_pinned_until_released() {
        let id = u32::MAX - 1;
        let reservation = reserve_second_screen_window(id);
        assert!(is_excluded(u64::from(id)));
        assert!(is_second_screen_window(u64::from(id)));
        drop(reservation);
        assert!(!is_second_screen_window(u64::from(id)));
        assert!(!is_excluded(u64::from(id)));
    }

    #[test]
    fn application_filter_only_excepts_annotations_that_are_already_included() {
        assert!(is_application_exception(10, Some(10)));
        assert!(!is_application_exception(10, Some(20)));
        assert!(!is_application_exception(10, None));
    }
}
