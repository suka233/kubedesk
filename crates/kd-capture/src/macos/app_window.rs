use super::*;
use objc2_core_foundation::{CFArray, CFBoolean};
use std::thread;

const UPDATE_WAIT: Duration = Duration::from_millis(100);
const UPDATE_TIMEOUT: &str = "updating app view window capture";
const START_CONTENT_WAIT: Duration = Duration::from_secs(3);
const UPDATE_CONTENT_WAIT: Duration = Duration::from_millis(350);
const RETRY_WAIT: Duration = Duration::from_millis(20);
const RETRY_BUDGET: Duration = Duration::from_secs(2);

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

    fn confirm(&mut self, update: &Update, after: u64) {
        if update.generation == self.requested && !self.is_applied(update) {
            self.applied = Some(Applied {
                update: update.clone(),
                after,
            });
        }
    }

    fn is_applied(&self, update: &Update) -> bool {
        self.applied
            .as_ref()
            .is_some_and(|applied| applied.update.generation == update.generation)
    }

    fn for_sample(&self, display_time: u64) -> Option<&Update> {
        let applied = self.applied.as_ref()?;
        // ScreenCaptureKit can deliver queued samples after the configuration callback.
        (applied.update.generation == self.requested && display_time > applied.after)
            .then_some(&applied.update)
    }
}

pub(super) struct Worker {
    wake: Option<mpsc::SyncSender<()>>,
    regions: Arc<Mutex<Regions>>,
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
                    capturer.start_window_region(&initial, options, sender, shared.clone())
                });
                let mut update = match started {
                    Err(error) => {
                        let window_id = initial.region.windows.first().map(|window| window.id);
                        tracing::warn!(?window_id, %error, "could not start app view window capture");
                        return Ok(());
                    }
                    Ok(retry_filter) => retry_filter.then_some(initial),
                };
                loop {
                    let signal = if update.is_some() {
                        updates.recv_timeout(RETRY_WAIT)
                    } else {
                        updates.recv().map_err(|_| mpsc::RecvTimeoutError::Disconnected)
                    };
                    if signal == Err(mpsc::RecvTimeoutError::Disconnected) {
                        break;
                    }
                    if let Some(next) = shared.lock().expect("window capture regions").pending.take() {
                        update = Some(next);
                    }
                    if let Some(next) = update.take()
                        && let Err(error) = with_platform_context(|| {
                            capturer.update_window_region(&next, &shared)
                        })
                    {
                        // A timed-out native update may still take effect later. Retire
                        // this stream before attempting any further updates.
                        let timed_out = matches!(error, CaptureError::Timeout(UPDATE_TIMEOUT));
                        if !timed_out && next.observed.elapsed() < RETRY_BUDGET {
                            update = Some(next);
                        } else {
                            tracing::warn!(%error, "could not apply app view window capture update");
                            let regions = shared.lock().expect("window capture regions");
                            if timed_out || (regions.requested == next.generation && !regions.is_applied(&next)) {
                                break;
                            }
                        }
                    }
                }
                with_platform_context(|| capturer.stop())
            })
            .map_err(|error| CaptureError::Platform(error.to_string()))?;
        let worker = Self {
            wake: Some(wake),
            regions,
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

pub(super) struct PopupMeasurement {
    observed: Instant,
    applied: Instant,
    window: u64,
    popups: usize,
    pixels: (u32, u32),
}

pub(super) fn record_popup_frame(pending: &Mutex<Option<PopupMeasurement>>, frame: &Frame) {
    let Ok(mut pending) = pending.lock() else {
        return;
    };
    if pending.as_ref().is_some_and(|measurement| {
        measurement.pixels == (frame.width, frame.height) && frame.timestamp >= measurement.applied
    }) && let Some(measurement) = pending.take()
    {
        tracing::info!(
            window_id = measurement.window,
            popups = measurement.popups,
            filter_ms = measurement
                .applied
                .duration_since(measurement.observed)
                .as_secs_f64()
                * 1000.0,
            first_frame_ms = frame
                .timestamp
                .duration_since(measurement.observed)
                .as_secs_f64()
                * 1000.0,
            "app view popup frame"
        );
    }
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
    let Some(update) = regions
        .lock()
        .expect("window capture regions")
        .for_sample(display_time)
        .cloned()
    else {
        return;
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
        let available = content.windows();
        let mut windows = Vec::with_capacity(region.windows.len());
        for &target in &region.windows {
            if annotation_filter::is_excluded(target.id) {
                return Err(CaptureError::WindowNotFound);
            }
            windows.push(
                available
                    .iter()
                    .find(|window| matches_window(window, target))
                    .ok_or(CaptureError::WindowNotFound)?,
            );
        }
        let filter = SCContentFilter::initWithDisplay_includingWindows(
            SCContentFilter::alloc(),
            &display,
            &NSArray::from_retained_slice(&windows),
        );
        if objc2::available!(macos = 14.2) {
            filter.setIncludeMenuBar(false);
        }
        Ok(filter)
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

fn update(submit: impl FnOnce(&block2::Block<dyn Fn(*mut NSError)>)) -> Result<u64> {
    let (sender, receiver) = mpsc::sync_channel(1);
    let callback = RcBlock::new(move |error: *mut NSError| {
        // SAFETY: The framework owns the error for the duration of the callback.
        let error =
            unsafe { error.as_ref() }.map(|error| CaptureError::Platform(error.to_string()));
        let _ = sender.send(error.map_or_else(|| Ok(display_clock()), Err));
    });
    submit(&callback);
    receiver
        .recv_timeout(UPDATE_WAIT)
        .map_err(|_| CaptureError::Timeout(UPDATE_TIMEOUT))?
}

impl MacCapturer {
    fn start_window_region(
        &mut self,
        initial: &Update,
        options: CaptureOptions,
        sender: FrameSender,
        regions: Arc<Mutex<Regions>>,
    ) -> Result<bool> {
        let region = &initial.region;
        options.validate()?;
        if permission_status() != PermissionStatus::Granted {
            return Err(CaptureError::PermissionDenied);
        }
        if region.windows.is_empty() || !virtual_display::is_app_view_display(region.display) {
            return Err(CaptureError::WindowNotFound);
        }
        let mut configured = region.as_ref().clone();
        // The native shareable-content snapshot can lag behind Quartz at window creation.
        let filter = match filter(&configured, START_CONTENT_WAIT) {
            Ok(filter) => filter,
            Err(CaptureError::WindowNotFound) if configured.windows.len() > 1 => {
                configured.windows.truncate(1);
                filter(&configured, UPDATE_CONTENT_WAIT)?
            }
            Err(error) => return Err(error),
        };
        let config = configuration(region, options);
        // No frames can use an older configuration on this new stream.
        regions
            .lock()
            .expect("window capture regions")
            .confirm(initial, display_clock());
        self.start_stream(
            &filter,
            &config,
            Output::new(sender, options.preferred_format, None, Some(regions)),
        )?;
        let retry_filter = configured.windows != region.windows;
        self.session.as_mut().expect("started capture").app_window = Some(Capture {
            region: configured,
            options,
        });
        Ok(retry_filter)
    }

    fn update_window_region(&mut self, next: &Update, regions: &Mutex<Regions>) -> Result<()> {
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
        let confirmed = if !same_crop(&capture.region, region) {
            let config = configuration(region, capture.options);
            // SAFETY: ScreenCaptureKit copies the completion block and retains the configuration.
            let completed = update(|callback| unsafe {
                session
                    .stream
                    .updateConfiguration_completionHandler(&config, Some(callback))
            })?;
            capture.region.origin = region.origin;
            capture.region.size = region.size;
            capture.region.pixels = region.pixels;
            tracing::debug!(
                window_id = region.windows[0].id,
                generation = next.generation,
                origin = ?region.origin,
                size = ?region.size,
                elapsed_ms = observed.elapsed().as_secs_f64() * 1000.0,
                "app view window capture crop applied"
            );
            completed
        } else {
            display_clock()
        };
        regions
            .lock()
            .expect("window capture regions")
            .confirm(next, confirmed);
        if capture.region.windows == region.windows {
            return Ok(());
        }

        // Apply the crop even when shareable-content enumeration for a popup is still pending.
        let added_popups = region
            .windows
            .iter()
            .skip(1)
            .filter(|window| !capture.region.windows.contains(window))
            .count();
        let filter = filter(region, UPDATE_CONTENT_WAIT)?;
        // SAFETY: ScreenCaptureKit copies the completion block and retains the filter.
        update(|callback| unsafe {
            session
                .stream
                .updateContentFilter_completionHandler(&filter, Some(callback))
        })?;
        capture.region.windows.clone_from(&region.windows);
        if added_popups > 0
            && let Ok(mut pending) = session.output.ivars().popup_measurement.lock()
        {
            let applied = Instant::now();
            let window = region.windows[0].id;
            *pending = Some(PopupMeasurement {
                observed,
                applied,
                window,
                popups: added_popups,
                pixels: region.pixels,
            });
            tracing::info!(
                window_id = window,
                popups = added_popups,
                elapsed_ms = observed.elapsed().as_secs_f64() * 1000.0,
                "app view popup filter applied"
            );
        }
        Ok(())
    }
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
    fn queued_samples_and_superseded_configurations_are_discarded() {
        let mut regions = Regions::default();
        let original = region_at(0.0, 30.0);
        regions.request(original.clone());
        let first = regions.pending.take().unwrap();
        regions.confirm(&first, 10);
        assert!(regions.for_sample(11).is_some());

        regions.request(region_at(70.0, 92.0));
        let moved = regions.pending.take().unwrap();
        assert!(regions.for_sample(12).is_none());
        regions.request(original);
        let restored = regions.pending.take().unwrap();
        regions.confirm(&moved, 20);
        assert!(regions.for_sample(21).is_none());

        regions.confirm(&restored, 30);
        assert!(regions.for_sample(29).is_none());
        assert!(regions.for_sample(30).is_none());
        assert_eq!(
            regions.for_sample(31).unwrap().generation,
            restored.generation
        );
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
