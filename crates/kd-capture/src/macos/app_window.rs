use super::*;
use crate::popup_trace;
use objc2_core_foundation::{CFArray, CFBoolean};
use std::{sync::atomic::AtomicBool, thread};

const UPDATE_WAIT: Duration = Duration::from_millis(1500);
const START_CONTENT_WAIT: Duration = Duration::from_secs(3);
const UPDATE_CONTENT_WAIT: Duration = Duration::from_secs(2);
const RETRY_WAIT: Duration = Duration::from_millis(100);
const STOP_CHECK: Duration = Duration::from_millis(25);

unsafe extern "C" {
    fn mach_absolute_time() -> u64;
}

fn display_clock() -> u64 {
    // SAFETY: This reads the system clock used by SCStreamFrameInfoDisplayTime.
    unsafe { mach_absolute_time() }
}

#[derive(Clone)]
struct Update {
    region: Arc<AppWindowCapture>,
    observed: Instant,
    generation: u64,
}

struct Applied {
    update: Update,
    after: u64,
}

#[derive(Default)]
pub(super) struct Regions {
    pending: Option<Update>,
    requested: u64,
    applied: Option<Applied>,
    ambiguous_crop: bool,
    traced_popup: bool,
}

impl Regions {
    fn request(&mut self, region: AppWindowCapture) {
        self.requested += 1;
        self.pending = Some(Update {
            region: Arc::new(region),
            observed: Instant::now(),
            generation: self.requested,
        });
    }

    fn begin_crop(&mut self, region: &AppWindowCapture) {
        // A moved crop of the same size is indistinguishable until its callback.
        self.ambiguous_crop = self
            .applied
            .as_ref()
            .is_some_and(|applied| applied.update.region.pixels == region.pixels);
    }

    fn confirm(&mut self, update: &Update, after: Option<u64>) {
        let previous = self.applied.as_ref().map_or(0, |applied| applied.after);
        self.applied = Some(Applied {
            update: update.clone(),
            after: after.unwrap_or(previous),
        });
    }

    fn for_sample(&self, display_time: u64) -> Option<&Update> {
        let applied = self.applied.as_ref()?;
        // ScreenCaptureKit can deliver queued samples after the configuration callback.
        (!self.ambiguous_crop && display_time > applied.after).then_some(&applied.update)
    }
}

pub(super) struct Worker {
    wake: Option<mpsc::SyncSender<()>>,
    regions: Arc<Mutex<Regions>>,
    stopping: Arc<AtomicBool>,
    thread: Option<thread::JoinHandle<Result<()>>>,
}

impl Worker {
    pub(super) fn start(
        region: AppWindowCapture,
        options: CaptureOptions,
    ) -> Result<(Self, FrameReceiver)> {
        let (sender, frames) = frame_channel();
        let (wake, updates) = mpsc::sync_channel(1);
        let regions = Arc::new(Mutex::new(Regions::default()));
        let shared = regions.clone();
        let stopping = Arc::new(AtomicBool::new(false));
        let stopped = stopping.clone();
        let thread = thread::Builder::new()
            .name("capture.app-window".into())
            .spawn(move || {
                let mut capturer = MacCapturer::default();
                let initial = Update {
                    region: Arc::new(region),
                    observed: Instant::now(),
                    generation: 0,
                };
                let started = with_platform_context(|| {
                    capturer.start_window_region(
                        &initial,
                        options,
                        sender,
                        shared.clone(),
                        &stopped,
                    )
                });
                if let Err(error) = started {
                    let window_id = initial.region.windows.first().map(|window| window.id);
                    tracing::warn!(?window_id, %error, "could not start app view window capture");
                    return Ok(());
                }
                let mut update = None;
                loop {
                    let signal = if update.is_some() {
                        updates.recv_timeout(RETRY_WAIT)
                    } else {
                        updates
                            .recv()
                            .map_err(|_| mpsc::RecvTimeoutError::Disconnected)
                    };
                    if signal == Err(mpsc::RecvTimeoutError::Disconnected) {
                        break;
                    }
                    if let Some(next) = shared
                        .lock()
                        .expect("window capture regions")
                        .pending
                        .take()
                    {
                        update = Some(next);
                    }
                    if let Some(next) = update.take()
                        && let Err(error) = with_platform_context(|| {
                            capturer.update_window_region(&next, &shared, &stopped)
                        })
                    {
                        if stopped.load(Ordering::Acquire)
                            || capturer
                                .session
                                .as_ref()
                                .is_none_or(|session| !session.output.is_open())
                        {
                            break;
                        }
                        let window_id = next.region.windows.first().map(|window| window.id);
                        tracing::debug!(%error, ?window_id,
                            "retrying app view window capture update");
                        update = Some(next);
                    }
                }
                with_platform_context(|| capturer.stop())
            })
            .map_err(|error| CaptureError::Platform(error.to_string()))?;
        let worker = Self {
            wake: Some(wake),
            regions,
            stopping,
            thread: Some(thread),
        };
        Ok((worker, frames))
    }

    pub(super) fn update(&self, region: AppWindowCapture) -> Result<()> {
        self.regions
            .lock()
            .expect("window capture regions")
            .request(region);
        match self.wake.as_ref().expect("active worker").try_send(()) {
            Ok(()) | Err(mpsc::TrySendError::Full(())) => Ok(()),
            Err(mpsc::TrySendError::Disconnected(())) => Err(CaptureError::WindowNotFound),
        }
    }

    fn finish(&mut self) -> Result<()> {
        self.stopping.store(true, Ordering::Release);
        self.wake.take();
        self.thread.take().map_or(Ok(()), |thread| {
            thread
                .join()
                .map_err(|_| CaptureError::Platform("window capture worker failed".into()))?
        })
    }

    pub(super) fn stop(mut self) -> Result<()> {
        self.finish()
    }
}

impl Drop for Worker {
    fn drop(&mut self) {
        if let Err(error) = self.finish() {
            tracing::debug!(%error, "app view window capture worker did not stop cleanly");
        }
    }
}

pub(super) struct Capture {
    region: AppWindowCapture,
    options: CaptureOptions,
}

fn same_crop(a: &AppWindowCapture, b: &AppWindowCapture) -> bool {
    a.origin == b.origin && a.size == b.size && a.pixels == b.pixels
}

fn aligned(
    region: &AppWindowCapture,
    pixels: (u32, u32),
    live: impl FnOnce(&AppWindowCapture) -> Option<AppWindowCapture>,
) -> bool {
    pixels == region.pixels && live(region).is_some_and(|live| same_crop(region, &live))
}

fn live_crop(region: &AppWindowCapture) -> Option<AppWindowCapture> {
    let stage = CGDisplayBounds(region.display);
    let mode = virtual_display::owned_mode(region.display, stage)?.ok()?;
    let mut ids: Vec<_> = region
        .windows
        .iter()
        .map(|window| window.id as usize as *const std::ffi::c_void)
        .collect();
    // SAFETY: Quartz takes CGWindowIDs stored as pointer-sized values, with no CF callbacks.
    // The returned array contains dictionaries for the requested windows.
    let descriptions: CFRetained<CFArray<CFDictionary<CFString, CFType>>> = unsafe {
        let ids = CFArray::new(None, ids.as_mut_ptr(), ids.len() as isize, std::ptr::null())?;
        CGWindowListCreateDescriptionFromArray(Some(&ids))?
            .cast_unchecked()
            .into()
    };
    let windows: Vec<_> = descriptions
        .iter()
        .filter_map(|window| {
            let number = |key| window.get(key)?.downcast::<CFNumber>().ok()?.as_i64();
            // SAFETY: These dictionary keys are process-lifetime Quartz constants.
            let (target, bounds) = unsafe {
                if !window
                    .get(kCGWindowIsOnscreen)?
                    .downcast::<CFBoolean>()
                    .ok()?
                    .value()
                {
                    return None;
                }
                let target = WindowTarget {
                    id: u64::try_from(number(kCGWindowNumber)?).ok()?,
                    owner_pid: u32::try_from(number(kCGWindowOwnerPID)?).ok()?,
                };
                let dictionary = window
                    .get(kCGWindowBounds)?
                    .downcast::<CFDictionary>()
                    .ok()?;
                let mut bounds = CGRect::default();
                if !CGRectMakeWithDictionaryRepresentation(Some(&dictionary), &mut bounds) {
                    return None;
                }
                (target, bounds)
            };
            region.windows.contains(&target).then_some((
                target,
                LogicalPoint {
                    x: bounds.origin.x - stage.origin.x,
                    y: bounds.origin.y - stage.origin.y,
                },
                (bounds.size.width, bounds.size.height),
            ))
        })
        .collect();
    if windows.len() != region.windows.len() {
        return None;
    }
    AppWindowCapture::crop(
        region.display,
        mode.pixels,
        f64::from(mode.scale()),
        windows,
    )
}

fn display_time(sample: &CMSampleBuffer) -> Option<u64> {
    // SAFETY: ScreenCaptureKit exports this key and stores the timestamp as an NSNumber.
    attachments(sample)?
        .objectForKey(unsafe { SCStreamFrameInfoDisplayTime })?
        .downcast_ref::<NSNumber>()
        .map(NSNumber::unsignedLongLongValue)
}

pub(super) fn publish_frame(output: &Output, regions: &Mutex<Regions>, sample: &CMSampleBuffer) {
    let Some(display_time) = display_time(sample) else {
        return;
    };
    tracing::trace!(display_time, status = ?attachments(sample).as_deref().and_then(frame_status),
        "received app view window sample");
    let (update, trace_popup) = {
        let regions = regions.lock().expect("window capture regions");
        let Some(update) = regions.for_sample(display_time).cloned() else {
            return;
        };
        (update, !regions.traced_popup && popup_trace::enabled())
    };
    let mut frame = match copy_frame(sample, output.ivars().format) {
        Ok(Some(frame)) => frame,
        Ok(None) => return,
        Err(error) => {
            tracing::error!(%error, "screen frame processing failed");
            output.close();
            return;
        }
    };
    if trace_popup && popup_trace::in_capture(&frame) {
        regions.lock().expect("window capture regions").traced_popup = true;
        tracing::info!(
            window_id = update.region.windows[0].id,
            sample_us = popup_trace::uptime_us(frame.timestamp),
            "app view popup capture sample"
        );
    }
    // Geometry can change before the AX notification or the next inventory poll.
    if !aligned(&update.region, (frame.width, frame.height), live_crop) {
        tracing::trace!(
            window_id = update.region.windows[0].id,
            generation = update.generation,
            "dropped misaligned app view frame"
        );
        return;
    }
    let regions = regions.lock().expect("window capture regions");
    if regions
        .for_sample(display_time)
        .is_some_and(|current| current.generation == update.generation)
    {
        // An intervening sample may have been discarded. Its damage can't be used as our baseline.
        frame.dirty_rects = None;
        tracing::trace!(
            window_id = update.region.windows[0].id,
            display_time,
            "published app view window sample"
        );
        output.publish(frame);
    }
}

fn filter(region: &AppWindowCapture, timeout: Duration) -> Result<Retained<SCContentFilter>> {
    let start = Instant::now();
    let (content, requested) = shareable_content::get(timeout, None)?;
    let result = filter_from_content(&content, region);
    // Quartz can report the window before the most recent ScreenCaptureKit
    // snapshot contains it. Allow a newer enumeration within the same budget.
    if matches!(
        result,
        Err(CaptureError::WindowNotFound | CaptureError::DisplayNotFound(_))
    ) && let Some(remaining) = timeout.checked_sub(start.elapsed())
    {
        let (content, _) = shareable_content::get(remaining, Some(requested))?;
        return filter_from_content(&content, region);
    }
    result
}

fn filter_from_content(
    content: &SCShareableContent,
    region: &AppWindowCapture,
) -> Result<Retained<SCContentFilter>> {
    // SAFETY: The display and windows are retained ScreenCaptureKit objects.
    unsafe {
        let display = content
            .displays()
            .into_iter()
            .find(|d| d.displayID() == region.display)
            .ok_or_else(|| CaptureError::DisplayNotFound(region.display.to_string()))?;
        let root = region.windows[0];
        let windows = content.windows();
        if annotation_filter::is_excluded(root.id)
            || !windows.iter().any(|window| matches_window(&window, root))
            || region.excluded_windows.iter().any(|&id| {
                !windows
                    .iter()
                    .any(|window| matches_window(&window, WindowTarget { id, ..root }))
            })
        {
            return Err(CaptureError::WindowNotFound);
        }
        let app = content
            .applications()
            .into_iter()
            .find(|app| application_pid(app) == root.owner_pid)
            .ok_or(CaptureError::WindowNotFound)?;
        Ok(annotation_filter::registry().application_filter(
            &display,
            app,
            root.owner_pid,
            &windows,
            &region.excluded_windows,
        ))
    }
}

fn configuration(
    region: &AppWindowCapture,
    options: CaptureOptions,
) -> Retained<SCStreamConfiguration> {
    let config = stream_configuration(region.pixels.0 as usize, region.pixels.1 as usize, options);
    // SAFETY: The source rectangle is bounded by the virtual display in logical points.
    unsafe {
        config.setSourceRect(CGRect::new(
            CGPoint::new(region.origin.x, region.origin.y),
            CGSize::new(region.size.0, region.size.1),
        ));
        if objc2::available!(macos = 14.0) {
            config.setIgnoreShadowsDisplay(true);
            config.setCaptureResolution(SCCaptureResolutionType::Best);
        }
    }
    config
}

fn await_update(
    receiver: mpsc::Receiver<Result<u64>>,
    warn_after: Duration,
    is_open: impl Fn() -> bool,
    on_slow: impl FnOnce(),
) -> Result<u64> {
    let start = Instant::now();
    let mut on_slow = Some(on_slow);
    while is_open() {
        match receiver.recv_timeout(STOP_CHECK) {
            Ok(result) => return result,
            Err(mpsc::RecvTimeoutError::Disconnected) => {
                return Err(CaptureError::Platform(
                    "app view update callback was released".into(),
                ));
            }
            Err(mpsc::RecvTimeoutError::Timeout) => {
                if start.elapsed() >= warn_after
                    && let Some(on_slow) = on_slow.take()
                {
                    on_slow();
                }
            }
        }
    }
    Err(CaptureError::WindowNotFound)
}

fn update(
    window_id: u64,
    operation: &'static str,
    is_open: impl Fn() -> bool,
    submit: impl FnOnce(&block2::Block<dyn Fn(*mut NSError)>),
) -> Result<u64> {
    let (sender, receiver) = mpsc::sync_channel(1);
    let callback = RcBlock::new(move |error: *mut NSError| {
        // SAFETY: The framework owns the error for the duration of the callback.
        let error =
            unsafe { error.as_ref() }.map(|error| CaptureError::Platform(error.to_string()));
        let _ = sender.send(error.map_or_else(|| Ok(display_clock()), Err));
    });
    submit(&callback);
    // The framework may still apply a slow operation. Wait on this worker to
    // serialize updates while the stream keeps delivering samples.
    await_update(receiver, UPDATE_WAIT, is_open, || {
        tracing::warn!(
            window_id,
            operation,
            "app view window capture update still pending"
        );
    })
}

impl MacCapturer {
    fn start_window_region(
        &mut self,
        initial: &Update,
        options: CaptureOptions,
        sender: FrameSender,
        regions: Arc<Mutex<Regions>>,
        stopping: &AtomicBool,
    ) -> Result<()> {
        let region = &initial.region;
        options.validate()?;
        if permission_status() != PermissionStatus::Granted {
            return Err(CaptureError::PermissionDenied);
        }
        if region.windows.is_empty() || !virtual_display::is_app_view_display(region.display) {
            return Err(CaptureError::WindowNotFound);
        }
        // A busy WindowServer can take far longer than one wait to list the windows. Giving up
        // would leave the remote window blank for good, so keep waiting until the app ends.
        let started = Instant::now();
        let filter = loop {
            match filter(region, START_CONTENT_WAIT) {
                Err(CaptureError::Timeout(_)) if !stopping.load(Ordering::Acquire) => {
                    tracing::debug!(
                        waited_ms = started.elapsed().as_millis() as u64,
                        "still waiting for app view window capture content"
                    );
                }
                result => break result?,
            }
        };
        let waited = started.elapsed();
        if waited > START_CONTENT_WAIT {
            tracing::info!(
                waited_ms = waited.as_millis() as u64,
                "app view window capture content arrived late"
            );
        }
        let config = configuration(region, options);
        // No frames can use an older configuration on this new stream.
        regions
            .lock()
            .expect("window capture regions")
            .confirm(initial, Some(display_clock()));
        self.start_stream(
            &filter,
            &config,
            Output::new(sender, options.preferred_format, None, Some(regions)),
        )?;
        self.session.as_mut().expect("started capture").app_window = Some(Capture {
            region: region.as_ref().clone(),
            options,
        });
        Ok(())
    }

    fn update_window_region(
        &mut self,
        next: &Update,
        regions: &Mutex<Regions>,
        stopping: &AtomicBool,
    ) -> Result<()> {
        let region = &next.region;
        let observed = next.observed;
        let session = self.session.as_mut().ok_or(CaptureError::WindowNotFound)?;
        let capture = session
            .app_window
            .as_mut()
            .ok_or(CaptureError::WindowNotFound)?;
        if capture.region.display != region.display
            || capture.region.windows.first() != region.windows.first()
        {
            return Err(CaptureError::WindowNotFound);
        }
        let window_id = region.windows[0].id;
        let is_open = || !stopping.load(Ordering::Acquire) && session.output.is_open();
        if !same_crop(&capture.region, region) {
            let config = configuration(region, capture.options);
            regions
                .lock()
                .expect("window capture regions")
                .begin_crop(region);
            // SAFETY: ScreenCaptureKit copies the completion block and retains the configuration.
            let completed = update(window_id, "configuration", is_open, |callback| unsafe {
                session
                    .stream
                    .updateConfiguration_completionHandler(&config, Some(callback))
            });
            let mut regions = regions.lock().expect("window capture regions");
            regions.ambiguous_crop = false;
            let completed = completed?;
            regions.confirm(next, Some(completed));
            drop(regions);
            capture.region.origin = region.origin;
            capture.region.size = region.size;
            capture.region.pixels = region.pixels;
            tracing::debug!(
                window_id,
                generation = next.generation,
                origin = ?region.origin,
                size = ?region.size,
                elapsed_ms = observed.elapsed().as_secs_f64() * 1000.0,
                "app view window capture crop applied"
            );
        } else {
            regions
                .lock()
                .expect("window capture regions")
                .confirm(next, None);
        }
        capture.region.windows.clone_from(&region.windows);
        if !filter_changed(&capture.region, region) {
            return Ok(());
        }

        // Popup windows are already included by the process filter. Only a
        // change to the other top-level windows requires a new exception list.
        let filter = filter(region, UPDATE_CONTENT_WAIT)?;
        // SAFETY: ScreenCaptureKit copies the completion block and retains the filter.
        update(window_id, "filter", is_open, |callback| unsafe {
            session
                .stream
                .updateContentFilter_completionHandler(&filter, Some(callback))
        })?;
        capture
            .region
            .excluded_windows
            .clone_from(&region.excluded_windows);
        Ok(())
    }
}

fn filter_changed(before: &AppWindowCapture, after: &AppWindowCapture) -> bool {
    before.excluded_windows != after.excluded_windows
}

#[cfg(test)]
mod tests {
    use super::*;

    fn region_at(x: f64, y: f64) -> AppWindowCapture {
        AppWindowCapture::crop(
            7,
            (1280, 800),
            1.0,
            [(
                WindowTarget {
                    id: 41,
                    owner_pid: 85,
                },
                LogicalPoint { x, y },
                (440.0, 260.0),
            )],
        )
        .unwrap()
    }

    #[test]
    fn same_size_moves_reject_ambiguous_and_queued_samples() {
        let mut regions = Regions::default();
        let original = region_at(0.0, 30.0);
        regions.request(original.clone());
        let first = regions.pending.take().unwrap();
        regions.confirm(&first, Some(10));
        assert!(regions.for_sample(11).is_some());

        regions.request(region_at(70.0, 92.0));
        let moved = regions.pending.take().unwrap();
        assert!(regions.for_sample(12).is_some());
        regions.begin_crop(&moved.region);
        assert!(regions.for_sample(12).is_none());
        regions.request(original);
        let restored = regions.pending.take().unwrap();
        regions.ambiguous_crop = false;
        regions.confirm(&moved, Some(20));
        assert!(regions.for_sample(20).is_none());
        assert!(!aligned(
            &regions.for_sample(21).unwrap().region,
            moved.region.pixels,
            |_| Some(restored.region.as_ref().clone())
        ));

        regions.confirm(&restored, Some(30));
        assert!(regions.for_sample(29).is_none());
        assert!(regions.for_sample(30).is_none());
        assert_eq!(
            regions.for_sample(31).unwrap().generation,
            restored.generation
        );
    }

    #[test]
    fn late_update_keeps_the_existing_samples_and_can_still_complete() {
        let mut regions = Regions::default();
        let original = region_at(10.0, 30.0);
        regions.request(original.clone());
        let first = regions.pending.take().unwrap();
        regions.confirm(&first, Some(10));
        let mut resized = original;
        resized.size.0 += 20.0;
        resized.pixels.0 += 20;
        regions.request(resized);
        let next = regions.pending.take().unwrap();
        regions.begin_crop(&next.region);

        let (completion, receiver) = mpsc::channel();
        let confirmed = await_update(
            receiver,
            Duration::ZERO,
            || true,
            || {
                assert_eq!(regions.for_sample(20).unwrap().generation, first.generation);
                completion.send(Ok(25)).unwrap();
            },
        )
        .unwrap();
        regions.confirm(&next, Some(confirmed));
        assert!(regions.for_sample(25).is_none());
        assert_eq!(regions.for_sample(26).unwrap().generation, next.generation);
    }

    #[test]
    fn popup_in_current_crop_needs_no_native_update() {
        let mut root = region_at(10.0, 30.0);
        root.excluded_windows.push(42);
        let mut popup = root.clone();
        popup.windows.push(WindowTarget {
            id: 43,
            owner_pid: 85,
        });
        assert!(same_crop(&root, &popup));
        assert!(!filter_changed(&root, &popup));

        popup.size.1 += 20.0;
        popup.pixels.1 += 20;
        assert!(!same_crop(&root, &popup));
        assert!(!filter_changed(&root, &popup));

        popup.excluded_windows.push(44);
        assert!(filter_changed(&root, &popup));
    }

    #[test]
    fn live_crop_rejects_same_sized_frames_after_a_move() {
        let centered = region_at(420.0, 158.0);
        let placed = region_at(0.0, 30.0);
        assert_eq!(centered.pixels, placed.pixels);
        assert!(!aligned(&centered, centered.pixels, |_| Some(
            placed.clone()
        )));
        assert!(!aligned(&placed, placed.pixels, |_| None));
        assert!(!aligned(&placed, (440, 262), |_| unreachable!()));
        assert!(aligned(&placed, placed.pixels, |_| Some(placed.clone())));
    }
}
