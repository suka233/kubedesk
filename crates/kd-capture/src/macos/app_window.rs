use super::*;
use std::thread;

const UPDATE_WAIT: Duration = Duration::from_millis(100);
const START_CONTENT_WAIT: Duration = Duration::from_secs(3);
const UPDATE_CONTENT_WAIT: Duration = Duration::from_millis(350);
const RETRY_WAIT: Duration = Duration::from_millis(20);
const RETRY_BUDGET: Duration = Duration::from_secs(2);

struct Update {
    region: AppWindowCapture,
    observed: Instant,
}

pub(super) struct Worker {
    wake: Option<mpsc::SyncSender<()>>,
    latest: Arc<Mutex<Option<Update>>>,
    thread: Option<thread::JoinHandle<Result<()>>>,
}

impl Worker {
    pub(super) fn start(
        region: AppWindowCapture,
        options: CaptureOptions,
    ) -> Result<(Self, FrameReceiver)> {
        let (sender, frames) = frame_channel();
        let (wake, updates) = mpsc::sync_channel(1);
        let latest = Arc::new(Mutex::<Option<Update>>::new(None));
        let pending = latest.clone();
        let thread = thread::Builder::new().name("capture.app-window".into()).spawn(move || {
            let mut capturer = MacCapturer::default();
            if let Err(error) = with_platform_context(|| capturer.start_window_region(&region, options, sender)) {
                let window_id = region.windows.first().map(|window| window.id);
                tracing::warn!(?window_id, %error, "could not start app view window capture");
            } else {
                let mut update = capturer.session.as_ref().and_then(|session| session.app_window.as_ref())
                    .filter(|capture| capture.region != region)
                    .map(|_| Update { region, observed: Instant::now() });
                loop {
                    let signal = if update.is_some() {
                        updates.recv_timeout(RETRY_WAIT)
                    } else {
                        updates.recv().map_err(|_| mpsc::RecvTimeoutError::Disconnected)
                    };
                    if signal == Err(mpsc::RecvTimeoutError::Disconnected) {
                        break;
                    }
                    if let Some(next) = pending.lock().expect("window capture updates").take() {
                        update = Some(next);
                    }
                    if let Some(next) = update.take()
                        && let Err(error) = with_platform_context(|| capturer.update_window_region(&next.region, next.observed))
                    {
                        if next.observed.elapsed() < RETRY_BUDGET {
                            update = Some(next);
                        } else {
                            tracing::warn!(%error, "could not apply app view window capture update");
                        }
                    }
                }
            }
            with_platform_context(|| capturer.stop())
        }).map_err(|error| CaptureError::Platform(error.to_string()))?;
        let worker = Self {
            wake: Some(wake),
            latest,
            thread: Some(thread),
        };
        Ok((worker, frames))
    }

    pub(super) fn update(&self, region: AppWindowCapture) -> Result<()> {
        *self.latest.lock().expect("window capture updates") = Some(Update {
            region,
            observed: Instant::now(),
        });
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

fn update(submit: impl FnOnce(&block2::Block<dyn Fn(*mut NSError)>)) -> Result<()> {
    let (sender, receiver) = mpsc::sync_channel(1);
    let callback = RcBlock::new(move |error: *mut NSError| {
        // SAFETY: The framework owns the error for the duration of the callback.
        let error =
            unsafe { error.as_ref() }.map(|error| CaptureError::Platform(error.to_string()));
        let _ = sender.send(error.map_or(Ok(()), Err));
    });
    submit(&callback);
    receiver
        .recv_timeout(UPDATE_WAIT)
        .map_err(|_| CaptureError::Timeout("updating app view window capture"))?
}

impl MacCapturer {
    pub(super) fn start_window_region(
        &mut self,
        region: &AppWindowCapture,
        options: CaptureOptions,
        sender: FrameSender,
    ) -> Result<()> {
        options.validate()?;
        if permission_status() != PermissionStatus::Granted {
            return Err(CaptureError::PermissionDenied);
        }
        if region.windows.is_empty() || !virtual_display::is_app_view_display(region.display) {
            return Err(CaptureError::WindowNotFound);
        }
        let mut initial = region.clone();
        // The native shareable-content snapshot can lag behind Quartz at window creation.
        let filter = match filter(&initial, START_CONTENT_WAIT) {
            Ok(filter) => filter,
            Err(CaptureError::WindowNotFound) if initial.windows.len() > 1 => {
                initial.windows.truncate(1);
                filter(&initial, UPDATE_CONTENT_WAIT)?
            }
            Err(error) => return Err(error),
        };
        let config = configuration(region, options);
        self.start_stream(
            &filter,
            &config,
            Output::new(sender, options.preferred_format, None),
        )?;
        self.session.as_mut().expect("started capture").app_window = Some(Capture {
            region: initial,
            options,
        });
        Ok(())
    }

    fn update_window_region(&mut self, region: &AppWindowCapture, observed: Instant) -> Result<()> {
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
        let filter_changed = capture.region.windows != region.windows;
        let added_popups = region
            .windows
            .iter()
            .skip(1)
            .filter(|window| !capture.region.windows.contains(window))
            .count();
        let new_filter = filter_changed
            .then(|| filter(region, UPDATE_CONTENT_WAIT))
            .transpose()?;
        if capture.region.origin != region.origin
            || capture.region.pixels != region.pixels
            || capture.region.size != region.size
        {
            let config = configuration(region, capture.options);
            // SAFETY: ScreenCaptureKit copies the completion block and retains the configuration.
            update(|callback| unsafe {
                session
                    .stream
                    .updateConfiguration_completionHandler(&config, Some(callback))
            })?;
        }
        if let Some(filter) = new_filter {
            // SAFETY: ScreenCaptureKit copies the completion block and retains the filter.
            update(|callback| unsafe {
                session
                    .stream
                    .updateContentFilter_completionHandler(&filter, Some(callback))
            })?;
        }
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
        capture.region.clone_from(region);
        Ok(())
    }
}
