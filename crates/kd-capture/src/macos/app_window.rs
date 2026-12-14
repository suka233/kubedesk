use super::*;
use crate::{AppStageCapture, popup_trace};
use objc2_core_foundation::CFArray;
use std::{collections::BTreeSet, sync::atomic::AtomicBool, thread};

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
    region: Arc<Region>,
    observed: Instant,
    requested_at: u64,
    generation: u64,
    refresh_filter: bool,
}

#[derive(Clone)]
pub(super) enum Region {
    Application {
        display: u32,
        pid: u32,
        pixels: (u32, u32),
    },
    Window(AppWindowCapture),
    Stage(AppStageCapture),
}

impl From<AppWindowCapture> for Region {
    fn from(region: AppWindowCapture) -> Self {
        Self::Window(region)
    }
}

impl Region {
    fn display(&self) -> u32 {
        match self {
            Self::Application { display, .. } => *display,
            Self::Window(region) => region.display,
            Self::Stage(stage) => stage.display,
        }
    }

    fn pid(&self) -> u32 {
        match self {
            Self::Application { pid, .. } => *pid,
            Self::Window(region) => region.windows[0].owner_pid,
            Self::Stage(stage) => stage.pid,
        }
    }

    fn pixels(&self) -> (u32, u32) {
        match self {
            Self::Application { pixels, .. } => *pixels,
            Self::Window(region) => region.pixels,
            Self::Stage(stage) => stage.pixels,
        }
    }

    fn window_id(&self) -> Option<u64> {
        match self {
            Self::Application { .. } | Self::Stage(_) => None,
            Self::Window(region) => Some(region.windows[0].id),
        }
    }

    fn excludes(
        &self,
        id: u64,
        pid: Option<u32>,
        layer_zero: bool,
        roots: Option<&BTreeSet<u64>>,
    ) -> bool {
        if let Self::Stage(stage) = self {
            return pid != Some(stage.pid)
                || stage
                    .windows
                    .binary_search_by_key(&id, |(id, _)| *id)
                    .is_err();
        }
        pid != Some(self.pid())
            || self.excluded_windows().contains(&id)
            || layer_zero
                && roots.is_some_and(|roots| match self {
                    Self::Application { .. } => !roots.contains(&id),
                    Self::Stage(_) => unreachable!("stage allowlist handled above"),
                    Self::Window(region) => !region.windows.iter().any(|window| window.id == id),
                })
    }

    fn excluded_windows(&self) -> &[u64] {
        match self {
            Self::Application { .. } | Self::Stage(_) => &[],
            Self::Window(region) => &region.excluded_windows,
        }
    }

    fn same_crop(&self, next: &Self) -> bool {
        match (self, next) {
            (Self::Window(a), Self::Window(b)) => same_crop(a, b),
            (Self::Stage(a), Self::Stage(b)) => {
                a.pixels == b.pixels && a.fps == b.fps && a.generation == b.generation
            }
            _ => self.pixels() == next.pixels(),
        }
    }
}

struct Applied {
    update: Update,
    after: u64,
    covered: Arc<BTreeSet<(u64, u32)>>,
    roots: Option<Arc<BTreeSet<u64>>>,
}

#[derive(Default)]
pub(super) struct Regions {
    pending: Option<Update>,
    requested: u64,
    applied: Option<Applied>,
    ambiguous_crop: bool,
    changing_filter: bool,
    wake: Option<mpsc::SyncSender<()>>,
    traced_popup: bool,
    stage: Option<Arc<shareable_content::Stage>>,
}

impl Regions {
    fn request(&mut self, region: impl Into<Region>) {
        self.requested += 1;
        let refresh_filter = self
            .pending
            .as_ref()
            .is_some_and(|update| update.refresh_filter);
        self.pending = Some(Update {
            region: Arc::new(region.into()),
            observed: Instant::now(),
            requested_at: display_clock(),
            generation: self.requested,
            refresh_filter,
        });
    }

    fn refresh_filter(&mut self, update: &Update) {
        if self.pending.is_none() {
            self.requested += 1;
            self.pending = Some(Update {
                generation: self.requested,
                ..update.clone()
            });
        }
        let pending = self.pending.as_mut().expect("pending app view filter");
        pending.refresh_filter = true;
        if let Some(wake) = &self.wake {
            let _ = wake.try_send(());
        }
    }

    fn begin_crop(&mut self, region: &Region) {
        // A moved crop of the same size is indistinguishable until its callback.
        self.ambiguous_crop = self
            .applied
            .as_ref()
            .is_some_and(|applied| applied.update.region.pixels() == region.pixels());
    }

    fn confirm(
        &mut self,
        update: &Update,
        after: Option<u64>,
        covered: Arc<BTreeSet<(u64, u32)>>,
        roots: Option<Arc<BTreeSet<u64>>>,
    ) {
        let previous = self.applied.as_ref().map_or(0, |applied| applied.after);
        self.applied = Some(Applied {
            update: update.clone(),
            after: after.unwrap_or(previous),
            covered,
            roots,
        });
    }

    fn for_sample(&self, display_time: u64) -> Option<&Applied> {
        let applied = self.applied.as_ref()?;
        // ScreenCaptureKit can deliver queued samples after the configuration callback.
        (!self.ambiguous_crop && !self.changing_filter && display_time > applied.after)
            .then_some(applied)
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
        region: Region,
        options: CaptureOptions,
        observed: Instant,
    ) -> Result<(Self, FrameReceiver, Instant)> {
        let (sender, frames) = frame_channel();
        let (wake, updates) = mpsc::sync_channel(1);
        let (ready, started) = mpsc::sync_channel(1);
        let regions = Arc::new(Mutex::new(Regions {
            wake: Some(wake.clone()),
            ..Regions::default()
        }));
        let shared = regions.clone();
        let stopping = Arc::new(AtomicBool::new(false));
        let stopped = stopping.clone();
        let thread = thread::Builder::new()
            .name("capture.app-window".into())
            .spawn(move || {
                let mut capturer = MacCapturer::default();
                let initial = Update {
                    region: Arc::new(region),
                    observed,
                    requested_at: display_clock(),
                    generation: 0,
                    refresh_filter: false,
                };
                let started = with_platform_context(|| {
                    capturer.start_window_region(&initial, options, sender, shared.clone())
                });
                let running = started.is_ok();
                let _ = ready.send(started);
                if !running {
                    return Ok(());
                }
                let mut update = None;
                while !stopped.load(Ordering::Acquire) {
                    let signal = if update.is_some() {
                        updates.recv_timeout(RETRY_WAIT)
                    } else {
                        updates
                            .recv()
                            .map_err(|_| mpsc::RecvTimeoutError::Disconnected)
                    };
                    if signal == Err(mpsc::RecvTimeoutError::Disconnected)
                        || stopped.load(Ordering::Acquire)
                    {
                        break;
                    }
                    if let Some(mut next) = shared
                        .lock()
                        .expect("window capture regions")
                        .pending
                        .take()
                    {
                        next.refresh_filter |= update
                            .as_ref()
                            .is_some_and(|prior: &Update| prior.refresh_filter);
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
                        let window_id = next.region.window_id();
                        tracing::trace!(%error, ?window_id,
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
        let content_ready = started.recv().map_err(|_| {
            CaptureError::Platform("window capture worker failed to start".into())
        })??;
        Ok((worker, frames, content_ready))
    }

    pub(super) fn update(&self, region: impl Into<Region>) -> Result<()> {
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
        if let Some(wake) = self.wake.take() {
            let _ = wake.try_send(());
        }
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
    region: Arc<Region>,
    options: CaptureOptions,
    stage: Arc<shareable_content::Stage>,
    covered: Arc<BTreeSet<(u64, u32)>>,
}

fn window_targets_changed(current: &Region, next: &Region) -> bool {
    match (current, next) {
        (Region::Window(a), Region::Window(b)) => a.windows != b.windows,
        (Region::Stage(a), Region::Stage(b)) => !a
            .windows
            .iter()
            .map(|(id, _)| id)
            .eq(b.windows.iter().map(|(id, _)| id)),
        _ => false,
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

struct StageScene {
    bounds: CGRect,
    windows: Vec<(WindowTarget, CGRect, bool)>,
}

impl StageScene {
    fn read(display: u32) -> Result<Self> {
        let bounds = CGDisplayBounds(display);
        // Keep desktop elements in the inventory. They can sit on either side of an app window.
        let windows =
            CGWindowListCopyWindowInfo(CGWindowListOption::OptionOnScreenOnly, kCGNullWindowID)
                .ok_or_else(|| {
                    CaptureError::Platform("Core Graphics window server unavailable".into())
                })?;
        // SAFETY: Quartz returns a dictionary for each on-screen window.
        let windows: &CFArray<CFDictionary<CFString, CFType>> = unsafe { windows.cast_unchecked() };
        let windows = windows
            .iter()
            .filter_map(|window| {
                let number = |key| window.get(key)?.downcast::<CFNumber>().ok();
                // SAFETY: The dictionary keys are static Core Graphics strings.
                unsafe {
                    let dictionary = window
                        .get(kCGWindowBounds)?
                        .downcast::<CFDictionary>()
                        .ok()?;
                    let mut window_bounds = CGRect::default();
                    if !CGRectMakeWithDictionaryRepresentation(
                        Some(&dictionary),
                        &mut window_bounds,
                    ) || !CGRectIntersectsRect(bounds, window_bounds)
                        || number(kCGWindowAlpha).and_then(|alpha| alpha.as_f64()) == Some(0.0)
                    {
                        return None;
                    }
                    let target = WindowTarget {
                        id: u64::try_from(number(kCGWindowNumber)?.as_i64()?).ok()?,
                        owner_pid: u32::try_from(number(kCGWindowOwnerPID)?.as_i64()?).ok()?,
                    };
                    let layer_zero = number(kCGWindowLayer)?.as_i64()? == 0;
                    Some((target, window_bounds, layer_zero))
                }
            })
            .collect();
        Ok(Self { bounds, windows })
    }

    fn has_unfiltered_windows(
        &self,
        region: &Region,
        roots: Option<&BTreeSet<u64>>,
        covered: &BTreeSet<(u64, u32)>,
    ) -> bool {
        self.windows.iter().any(|(window, _, layer_zero)| {
            region.excludes(window.id, Some(window.owner_pid), *layer_zero, roots)
                && !covered.contains(&(window.id, window.owner_pid))
        })
    }
}

pub(super) fn visible_window_keys(display: u32) -> Result<BTreeSet<(u64, u32)>> {
    Ok(StageScene::read(display)?
        .windows
        .into_iter()
        .map(|(window, _, _)| (window.id, window.owner_pid))
        .collect())
}

fn live_crop(region: &AppWindowCapture, scene: &StageScene) -> Option<AppWindowCapture> {
    let mode = virtual_display::owned_mode(region.display, scene.bounds)?.ok()?;
    // Quartz lists front to back. The crop must keep the root first.
    let windows = region
        .windows
        .iter()
        .map(|&target| {
            let (_, bounds, _) = scene
                .windows
                .iter()
                .find(|(window, _, _)| *window == target)?;
            Some((
                target,
                LogicalPoint {
                    x: bounds.origin.x - scene.bounds.origin.x,
                    y: bounds.origin.y - scene.bounds.origin.y,
                },
                (bounds.size.width, bounds.size.height),
            ))
        })
        .collect::<Option<Vec<_>>>()?;
    AppWindowCapture::crop(
        region.display,
        mode.pixels,
        f64::from(mode.scale()),
        windows,
    )
}

fn stage_aligned(stage: &AppStageCapture, scene: &StageScene) -> bool {
    let Some(Ok(mode)) = virtual_display::owned_mode(stage.display, scene.bounds) else {
        return false;
    };
    mode.pixels == stage.pixels
        && stage.windows.iter().all(|&(id, rect)| {
            scene.windows.iter().any(|(window, bounds, _)| {
                window.id == id
                    && window.owner_pid == stage.pid
                    && AppStageCapture::rect(
                        LogicalPoint {
                            x: bounds.origin.x - scene.bounds.origin.x,
                            y: bounds.origin.y - scene.bounds.origin.y,
                        },
                        (bounds.size.width, bounds.size.height),
                        f64::from(mode.scale()),
                    ) == rect
            })
        })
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
    if attachments(sample).as_deref().and_then(frame_status) != Some(SCFrameStatus::Complete.0) {
        return;
    }
    let (update, covered, roots, applied_roots, trace_popup) = {
        let regions = regions.lock().expect("window capture regions");
        let Some(applied) = regions.for_sample(display_time) else {
            return;
        };
        (
            applied.update.clone(),
            applied.covered.clone(),
            regions
                .stage
                .as_ref()
                .and_then(|stage| stage.selected_roots()),
            applied.roots.clone(),
            !regions.traced_popup && popup_trace::enabled(),
        )
    };
    let Ok(scene) = StageScene::read(update.region.display()) else {
        return;
    };
    if roots != applied_roots
        || scene.has_unfiltered_windows(&update.region, roots.as_deref(), &covered)
    {
        let mut regions = regions.lock().expect("window capture regions");
        if regions
            .for_sample(display_time)
            .is_some_and(|current| current.update.generation == update.generation)
        {
            regions.refresh_filter(&update);
        }
        return;
    }
    let mut frame = match copy_frame(sample, output.ivars().format) {
        Ok(Some(frame)) => frame,
        Ok(None) => return,
        Err(error) => {
            tracing::error!(%error, "screen frame processing failed");
            output.close(Some(error));
            return;
        }
    };
    if trace_popup
        && let Some(window_id) = update.region.window_id()
        && popup_trace::in_capture(&frame)
    {
        regions.lock().expect("window capture regions").traced_popup = true;
        tracing::info!(
            window_id,
            sample_us = popup_trace::uptime_us(frame.timestamp),
            "app view popup capture sample"
        );
    }
    // Geometry can change before the AX notification or the next inventory poll.
    let pixels = (frame.width, frame.height);
    let ready = match &*update.region {
        Region::Window(region) => aligned(region, pixels, |region| live_crop(region, &scene)),
        Region::Stage(stage) => pixels == stage.pixels && stage_aligned(stage, &scene),
        Region::Application { pid, .. } => {
            pixels == update.region.pixels()
                && scene.windows.iter().any(|(window, _, layer_zero)| {
                    window.owner_pid == *pid
                        && !update.region.excludes(
                            window.id,
                            Some(*pid),
                            *layer_zero,
                            roots.as_deref(),
                        )
                })
        }
    };
    if !ready {
        tracing::trace!(
            window_id = ?update.region.window_id(),
            generation = update.generation,
            "dropped misaligned app view frame"
        );
        return;
    }
    let regions = regions.lock().expect("window capture regions");
    if regions
        .for_sample(display_time)
        .is_some_and(|current| current.update.generation == update.generation)
    {
        // An intervening sample may have been discarded. Its damage can't be used as our baseline.
        frame.dirty_rects = None;
        tracing::trace!(
            window_id = ?update.region.window_id(),
            display_time,
            "published app view window sample"
        );
        let generation = match &*update.region {
            Region::Stage(stage) => stage.generation,
            _ => 0,
        };
        output.publish_layout(frame, generation);
    }
}

struct StageFilter {
    native: Retained<SCContentFilter>,
    covered: Arc<BTreeSet<(u64, u32)>>,
}

fn filter_from_content(
    snapshot: &shareable_content::StageSnapshot,
    region: &Region,
    roots: Option<&BTreeSet<u64>>,
) -> Result<StageFilter> {
    // SAFETY: The display and windows are retained ScreenCaptureKit objects.
    unsafe {
        let display = snapshot
            .content()
            .displays()
            .into_iter()
            .find(|d| d.displayID() == region.display())
            .ok_or_else(|| CaptureError::DisplayNotFound(region.display().to_string()))?;
        let windows = snapshot.content().windows();
        let mut covered = snapshot.observed_windows.as_ref().clone();
        let excluded: Vec<_> = windows
            .iter()
            .filter(|window| {
                let id = u64::from(window.windowID());
                let pid = window.owningApplication().as_deref().map(application_pid);
                let excluded = region.excludes(id, pid, window.windowLayer() == 0, roots);
                if excluded {
                    covered.insert((id, pid.unwrap_or(0)));
                }
                excluded
            })
            .collect();
        // Display inclusion filters can return complete, empty surfaces on a secondary
        // virtual screen. Capture the composited stage with the other windows removed.
        let native = SCContentFilter::initWithDisplay_excludingWindows(
            SCContentFilter::alloc(),
            &display,
            &NSArray::from_retained_slice(&excluded),
        );
        if objc2::available!(macos = 14.2) {
            native.setIncludeMenuBar(false);
        }
        Ok(StageFilter {
            native,
            covered: Arc::new(covered),
        })
    }
}

fn configuration(region: &Region, mut options: CaptureOptions) -> Retained<SCStreamConfiguration> {
    let pixels = region.pixels();
    if let Region::Stage(stage) = region {
        options.target_fps = stage.fps;
    }
    let config = stream_configuration(pixels.0 as usize, pixels.1 as usize, options);
    // SAFETY: Any source rectangle is bounded by the virtual display in logical points.
    unsafe {
        if let Region::Window(region) = region {
            config.setSourceRect(CGRect::new(
                CGPoint::new(region.origin.x, region.origin.y),
                CGSize::new(region.size.0, region.size.1),
            ));
        }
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
    window_id: Option<u64>,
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
            ?window_id,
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
    ) -> Result<Instant> {
        let region = &initial.region;
        options.validate()?;
        if permission_status() != PermissionStatus::Granted {
            return Err(CaptureError::PermissionDenied);
        }
        let stage = virtual_display::app_capture(region.display())?;
        let (snapshot, _) = stage.read(START_CONTENT_WAIT, None)?;
        let roots = stage.selected_roots();
        let filter = filter_from_content(&snapshot, region, roots.as_deref())?;
        let content_ready = Instant::now();
        let config = configuration(region, options);
        // No frames can use an older configuration on this new stream.
        {
            let mut regions = regions.lock().expect("window capture regions");
            regions.stage = Some(stage.clone());
            regions.confirm(
                initial,
                Some(display_clock()),
                filter.covered.clone(),
                roots,
            );
        }
        self.start_stream(
            &filter.native,
            &config,
            Output::new(sender, options.preferred_format, None, Some(regions), None),
        )?;
        self.session.as_mut().expect("started capture").app_window = Some(Capture {
            region: region.clone(),
            options,
            stage,
            covered: filter.covered,
        });
        Ok(content_ready)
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
        if capture.region.display() != region.display()
            || capture.region.window_id() != region.window_id()
            || capture.region.pid() != region.pid()
        {
            return Err(CaptureError::WindowNotFound);
        }
        let window_id = region.window_id();
        let is_open = || !stopping.load(Ordering::Acquire) && session.output.is_open();
        let mut applied_at = None;
        let roots = capture.stage.selected_roots();
        if capture.region.excluded_windows() != region.excluded_windows()
            || next.refresh_filter
            || (roots.is_some() || matches!(&**region, Region::Stage(_)))
                && window_targets_changed(&capture.region, region)
        {
            let (snapshot, requested) = capture.stage.read(UPDATE_CONTENT_WAIT, None)?;
            let mut filter = filter_from_content(&snapshot, region, roots.as_deref())?;
            if next.refresh_filter
                && StageScene::read(region.display())?.has_unfiltered_windows(
                    region,
                    roots.as_deref(),
                    &filter.covered,
                )
            {
                // Every stream missing windows in this snapshot can use the same refresh.
                let (snapshot, _) = capture.stage.read(UPDATE_CONTENT_WAIT, Some(requested))?;
                filter = filter_from_content(&snapshot, region, roots.as_deref())?;
            }
            regions
                .lock()
                .expect("window capture regions")
                .changing_filter = true;
            // SAFETY: ScreenCaptureKit copies the completion block and retains the filter.
            applied_at = Some(update(window_id, "filter", is_open, |callback| unsafe {
                session
                    .stream
                    .updateContentFilter_completionHandler(&filter.native, Some(callback))
            })?);
            capture.covered = filter.covered;
        }
        if !capture.region.same_crop(region) {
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
            applied_at = Some(completed?);
            tracing::debug!(
                ?window_id,
                generation = next.generation,
                pixels = ?region.pixels(),
                elapsed_ms = observed.elapsed().as_secs_f64() * 1000.0,
                "app view window capture crop applied"
            );
        }
        let mut regions = regions.lock().expect("window capture regions");
        regions.ambiguous_crop = false;
        regions.changing_filter = false;
        if let (Region::Stage(prior), Region::Stage(stage)) = (&*capture.region, &**region)
            && prior.generation != stage.generation
        {
            applied_at = Some(applied_at.unwrap_or(next.requested_at));
        }
        regions.confirm(next, applied_at, capture.covered.clone(), roots);
        capture.region = region.clone();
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
    fn same_size_moves_reject_ambiguous_and_queued_samples() {
        let mut regions = Regions::default();
        let original = region_at(0.0, 30.0);
        regions.request(original.clone());
        let first = regions.pending.take().unwrap();
        regions.confirm(&first, Some(10), Arc::default(), None);
        assert!(regions.for_sample(11).is_some());

        regions.request(region_at(70.0, 92.0));
        let moved = regions.pending.take().unwrap();
        assert!(regions.for_sample(12).is_some());
        regions.begin_crop(&moved.region);
        assert!(regions.for_sample(12).is_none());
        regions.request(original);
        let restored = regions.pending.take().unwrap();
        regions.ambiguous_crop = false;
        regions.confirm(&moved, Some(20), Arc::default(), None);
        assert!(regions.for_sample(20).is_none());
        let Region::Window(moved) = &*regions.for_sample(21).unwrap().update.region else {
            unreachable!()
        };
        let Region::Window(restored_window) = &*restored.region else {
            unreachable!()
        };
        assert!(!aligned(moved, moved.pixels, |_| Some(
            restored_window.clone()
        )));

        regions.confirm(&restored, Some(30), Arc::default(), None);
        assert!(regions.for_sample(29).is_none());
        assert!(regions.for_sample(30).is_none());
        assert_eq!(
            regions.for_sample(31).unwrap().update.generation,
            restored.generation
        );
    }

    #[test]
    fn late_update_keeps_the_existing_samples_and_can_still_complete() {
        let mut regions = Regions::default();
        let original = region_at(10.0, 30.0);
        regions.request(original.clone());
        let first = regions.pending.take().unwrap();
        regions.confirm(&first, Some(10), Arc::default(), None);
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
                assert_eq!(
                    regions.for_sample(20).unwrap().update.generation,
                    first.generation
                );
                completion.send(Ok(25)).unwrap();
            },
        )
        .unwrap();
        regions.confirm(&next, Some(confirmed), Arc::default(), None);
        assert!(regions.for_sample(25).is_none());
        assert_eq!(
            regions.for_sample(26).unwrap().update.generation,
            next.generation
        );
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
        assert_eq!(root.excluded_windows, popup.excluded_windows);

        popup.size.1 += 20.0;
        popup.pixels.1 += 20;
        assert!(!same_crop(&root, &popup));
        assert_eq!(root.excluded_windows, popup.excluded_windows);

        let root = Region::Window(root);
        assert!(root.excludes(42, Some(85), true, None));
        assert!(!root.excludes(43, Some(85), true, None));
        assert!(root.excludes(44, Some(86), true, None));
        assert!(root.excludes(45, None, true, None));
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
