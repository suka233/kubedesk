use crate::*;
use block2::RcBlock;
use dispatch2::{DispatchQueue, DispatchRetained};
use objc2::{
    AnyThread, DefinedClass, MainThreadMarker, define_class, msg_send,
    rc::Retained,
    runtime::{AnyObject, ProtocolObject},
};
use objc2_app_kit::{NSCursor, NSScreen, NSWorkspace};
use objc2_core_foundation::{
    CFDictionary, CFNumber, CFRetained, CFString, CFType, CFUUID, CGPoint, CGRect, CGSize,
};
use objc2_core_graphics::*;
use objc2_core_media::{CMSampleBuffer, CMTime};
use objc2_core_video::*;
use objc2_foundation::{
    NSArray, NSDictionary, NSError, NSNumber, NSObject, NSObjectProtocol, NSString, NSValue,
};
use objc2_screen_capture_kit::*;
use std::{
    collections::{BTreeMap, BTreeSet},
    ptr::NonNull,
    sync::{
        Arc, Mutex, OnceLock,
        atomic::{AtomicU64, Ordering},
        mpsc,
    },
    time::{Duration, Instant},
};

pub(super) mod annotation_filter;
mod app_window;
pub(super) mod desktop;
mod match_capture;
pub(super) mod match_recovery;
pub(super) mod screen_lock;
pub(super) mod second_screen_window;
mod shareable_content;
pub(super) mod virtual_display;
pub(super) mod window_preview;

const CALLBACK_TIMEOUT: Duration = Duration::from_secs(10);
static DISPLAY_GENERATION: AtomicU64 = AtomicU64::new(0);
static DISPLAY_NOTIFICATIONS_REGISTERED: OnceLock<bool> = OnceLock::new();
static DISPLAY_INVENTORY: Mutex<DisplayInventory> = Mutex::new(DisplayInventory {
    unreadable: BTreeSet::new(),
    snapshot: None,
});
static DISPLAY_NAMES: Mutex<DisplayNames> = Mutex::new(DisplayNames {
    snapshot: None,
    queued: false,
});

// The display-identity function is public but absent from the generated bindings.
#[link(name = "CoreGraphics", kind = "framework")]
unsafe extern "C-unwind" {
    fn CGDisplayCreateUUIDFromDisplayID(display: u32) -> Option<NonNull<CFUUID>>;
}

pub(super) fn permission_status() -> PermissionStatus {
    if CGPreflightScreenCaptureAccess() {
        PermissionStatus::Granted
    } else {
        PermissionStatus::Denied
    }
}

pub(super) fn request_permission() -> PermissionStatus {
    if CGRequestScreenCaptureAccess() {
        PermissionStatus::Granted
    } else {
        PermissionStatus::Denied
    }
}

fn native_display_id(display: u32) -> Result<String> {
    // SAFETY: The system returns an owned CFUUID for the active display identifier.
    let uuid = unsafe { CGDisplayCreateUUIDFromDisplayID(display) }
        .ok_or_else(|| CaptureError::Platform("display UUID unavailable".into()))?;
    // SAFETY: The create-rule reference is transferred exactly once.
    let uuid = unsafe { CFRetained::from_raw(uuid) };
    CFUUID::new_string(None, Some(&uuid))
        .map(|id| id.to_string())
        .ok_or_else(|| CaptureError::Platform("display UUID string unavailable".into()))
}

fn display_info(display: u32) -> Result<DisplayInfo> {
    let id = native_display_id(display)?;
    let bounds = CGDisplayBounds(display);
    let (width, height, scale_factor) = display_geometry(display, bounds, || {
        let mode = CGDisplayCopyDisplayMode(display)
            .ok_or_else(|| CaptureError::Platform("display mode unavailable".into()))?;
        Ok((
            CGDisplayMode::pixel_width(Some(&mode)),
            CGDisplayMode::pixel_height(Some(&mode)),
        ))
    })?;
    let kind = virtual_display::kind(display);
    Ok(DisplayInfo {
        id,
        name: display_name(display, kind, None),
        width,
        height,
        scale_factor,
        position_points: LogicalPoint {
            x: bounds.origin.x,
            y: bounds.origin.y,
        },
        position_pixels: Point {
            x: (bounds.origin.x * scale_factor).round() as i32,
            y: (bounds.origin.y * scale_factor).round() as i32,
        },
        is_primary: CGDisplayIsMain(display),
        is_virtual: matches!(
            kind,
            Some(
                VirtualDisplayKind::Remote
                    | VirtualDisplayKind::WindowMatch
                    | VirtualDisplayKind::AppView
            )
        ),
    })
}

fn display_geometry(
    display: u32,
    bounds: CGRect,
    read_mode_pixels: impl FnOnce() -> Result<(usize, usize)>,
) -> Result<(u32, u32, f64)> {
    if let Some(mode) = virtual_display::owned_mode(display, bounds) {
        let mode = mode?;
        return Ok((mode.pixels.0, mode.pixels.1, f64::from(mode.scale())));
    }
    if bounds.size.width <= 0.0 || bounds.size.height <= 0.0 {
        return Err(CaptureError::Platform("display bounds unavailable".into()));
    }
    let (mut width, mut height) = read_mode_pixels()?;
    if width == 0 || height == 0 {
        return Err(CaptureError::Platform("display mode has no pixels".into()));
    }
    if (bounds.size.width > bounds.size.height) != (width > height) {
        std::mem::swap(&mut width, &mut height);
    }
    Ok((
        width as u32,
        height as u32,
        width as f64 / bounds.size.width,
    ))
}

fn active_display_ids() -> Result<Vec<u32>> {
    display_ids(CGGetActiveDisplayList)
}

fn display_ids(
    enumerate: unsafe extern "C-unwind" fn(u32, *mut u32, *mut u32) -> CGError,
) -> Result<Vec<u32>> {
    let mut count = 0;
    // SAFETY: The count pointer is valid; a null list requests the current count.
    let error = unsafe { enumerate(0, std::ptr::null_mut(), &mut count) };
    if error.0 != 0 {
        return Err(CaptureError::Platform(format!(
            "display enumeration: {error:?}"
        )));
    }
    let mut displays = vec![0; count as usize];
    // SAFETY: The allocated list holds count identifiers and the count output is valid.
    let error = unsafe { enumerate(count, displays.as_mut_ptr(), &mut count) };
    if error.0 != 0 {
        return Err(CaptureError::Platform(format!(
            "display enumeration: {error:?}"
        )));
    }
    displays.truncate(count as usize);
    Ok(displays)
}

fn enumerate_displays() -> Result<Vec<DisplayInfo>> {
    with_display_inventory(false, <[DisplayInfo]>::to_vec)
}

type ScreenNames = BTreeMap<u32, String>;

struct DisplayNames {
    snapshot: Option<(u64, Arc<ScreenNames>)>,
    queued: bool,
}

fn display_name(id: u32, kind: Option<VirtualDisplayKind>, names: Option<&ScreenNames>) -> String {
    match kind {
        Some(kind) => kind.default_name().into(),
        None => names
            .and_then(|names| names.get(&id))
            .filter(|name| !name.trim().is_empty())
            .cloned()
            .unwrap_or_else(|| format!("Display {id}")),
    }
}

fn screen_number(screen: &NSScreen, key: &NSString) -> Option<u32> {
    screen
        .deviceDescription()
        .objectForKey(key)?
        .downcast::<NSNumber>()
        .ok()
        .map(|number| number.unsignedIntValue())
}

fn read_screen_names(main: MainThreadMarker) -> Arc<ScreenNames> {
    objc2::rc::autoreleasepool(|_| {
        let key = NSString::from_str("NSScreenNumber");
        Arc::new(
            NSScreen::screens(main)
                .iter()
                .filter_map(|screen| {
                    Some((
                        screen_number(&screen, &key)?,
                        screen.localizedName().to_string(),
                    ))
                })
                .collect(),
        )
    })
}

fn screen_names(generation: u64) -> Option<Arc<ScreenNames>> {
    if let Some(main) = MainThreadMarker::new() {
        return Some(read_screen_names(main));
    }
    let mut state = DISPLAY_NAMES
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner);
    let cached = state
        .snapshot
        .as_ref()
        .filter(|(seen, _)| *seen == generation)
        .map(|(_, names)| names.clone());
    if state.queued || cached.is_some() {
        return cached;
    }
    state.queued = true;
    drop(state);
    // Populate the initial inventory with AppKit names when its thread is available.
    let (done, snapshot) = mpsc::sync_channel(1);
    match_recovery::dispatch_macos_main(move || {
        let names = MainThreadMarker::new().map(read_screen_names);
        let mut state = DISPLAY_NAMES
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        state.snapshot = names.clone().map(|names| (generation, names));
        state.queued = false;
        let _ = done.send(names);
    });
    snapshot
        .recv_timeout(Duration::from_millis(250))
        .ok()
        .flatten()
}

fn with_display_inventory<T>(
    use_cache: bool,
    select: impl FnOnce(&[DisplayInfo]) -> T,
) -> Result<T> {
    let notifications = display_notifications_registered();
    let generation = DISPLAY_GENERATION.load(Ordering::Relaxed);
    let names = (!use_cache).then(|| screen_names(generation)).flatten();
    let mut inventory = DISPLAY_INVENTORY
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner);
    match inventory.read(generation, use_cache && notifications, |unreadable| {
        read_display_inventory(unreadable, names.as_deref())
    }) {
        Ok(displays) => Ok(select(displays)),
        Err(error) => Err(error.clone()),
    }
}

fn read_display_inventory(
    unreadable: &mut BTreeSet<u32>,
    names: Option<&ScreenNames>,
) -> Result<Vec<DisplayInfo>> {
    session_inventory(
        unreadable,
        &active_display_ids()?,
        virtual_display::is_hidden_display,
        |id| {
            let mut info = display_info(id)?;
            if !info.is_virtual
                && let Some(names) = names
            {
                info.name = display_name(id, None, Some(names));
            }
            Ok(info)
        },
    )
}

fn display_notifications_registered() -> bool {
    if let Some(&registered) = DISPLAY_NOTIFICATIONS_REGISTERED.get() {
        return registered;
    }
    let register = || {
        *DISPLAY_NOTIFICATIONS_REGISTERED.get_or_init(|| {
            // SAFETY: The callback and its atomic state live for the process and need no context.
            let error = unsafe {
                CGDisplayRegisterReconfigurationCallback(
                    Some(display_reconfigured),
                    std::ptr::null_mut(),
                )
            };
            if error != CGError::Success {
                tracing::warn!(?error, "could not register display change notifications");
                return false;
            }
            // Discard snapshots taken before notifications were available.
            DISPLAY_GENERATION.fetch_add(1, Ordering::Relaxed);
            true
        })
    };
    if MainThreadMarker::new().is_some() {
        return register();
    }
    // The AppKit run loop receives display changes even while the host worker is busy.
    let (done, registered) = mpsc::sync_channel(1);
    match_recovery::dispatch_macos_main(move || {
        let _ = done.send(register());
    });
    registered
        .recv_timeout(Duration::from_secs(1))
        .unwrap_or(false)
}

extern "C-unwind" fn display_reconfigured(
    _: u32,
    flags: CGDisplayChangeSummaryFlags,
    _: *mut std::ffi::c_void,
) {
    if !flags.contains(CGDisplayChangeSummaryFlags::BeginConfigurationFlag) {
        DISPLAY_GENERATION.fetch_add(1, Ordering::Relaxed);
    }
}

#[derive(Default)]
struct DisplayInventory {
    unreadable: BTreeSet<u32>,
    snapshot: Option<(u64, Result<Vec<DisplayInfo>>)>,
}

impl DisplayInventory {
    fn read(
        &mut self,
        generation: u64,
        use_cache: bool,
        enumerate: impl FnOnce(&mut BTreeSet<u32>) -> Result<Vec<DisplayInfo>>,
    ) -> &Result<Vec<DisplayInfo>> {
        // Explicit inventory reads still check for recovered metadata and refresh the cursor view.
        if !use_cache
            || self
                .snapshot
                .as_ref()
                .is_none_or(|(seen, _)| *seen != generation)
        {
            self.snapshot = Some((generation, enumerate(&mut self.unreadable)));
        }
        &self
            .snapshot
            .as_ref()
            .expect("display inventory was read")
            .1
    }
}

fn session_inventory(
    unreadable: &mut BTreeSet<u32>,
    ids: &[u32],
    is_hidden: impl Fn(u32) -> bool,
    read_info: impl Fn(u32) -> Result<DisplayInfo>,
) -> Result<Vec<DisplayInfo>> {
    unreadable.retain(|id| ids.contains(id));
    let mut displays = Vec::new();
    let mut first_error = None;
    for id in ids.iter().copied().filter(|&id| !is_hidden(id)) {
        match read_info(id) {
            Ok(info) => {
                if unreadable.remove(&id) {
                    tracing::info!(display_id = id, "display metadata available again");
                }
                displays.push(info);
            }
            Err(error) => {
                if unreadable.insert(id) {
                    tracing::warn!(%error, display_id = id, "skipping display with unavailable metadata");
                }
                first_error.get_or_insert(error);
            }
        }
    }
    if displays.is_empty() {
        return Err(
            first_error.unwrap_or_else(|| CaptureError::Platform("no usable displays".into()))
        );
    }
    Ok(displays)
}

pub(super) fn work_areas(display: Option<u32>, timeout: Duration) -> Result<Vec<Rect>> {
    if let Some(main) = MainThreadMarker::new() {
        return Ok(work_areas_on_main(main, display));
    }
    let started = Instant::now();
    let (tx, rx) = mpsc::sync_channel(1);
    DispatchQueue::main().exec_async(move || {
        if started.elapsed() < timeout
            && let Some(main) = MainThreadMarker::new()
        {
            let _ = tx.send(work_areas_on_main(main, display));
        }
    });
    rx.recv_timeout(timeout)
        .map_err(|_| CaptureError::Timeout("reading macOS work areas"))
}

fn work_areas_on_main(main: MainThreadMarker, display: Option<u32>) -> Vec<Rect> {
    let screens = NSScreen::screens(main);
    let key = NSString::from_str("NSScreenNumber");
    let primary_height = screens
        .firstObject()
        .map_or(0.0, |screen| screen.frame().size.height);
    screens
        .iter()
        .filter(|screen| {
            let id = screen_number(screen, &key);
            match display {
                Some(display) => id == Some(display),
                None => id.is_none_or(|id| !virtual_display::is_hidden_display(id)),
            }
        })
        .map(|screen| {
            let frame = screen.visibleFrame();
            Rect {
                x: frame.origin.x.round() as i32,
                y: (primary_height - frame.origin.y - frame.size.height).round() as i32,
                width: frame.size.width.floor() as u32,
                height: frame.size.height.floor() as u32,
            }
        })
        .collect()
}

pub(super) fn application_icon(path: &std::path::Path) -> Option<Vec<u8>> {
    objc2::rc::autoreleasepool(|_| {
        let file = NSString::from_str(path.to_str()?);
        let image = NSWorkspace::sharedWorkspace().iconForFile(&file);
        let mut rect = CGRect::new(CGPoint::default(), CGSize::new(32.0, 32.0));
        // SAFETY: AppKit may adjust this local rectangle when choosing a representation.
        let image = unsafe { image.CGImageForProposedRect_context_hints(&mut rect, None, None) }?;
        rgba_image(&image, 32, 32).ok()
    })
}

fn rgba_image(image: &CGImage, width: usize, height: usize) -> Result<Vec<u8>> {
    let mut rgba = vec![0_u8; width * height * 4];
    let color_space = CGColorSpace::new_device_rgb()
        .ok_or_else(|| CaptureError::Platform("RGB color space unavailable".into()))?;
    // SAFETY: The allocation lives longer than the bitmap context and has the specified
    // dimensions and pitch. Big-endian component order plus premultiplied-last is RGBA.
    let context = unsafe {
        CGBitmapContextCreate(
            rgba.as_mut_ptr().cast(),
            width,
            height,
            8,
            width * 4,
            Some(&color_space),
            CGImageAlphaInfo::PremultipliedLast.0 | CGImageByteOrderInfo::Order32Big.0,
        )
    }
    .ok_or_else(|| CaptureError::Platform("RGBA bitmap context unavailable".into()))?;
    CGContext::draw_image(
        Some(&context),
        CGRect::new(CGPoint::default(), CGSize::new(width as f64, height as f64)),
        Some(image),
    );
    drop(context);
    for pixel in rgba.chunks_exact_mut(4) {
        let alpha = u32::from(pixel[3]);
        if alpha != 0 {
            for channel in &mut pixel[..3] {
                *channel = ((u32::from(*channel) * 255 + alpha / 2) / alpha).min(255) as u8;
            }
        }
    }
    Ok(rgba)
}

fn shareable_content() -> Result<Retained<SCShareableContent>> {
    shareable_content::fresh(CALLBACK_TIMEOUT)
}

fn change_stream_state(stream: &SCStream, start: bool) -> mpsc::Receiver<Result<()>> {
    let (sender, receiver) = mpsc::sync_channel(1);
    let callback = RcBlock::new(move |error: *mut NSError| {
        // SAFETY: NSError, when nonnull, is live during the callback.
        let error =
            unsafe { error.as_ref() }.map(|error| CaptureError::Platform(error.to_string()));
        let _ = sender.send(error.map_or(Ok(()), Err));
    });
    // SAFETY: SCStream copies the completion block. No locks are held while waiting.
    unsafe {
        if start {
            stream.startCaptureWithCompletionHandler(Some(&callback));
        } else {
            stream.stopCaptureWithCompletionHandler(Some(&callback));
        }
    }
    receiver
}

fn wait_for_stream_state(receiver: mpsc::Receiver<Result<()>>) -> Result<()> {
    receiver
        .recv_timeout(CALLBACK_TIMEOUT)
        .map_err(|_| CaptureError::Timeout("changing stream state"))?
}

struct OutputState {
    frames: Mutex<OutputFrames>,
    format: PixelFormat,
    match_diagnostics: Option<match_capture::Diagnostics>,
    app_window: Option<Arc<Mutex<app_window::Regions>>>,
    desktop: Option<desktop::NativeDesktop>,
}

struct OutputFrames {
    sender: Option<FrameSender>,
    resize: Option<DisplayResize>,
    stopped: bool,
}

struct DisplayResize {
    size: (u32, u32),
    requested: Instant,
    first: tokio::sync::oneshot::Sender<Frame>,
}

define_class!(
    // SAFETY: NSObject has no additional subclassing requirements; fields are synchronized.
    #[unsafe(super = NSObject)]
    #[name = "KDCaptureStreamOutput"]
    #[ivars = OutputState]
    struct Output;

    // SAFETY: NSObjectProtocol imposes no additional requirements.
    unsafe impl NSObjectProtocol for Output {}

    // SAFETY: Method signatures match the framework protocol; buffers are copied or leased.
    unsafe impl SCStreamOutput for Output {
        #[unsafe(method(stream:didOutputSampleBuffer:ofType:))]
        fn did_output(&self, stream: &SCStream, sample: &CMSampleBuffer, kind: SCStreamOutputType) {
            if kind != SCStreamOutputType::Screen {
                return;
            }
            if let Some(regions) = &self.ivars().app_window {
                app_window::publish_frame(self, regions, sample);
                return;
            }
            let leases = self.ivars().desktop.as_ref().and_then(|desktop| {
                let demand = self.ivars().frames.lock().ok()?.sender.as_ref()?.demand();
                desktop.leases(stream, demand)
            });
            let frame = screen_frame(sample, self.ivars().format, leases);
            if let Some(diagnostics) = &self.ivars().match_diagnostics {
                diagnostics.record(sample, frame.as_ref().ok().and_then(Option::as_ref));
            }
            match frame {
                Ok(Some(frame)) => self.publish(frame),
                Ok(None) => {}
                Err(error) => {
                    tracing::error!(%error, "screen frame processing failed");
                    self.close(None);
                }
            }
        }
    }

    // SAFETY: The error callback signature matches SCStreamDelegate.
    unsafe impl SCStreamDelegate for Output {
        #[unsafe(method(stream:didStopWithError:))]
        fn did_stop(&self, _stream: &SCStream, error: &NSError) {
            // SAFETY: This is the framework's static error domain string.
            let user_stopped = error
                .domain()
                .isEqualToString(unsafe { SCStreamErrorDomain })
                && matches!(
                    SCStreamErrorCode(error.code()),
                    SCStreamErrorCode::UserStopped | SCStreamErrorCode::UserDeclined
                );
            let failure = if user_stopped {
                Some(CaptureError::PermissionDenied)
            } else {
                self.ivars()
                    .app_window
                    .as_ref()
                    .map(|_| CaptureError::Platform(error.to_string()))
            };
            if self.mark_stopped(failure) {
                tracing::error!(code = error.code(), %error, "screen capture stopped");
            }
        }
    }
);

impl Output {
    fn new(
        sender: FrameSender,
        format: PixelFormat,
        match_diagnostics: Option<match_capture::Diagnostics>,
        app_window: Option<Arc<Mutex<app_window::Regions>>>,
        desktop: Option<desktop::NativeDesktop>,
    ) -> Retained<Self> {
        let this = Self::alloc().set_ivars(OutputState {
            frames: Mutex::new(OutputFrames {
                sender: Some(sender),
                resize: None,
                stopped: false,
            }),
            format,
            match_diagnostics,
            app_window,
            desktop,
        });
        // SAFETY: NSObject init is called once after initializing Rust ivars.
        unsafe { msg_send![super(this), init] }
    }

    fn publish(&self, frame: Frame) {
        self.publish_layout(frame, 0);
    }

    fn publish_layout(&self, frame: Frame, generation: u64) {
        if let Ok(mut frames) = self.ivars().frames.lock() {
            if frames.resize.as_ref().is_some_and(|resize| {
                resize.size == (frame.width, frame.height) && frame.timestamp >= resize.requested
            }) && let Some(resize) = frames.resize.take()
            {
                let _ = resize.first.send(frame.clone());
            }
            if let Some(sender) = &frames.sender {
                sender.send_with_layout(frame, generation);
            }
        }
    }

    fn is_open(&self) -> bool {
        self.ivars()
            .frames
            .lock()
            .is_ok_and(|frames| frames.sender.is_some())
    }

    fn close(&self, error: Option<CaptureError>) {
        if let Some(diagnostics) = &self.ivars().match_diagnostics {
            diagnostics.finish();
        }
        if let Ok(mut frames) = self.ivars().frames.lock() {
            frames.resize.take();
            if let Some(sender) = frames.sender.take()
                && let Some(error) = error
            {
                sender.fail(error);
            }
        }
    }

    // The stop request and the delegate callback both belong to this stream.
    fn mark_stopped(&self, error: Option<CaptureError>) -> bool {
        let first = {
            let mut frames = self.ivars().frames.lock().expect("capture output");
            !std::mem::replace(&mut frames.stopped, true)
        };
        if first {
            self.close(error);
        }
        first
    }
}

fn stop_stream(stream: &SCStream, output: &Output) -> Result<()> {
    if output.mark_stopped(None) {
        wait_for_stream_state(change_stream_state(stream, false))?;
    }
    Ok(())
}

struct Session {
    display_stream: Option<annotation_filter::DisplayStream>,
    stream: Retained<SCStream>,
    output: Retained<Output>,
    app_window: Option<app_window::Capture>,
    _queue: DispatchRetained<DispatchQueue>,
}

impl Drop for Session {
    fn drop(&mut self) {
        if self.display_stream.is_some() {
            let _ = self.stop();
        } else if self.output.mark_stopped(None) {
            // SAFETY: The stream remains owned for this asynchronous stop request.
            unsafe {
                self.stream.stopCaptureWithCompletionHandler(None);
            }
        }
    }
}

#[derive(Default)]
pub(super) struct MacCapturer {
    session: Option<Session>,
    window_worker: Option<app_window::Worker>,
    app_view_content_ready: Option<Instant>,
}

fn matches_window(item: &SCWindow, target: WindowTarget) -> bool {
    // SAFETY: The window and application originate from a retained snapshot.
    unsafe {
        u64::from(item.windowID()) == target.id
            && !annotation_filter::is_excluded(target.id)
            && item
                .owningApplication()
                .is_some_and(|app| target.owner_pid == application_pid(&app))
    }
}

fn application_pid(app: &SCRunningApplication) -> u32 {
    // SAFETY: processID is the pid_t property of a retained SCRunningApplication.
    let pid: i32 = unsafe { msg_send![app, processID] };
    pid as u32
}

pub(super) fn visible_windows() -> Result<Vec<WindowTarget>> {
    let windows = desktop::window_list(CGWindowListOption::OptionOnScreenOnly)?;
    Ok(windows
        .iter()
        .filter_map(|window| {
            let number = |key| window.get(key)?.downcast::<CFNumber>().ok()?.as_i64();
            // SAFETY: These keys are constant Core Graphics strings.
            let (id, pid) = unsafe { (number(kCGWindowNumber)?, number(kCGWindowOwnerPID)?) };
            Some(WindowTarget {
                id: u64::try_from(id).ok()?,
                owner_pid: u32::try_from(pid).ok()?,
            })
        })
        .collect())
}

impl Capturer for MacCapturer {
    fn app_view_display_info(&self, display: u32) -> Result<DisplayInfo> {
        if !virtual_display::is_app_view_display(display) {
            return Err(CaptureError::DisplayNotFound(display.to_string()));
        }
        display_info(display)
    }

    fn display_capture_factory(&self) -> Option<crate::DisplayCaptureFactory> {
        Some(Box::new(|| Box::<Self>::default()))
    }

    fn display_inventory_factory(&self) -> Option<crate::DisplayCaptureFactory> {
        self.display_capture_factory()
    }

    fn app_view_capture_factory(&self) -> Option<crate::DisplayCaptureFactory> {
        self.display_capture_factory()
    }

    fn app_view_content_ready(&self) -> Option<Instant> {
        self.app_view_content_ready
    }

    fn displays(&self) -> Result<Vec<DisplayInfo>> {
        enumerate_displays()
    }

    fn virtual_display_kind(&self, display_id: &str) -> Option<VirtualDisplayKind> {
        active_display_ids().ok()?.into_iter().find_map(|id| {
            let kind = virtual_display::kind(id)?;
            (native_display_id(id).ok()? == display_id).then_some(kind)
        })
    }

    fn independent_display_capturer(&self) -> Option<Box<dyn Capturer>> {
        Some(Box::<Self>::default())
    }

    fn start(&mut self, display_id: &str, mut options: CaptureOptions) -> Result<FrameReceiver> {
        options.validate()?;
        self.stop()?;
        if permission_status() != PermissionStatus::Granted {
            return Err(CaptureError::PermissionDenied);
        }
        let content = shareable_content()?;
        // SAFETY: The immutable snapshot and display objects are retained throughout setup.
        let display = unsafe { content.displays() }
            .into_iter()
            .find(|display| {
                // SAFETY: The snapshot contains valid SCDisplay objects.
                let id = unsafe { display.displayID() };
                !virtual_display::is_hidden_display(id)
                    && display_info(id).is_ok_and(|info| info.id == display_id)
            })
            .ok_or_else(|| CaptureError::DisplayNotFound(display_id.into()))?;
        // SAFETY: display is a live SCDisplay from the current snapshot.
        let cg_id = unsafe { display.displayID() };
        let info = display_info(cg_id)?;
        let desktop = (info.is_primary && virtual_display::kind(cg_id).is_none()).then(|| {
            options.target_fps = options.target_fps.min(120);
            desktop::NativeDesktop::new(cg_id, (info.width, info.height), options)
        });
        let config = stream_configuration(info.width as usize, info.height as usize, options);
        if desktop.is_some() {
            // SAFETY: The queue depth is within ScreenCaptureKit's supported range.
            unsafe { config.setQueueDepth(desktop::NATIVE_QUEUE_DEPTH as isize) };
        }
        let match_diagnostics = virtual_display::take_match_capture_diagnostics(cg_id).then(|| {
            let excluded = annotation_filter::registry().exclusions(&display).count();
            match_capture::Diagnostics::new(cg_id, &display, &info, excluded)
        });
        let (sender, frames) = frame_channel();
        let output = Output::new(
            sender,
            options.preferred_format,
            match_diagnostics,
            None,
            desktop,
        );
        let starting = Arc::new(Mutex::new(()));
        let _starting = starting.lock().expect("display capture startup");
        let (session, started) = {
            let mut registry = annotation_filter::registry();
            if virtual_display::is_releasing(cg_id) {
                return Err(CaptureError::DisplayNotFound(display_id.into()));
            }
            let filter = registry.filter(&display);
            let mut session = Session::new(&filter, &config, output)?;
            session.display_stream = Some(registry.add(
                display,
                session.stream.clone(),
                session.output.clone(),
                starting.clone(),
            ));
            // Submit start before an exclusion worker can update the newly registered stream.
            let started = change_stream_state(&session.stream, true);
            (session, started)
        };
        let started = wait_for_stream_state(started);
        drop(_starting);
        started?;
        self.session = Some(session);
        Ok(frames)
    }

    fn update_display_size(
        &mut self,
        size: (u32, u32),
        options: CaptureOptions,
    ) -> Result<tokio::sync::oneshot::Receiver<Frame>> {
        let session = self
            .session
            .as_ref()
            .filter(|session| session.display_stream.is_some())
            .ok_or(CaptureError::Unsupported)?;
        let (first, ready) = tokio::sync::oneshot::channel();
        {
            let mut frames = session
                .output
                .ivars()
                .frames
                .lock()
                .expect("capture output");
            if frames.sender.is_none() {
                return Err(CaptureError::Platform("display stream ended".into()));
            }
            frames.resize = Some(DisplayResize {
                size,
                requested: Instant::now(),
                first,
            });
        }
        // The unset source rectangle captures the entire display in its new logical bounds.
        if let Some(desktop) = &session.output.ivars().desktop {
            desktop.resize(&session.stream, size, options);
            return Ok(ready);
        }
        let config = stream_configuration(size.0 as usize, size.1 as usize, options);
        let callback = RcBlock::new(|error: *mut NSError| {
            // SAFETY: The framework owns the error during the callback, or passes null.
            if let Some(error) = unsafe { error.as_ref() } {
                tracing::debug!(%error, "could not update display stream configuration");
            }
        });
        // SAFETY: ScreenCaptureKit retains the configuration and copies the block.
        unsafe {
            session
                .stream
                .updateConfiguration_completionHandler(&config, Some(&callback));
        }
        Ok(ready)
    }

    fn start_virtual_workspace(
        &mut self,
        display_id: u32,
        target: WindowTarget,
        options: CaptureOptions,
    ) -> Result<FrameReceiver> {
        options.validate()?;
        self.stop()?;
        if permission_status() != PermissionStatus::Granted {
            return Err(CaptureError::PermissionDenied);
        }
        if annotation_filter::is_excluded(target.id) {
            return Err(CaptureError::WindowNotFound);
        }
        if !virtual_display::is_workspace_display(display_id) {
            return Err(CaptureError::DisplayNotFound(display_id.to_string()));
        }
        let content = shareable_content()?;
        // SAFETY: All objects originate from the current ScreenCaptureKit snapshot.
        let (display, window) = unsafe {
            let display = content
                .displays()
                .into_iter()
                .find(|item| item.displayID() == display_id)
                .ok_or_else(|| CaptureError::DisplayNotFound(display_id.to_string()))?;
            let window = content
                .windows()
                .into_iter()
                .find(|item| matches_window(item, target))
                .ok_or(CaptureError::WindowNotFound)?;
            (display, window)
        };
        let info = display_info(display_id)?;
        // SAFETY: The display and included window are retained snapshot objects.
        let filter = unsafe {
            SCContentFilter::initWithDisplay_includingWindows(
                SCContentFilter::alloc(),
                &display,
                &NSArray::from_retained_slice(&[window]),
            )
        };
        self.start_filter(
            &filter,
            info.width as usize,
            info.height as usize,
            options,
            false,
        )
    }

    fn start_application_on_display(
        &mut self,
        display_id: u32,
        pid: u32,
        options: CaptureOptions,
    ) -> Result<FrameReceiver> {
        options.validate()?;
        if pid == 0 || pid > i32::MAX as u32 || pid == std::process::id() {
            return Err(CaptureError::InvalidInput(
                "application capture requires a different process's PID".into(),
            ));
        }
        self.stop()?;
        if permission_status() != PermissionStatus::Granted {
            return Err(CaptureError::PermissionDenied);
        }
        let info = display_info(display_id)?;
        if !virtual_display::is_app_view_display(display_id) {
            // Application capture on an ordinary display retains the inclusion filter.
            let content = shareable_content()?;
            // SAFETY: The filter retains the objects from this ScreenCaptureKit snapshot.
            let filter = unsafe {
                let display = content
                    .displays()
                    .into_iter()
                    .find(|display| display.displayID() == display_id)
                    .ok_or_else(|| CaptureError::DisplayNotFound(display_id.to_string()))?;
                let app = content
                    .applications()
                    .into_iter()
                    .find(|app| application_pid(app) == pid)
                    .ok_or(CaptureError::WindowNotFound)?;
                annotation_filter::registry().application_filter(
                    &display,
                    app,
                    pid,
                    &content.windows(),
                    &[],
                )
            };
            let content_ready = Instant::now();
            let frames = self.start_filter(
                &filter,
                info.width as usize,
                info.height as usize,
                options,
                false,
            )?;
            self.app_view_content_ready = Some(content_ready);
            return Ok(frames);
        }
        self.start_app_view_region(
            app_window::Region::Application {
                display: display_id,
                pid,
                pixels: (info.width, info.height),
            },
            options,
        )
    }

    fn start_app_window(
        &mut self,
        region: &AppWindowCapture,
        options: CaptureOptions,
    ) -> Result<FrameReceiver> {
        self.stop()?;
        if region.windows.is_empty() {
            return Err(CaptureError::WindowNotFound);
        }
        self.start_app_view_region(app_window::Region::Window(region.clone()), options)
    }

    fn update_app_window(&mut self, region: &AppWindowCapture) -> Result<()> {
        self.window_worker
            .as_ref()
            .ok_or(CaptureError::WindowNotFound)?
            .update(region.clone())
    }

    fn start_app_stage(
        &mut self,
        stage: &crate::AppStageCapture,
        options: CaptureOptions,
    ) -> Result<FrameReceiver> {
        self.stop()?;
        self.start_app_view_region(app_window::Region::Stage(stage.clone()), options)
    }

    fn update_app_stage(&mut self, stage: &crate::AppStageCapture) -> Result<()> {
        self.window_worker
            .as_ref()
            .ok_or(CaptureError::WindowNotFound)?
            .update(app_window::Region::Stage(stage.clone()))
    }

    fn start_window(
        &mut self,
        target: WindowTarget,
        options: CaptureOptions,
    ) -> Result<FrameReceiver> {
        options.validate()?;
        if annotation_filter::is_excluded(target.id) {
            return Err(CaptureError::WindowNotFound);
        }
        if permission_status() != PermissionStatus::Granted {
            return Err(CaptureError::PermissionDenied);
        }
        let content = shareable_content()?;
        // SAFETY: All objects originate from the retained ScreenCaptureKit snapshot.
        let window = unsafe { content.windows() }
            .iter()
            .find(|item| matches_window(item, target))
            .ok_or(CaptureError::WindowNotFound)?;
        let (filter, bounds) = unsafe {
            (
                SCContentFilter::initWithDesktopIndependentWindow(
                    SCContentFilter::alloc(),
                    &window,
                ),
                window.frame(),
            )
        };
        let (size, scale) = if objc2::available!(macos = 14.0) {
            // SAFETY: These properties are available from macOS 14 and the filter is live.
            unsafe {
                (
                    filter.contentRect().size,
                    f64::from(filter.pointPixelScale()),
                )
            }
        } else {
            let overlap = |display: &DisplayInfo| {
                let width = display.width as f64 / display.scale_factor;
                let height = display.height as f64 / display.scale_factor;
                ((bounds.origin.x + bounds.size.width).min(display.position_points.x + width)
                    - bounds.origin.x.max(display.position_points.x))
                .max(0.0)
                    * ((bounds.origin.y + bounds.size.height)
                        .min(display.position_points.y + height)
                        - bounds.origin.y.max(display.position_points.y))
                    .max(0.0)
            };
            let scale = enumerate_displays()?
                .iter()
                .max_by(|a, b| overlap(a).total_cmp(&overlap(b)))
                .map_or(1.0, |display| display.scale_factor);
            (bounds.size, scale)
        };
        let (width, height) = (
            (size.width * scale).round() as usize,
            (size.height * scale).round() as usize,
        );
        if width == 0
            || height == 0
            || width > 16383
            || height > 16383
            || width * height > 33_554_432
        {
            return Err(CaptureError::InvalidInput(
                "window capture dimensions".into(),
            ));
        }
        self.start_filter(&filter, width, height, options, true)
    }

    fn stop(&mut self) -> Result<()> {
        self.app_view_content_ready = None;
        if let Some(worker) = self.window_worker.take() {
            worker.stop()?;
        }
        if let Some(mut session) = self.session.take() {
            session.stop()?;
        }
        Ok(())
    }
}

impl MacCapturer {
    fn start_app_view_region(
        &mut self,
        region: app_window::Region,
        options: CaptureOptions,
    ) -> Result<FrameReceiver> {
        let (worker, frames, content_ready) =
            app_window::Worker::start(region, options, Instant::now())?;
        self.window_worker = Some(worker);
        self.app_view_content_ready = Some(content_ready);
        Ok(frames)
    }

    fn start_filter(
        &mut self,
        filter: &SCContentFilter,
        width: usize,
        height: usize,
        options: CaptureOptions,
        window: bool,
    ) -> Result<FrameReceiver> {
        let config = stream_configuration(width, height, options);
        if window && objc2::available!(macos = 14.0) {
            // SAFETY: These configuration options are available from macOS 14.
            unsafe {
                config.setIgnoreShadowsSingleWindow(true);
                config.setIgnoreGlobalClipSingleWindow(true);
                config.setCaptureResolution(SCCaptureResolutionType::Best);
            }
        }
        let (sender, receiver) = frame_channel();
        self.start_stream(
            filter,
            &config,
            Output::new(sender, options.preferred_format, None, None, None),
        )?;
        Ok(receiver)
    }

    fn start_stream(
        &mut self,
        filter: &SCContentFilter,
        config: &SCStreamConfiguration,
        output: Retained<Output>,
    ) -> Result<()> {
        self.stop()?;
        let session = Session::new(filter, config, output)?;
        wait_for_stream_state(change_stream_state(&session.stream, true))?;
        self.session = Some(session);
        Ok(())
    }
}

impl Session {
    fn stop(&mut self) -> Result<()> {
        let result = {
            let _lifecycle = self
                .display_stream
                .as_ref()
                .map(|registration| registration.lock());
            stop_stream(&self.stream, &self.output)
        };
        self.display_stream.take();
        result
    }

    fn new(
        filter: &SCContentFilter,
        config: &SCStreamConfiguration,
        output: Retained<Output>,
    ) -> Result<Self> {
        let queue = DispatchQueue::new("capture.frames", None);
        // SAFETY: All Objective-C arguments have the documented types and outlive setup.
        let stream = unsafe {
            let stream = SCStream::initWithFilter_configuration_delegate(
                SCStream::alloc(),
                filter,
                config,
                Some(ProtocolObject::from_ref(&*output)),
            );
            stream
                .addStreamOutput_type_sampleHandlerQueue_error(
                    ProtocolObject::from_ref(&*output),
                    SCStreamOutputType::Screen,
                    Some(&queue),
                )
                .map_err(|error| CaptureError::Platform(error.to_string()))?;
            stream
        };
        Ok(Self {
            display_stream: None,
            stream,
            output,
            app_window: None,
            _queue: queue,
        })
    }
}

fn stream_configuration(
    width: usize,
    height: usize,
    options: CaptureOptions,
) -> Retained<SCStreamConfiguration> {
    // SAFETY: The caller supplies validated dimensions and frame rate.
    unsafe {
        let config = SCStreamConfiguration::new();
        config.setWidth(width);
        config.setHeight(height);
        config.setMinimumFrameInterval(CMTime::new(1, options.target_fps as i32));
        config.setQueueDepth(3);
        config.setShowsCursor(options.show_cursor);
        config.setPixelFormat(match options.preferred_format {
            PixelFormat::Bgra => kCVPixelFormatType_32BGRA,
            PixelFormat::Nv12 | PixelFormat::I420 => {
                kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            }
        });
        config.setColorMatrix(kCGDisplayStreamYCbCrMatrix_ITU_R_709_2);
        config
    }
}

struct PixelLock<'a>(&'a CVPixelBuffer);
impl Drop for PixelLock<'_> {
    fn drop(&mut self) {
        // SAFETY: A successful read lock is paired with this unlock, including error paths.
        unsafe {
            CVPixelBufferUnlockBaseAddress(self.0, CVPixelBufferLockFlags::ReadOnly);
        }
    }
}

fn attachments(sample: &CMSampleBuffer) -> Option<Retained<NSDictionary<NSString, AnyObject>>> {
    // SAFETY: ScreenCaptureKit attaches dictionaries to the first screen sample.
    unsafe {
        let array = sample.sample_attachments_array(false)?;
        if array.count() == 0 {
            return None;
        }
        Retained::retain(array.value_at_index(0) as *mut NSDictionary<NSString, AnyObject>)
    }
}

fn frame_status(metadata: &NSDictionary<NSString, AnyObject>) -> Option<isize> {
    // SAFETY: The key is initialized by ScreenCaptureKit.
    metadata
        .objectForKey(unsafe { SCStreamFrameInfoStatus })?
        .downcast_ref::<NSNumber>()
        .map(NSNumber::integerValue)
}

fn dirty_rects(
    metadata: &NSDictionary<NSString, AnyObject>,
    width: u32,
    height: u32,
) -> Option<Vec<Rect>> {
    // SAFETY: The exported key is initialized by the linked framework.
    let values = metadata.objectForKey(unsafe { SCStreamFrameInfoDirtyRects })?;
    let values = values.downcast_ref::<NSArray<AnyObject>>()?;
    let mut rects = Vec::with_capacity(values.len());
    for value in values {
        let rect = if let Some(value) = value.downcast_ref::<NSValue>() {
            // SAFETY: Dirty-rectangle NSValues contain CGRects supplied by the framework.
            unsafe { value.rectValue() }
        } else if let Some(value) = value.downcast_ref::<NSDictionary>() {
            let mut rect = CGRect::default();
            // SAFETY: NSDictionary is toll-free bridged to CFDictionary; CGRect's
            // dictionary representation contains numeric geometry and rect is writable.
            if !unsafe {
                CGRectMakeWithDictionaryRepresentation(
                    Some(&*(value as *const _ as *const CFDictionary)),
                    &mut rect,
                )
            } {
                return None;
            }
            rect
        } else {
            return None;
        };
        let x = rect.origin.x.floor();
        let y = rect.origin.y.floor();
        rects.push(Rect {
            x: x as i32,
            y: y as i32,
            width: ((rect.origin.x + rect.size.width).ceil() - x).max(0.0) as u32,
            height: ((rect.origin.y + rect.size.height).ceil() - y).max(0.0) as u32,
        });
    }
    Some(merge_dirty_rects(rects, width, height))
}

fn copy_frame(sample: &CMSampleBuffer, preference: PixelFormat) -> Result<Option<Frame>> {
    screen_frame(sample, preference, None)
}

fn screen_frame(
    sample: &CMSampleBuffer,
    preference: PixelFormat,
    leases: Option<&Arc<tokio::sync::Semaphore>>,
) -> Result<Option<Frame>> {
    let timestamp = Instant::now();
    let metadata = attachments(sample);
    if metadata
        .as_deref()
        .and_then(frame_status)
        .is_some_and(|status| status != SCFrameStatus::Complete.0)
    {
        return Ok(None);
    }
    // SAFETY: The sample buffer is borrowed from the callback and valid until return.
    let Some(buffer) = (unsafe { sample.image_buffer() }) else {
        return Ok(None);
    };
    let width = CVPixelBufferGetWidth(&buffer);
    let height = CVPixelBufferGetHeight(&buffer);
    let code = CVPixelBufferGetPixelFormatType(&buffer);
    let format = if code == kCVPixelFormatType_32BGRA {
        PixelFormat::Bgra
    } else if code == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange {
        PixelFormat::Nv12
    } else {
        return Err(CaptureError::Platform(format!(
            "unexpected pixel format: {code:#x}"
        )));
    };
    let stride = if format == PixelFormat::Bgra {
        width * 4
    } else {
        width.div_ceil(2) * 2
    };
    let mut frame = CpuFrame {
        width: width as u32,
        height: height as u32,
        stride,
        format,
        data: Bytes::new(),
        timestamp,
        dirty_rects: metadata
            .as_ref()
            .and_then(|value| dirty_rects(value, width as u32, height as u32)),
    };
    if format == PixelFormat::Nv12
        && let Some(leases) = leases
        && let Some(surface) = CVPixelBufferGetIOSurface(Some(&buffer))
        && let Ok(slot) = leases.clone().try_acquire_owned()
    {
        frame.stride = CVPixelBufferGetBytesPerRowOfPlane(&buffer, 0);
        // SAFETY: This is a complete ScreenCaptureKit frame. Retaining the pixel
        // buffer and pinning its IOSurface prevents reuse until the last consumer drops it.
        let buffer = unsafe { MacPixelBuffer::with_capture_slot(buffer, surface, slot) };
        return Ok(Some(Frame {
            cpu: frame,
            native: Some(NativeFrame::Macos(buffer)),
        }));
    }
    // SAFETY: Screen samples contain CVPixelBuffer objects (CVImageBuffer is its alias).
    let code = unsafe { CVPixelBufferLockBaseAddress(&buffer, CVPixelBufferLockFlags::ReadOnly) };
    if code != 0 {
        return Err(CaptureError::Platform(format!("pixel buffer lock: {code}")));
    }
    let _lock = PixelLock(&buffer);
    let size = stride
        * (height
            + if format == PixelFormat::Nv12 {
                height.div_ceil(2)
            } else {
                0
            });
    let mut data = vec![0; size];
    for plane in 0..if format == PixelFormat::Bgra { 1 } else { 2 } {
        let (address, pitch, rows, row_bytes, offset) = if format == PixelFormat::Bgra {
            (
                CVPixelBufferGetBaseAddress(&buffer),
                CVPixelBufferGetBytesPerRow(&buffer),
                height,
                width * 4,
                0,
            )
        } else {
            (
                CVPixelBufferGetBaseAddressOfPlane(&buffer, plane),
                CVPixelBufferGetBytesPerRowOfPlane(&buffer, plane),
                if plane == 0 {
                    height
                } else {
                    height.div_ceil(2)
                },
                if plane == 0 { width } else { stride },
                if plane == 0 { 0 } else { stride * height },
            )
        };
        if address.is_null() || pitch < row_bytes {
            return Err(CaptureError::Platform("invalid pixel plane".into()));
        }
        for row in 0..rows {
            // SAFETY: The locked plane has rows rows of at least row_bytes bytes;
            // destination rows are disjoint and contained in the allocated buffer.
            unsafe {
                std::ptr::copy_nonoverlapping(
                    address.cast::<u8>().add(row * pitch),
                    data.as_mut_ptr().add(offset + row * stride),
                    row_bytes,
                );
            }
        }
    }
    frame.data = data.into();
    Ok(Some(
        if preference == PixelFormat::I420 {
            frame.converted(PixelFormat::I420)?
        } else {
            frame
        }
        .into(),
    ))
}

pub(super) struct MacCursorSource;

impl CursorSource for MacCursorSource {
    fn poll(&mut self) -> Result<CursorState> {
        if let Some(main) = MainThreadMarker::new() {
            return Self::poll_on_main(main);
        }
        let (done, state) = mpsc::sync_channel(1);
        match_recovery::dispatch_macos_main(move || {
            let main = MainThreadMarker::new().expect("AppKit queue");
            let _ = done.send(Self::poll_on_main(main));
        });
        state
            .recv_timeout(CALLBACK_TIMEOUT)
            .map_err(|_| CaptureError::Timeout("reading the macOS cursor"))?
    }
}

impl MacCursorSource {
    fn poll_on_main(main: MainThreadMarker) -> Result<CursorState> {
        let shape = cursor_shape(main)?;
        let position = cursor_location()?;
        let (position_pixels, display_id) =
            with_display_inventory(true, |displays| cursor_display(position, displays))?;
        Ok(CursorState {
            shape,
            position_pixels,
            position_points: position,
            display_id,
            visible: cursor_visible(),
        })
    }
}

fn cursor_shape(_main: MainThreadMarker) -> Result<CursorShape> {
    // This public API remains the only system-wide cursor bitmap source in AppKit.
    #[allow(deprecated)]
    let cursor = NSCursor::currentSystemCursor()
        .ok_or_else(|| CaptureError::Platform("system cursor unavailable".into()))?;
    let image = cursor.image();
    // SAFETY: Null requests the image's default rectangle; no context or hint pointers are supplied.
    let cg_image =
        unsafe { image.CGImageForProposedRect_context_hints(std::ptr::null_mut(), None, None) }
            .ok_or_else(|| CaptureError::Platform("cursor image unavailable".into()))?;
    let width = CGImage::width(Some(&cg_image));
    let height = CGImage::height(Some(&cg_image));
    let rgba = rgba_image(&cg_image, width, height)?;
    let size = image.size();
    let hotspot = cursor.hotSpot();
    Ok(CursorShape::new(
        width as u32,
        height as u32,
        Point {
            x: (hotspot.x * width as f64 / size.width).round() as i32,
            y: (hotspot.y * height as f64 / size.height).round() as i32,
        },
        rgba.into(),
    ))
}

fn cursor_location() -> Result<LogicalPoint> {
    let event = CGEvent::new(None)
        .ok_or_else(|| CaptureError::Platform("cursor event unavailable".into()))?;
    let position = CGEvent::location(Some(&event));
    Ok(LogicalPoint {
        x: position.x,
        y: position.y,
    })
}

fn cursor_display(position: LogicalPoint, displays: &[DisplayInfo]) -> (Point, Option<String>) {
    let display = displays.iter().find(|info| {
        position.x >= info.position_points.x
            && position.y >= info.position_points.y
            && position.x < info.position_points.x + f64::from(info.width) / info.scale_factor
            && position.y < info.position_points.y + f64::from(info.height) / info.scale_factor
    });
    if let Some(info) = display {
        let local = info.point_to_local_pixel(position);
        (
            Point {
                x: info.position_pixels.x + local.x,
                y: info.position_pixels.y + local.y,
            },
            Some(info.id.clone()),
        )
    } else {
        (
            Point {
                x: position.x.round() as i32,
                y: position.y.round() as i32,
            },
            None,
        )
    }
}

fn cursor_visible() -> bool {
    #[allow(deprecated)]
    CGCursorIsVisible()
}

const MOVING_SHAPE_INTERVAL: Duration = Duration::from_millis(30);
const IDLE_SHAPE_INTERVAL: Duration = Duration::from_millis(60);
const MOTION_WINDOW: Duration = Duration::from_millis(100);

#[derive(Default)]
struct CursorSampler {
    displays: DisplayInventory,
    shape: Option<CursorShape>,
    pending: Option<mpsc::Receiver<Result<CursorShape>>>,
    last_request: Option<Instant>,
    last_motion: Option<Instant>,
    last_position: Option<LogicalPoint>,
    was_visible: bool,
}

pub(super) fn shared_cursor() -> CursorReader {
    CursorReader::polling(|| {
        let mut sampler = CursorSampler::default();
        move || sampler.sample()
    })
}

impl CursorSampler {
    fn sample(&mut self) -> Result<Option<CursorState>> {
        let position = cursor_location()?;
        let visible = cursor_visible();
        if let Some(pending) = &self.pending {
            match pending.try_recv() {
                Ok(result) => {
                    self.pending = None;
                    if let Ok(shape) = result
                        && self.shape.as_ref().is_none_or(|last| last.id != shape.id)
                    {
                        self.shape = Some(shape);
                    }
                }
                Err(mpsc::TryRecvError::Disconnected) => self.pending = None,
                Err(mpsc::TryRecvError::Empty) => {}
            }
        }
        if self.shape_due(position, visible, Instant::now()) {
            let (done, shape) = mpsc::sync_channel(1);
            self.pending = Some(shape);
            tracing::trace!(target: "cursor_sampling", scheduled = true, "queued macOS cursor shape");
            match_recovery::dispatch_macos_main(move || {
                let started =
                    tracing::event_enabled!(target: "cursor_sampling", tracing::Level::TRACE)
                        .then(Instant::now);
                display_notifications_registered();
                let shape = cursor_shape(MainThreadMarker::new().expect("AppKit queue"));
                if let Some(started) = started {
                    tracing::trace!(target: "cursor_sampling", main_ns = started.elapsed().as_nanos() as u64,
                        succeeded = shape.is_ok(), "read macOS cursor shape");
                }
                let _ = done.send(shape);
            });
        }
        let Some(shape) = self.shape.clone() else {
            return Ok(None);
        };
        let (position_pixels, display_id) = self.display_at(position)?;
        Ok(Some(CursorState {
            shape,
            position_pixels,
            position_points: position,
            display_id,
            visible,
        }))
    }

    fn display_at(&mut self, position: LogicalPoint) -> Result<(Point, Option<String>)> {
        let use_cache = DISPLAY_NOTIFICATIONS_REGISTERED.get() == Some(&true);
        let generation = DISPLAY_GENERATION.load(Ordering::Relaxed);
        // Reuse any fresh layout from the host. Refresh on the sampler's own inventory
        // so that Quartz never holds the host's layout lock during a cursor read.
        if use_cache
            && let Ok(inventory) = DISPLAY_INVENTORY.try_lock()
            && let Some((seen, Ok(displays))) = &inventory.snapshot
            && *seen == generation
        {
            return Ok(cursor_display(position, displays));
        }
        let displays = self
            .displays
            .read(generation, use_cache, |unreadable| {
                read_display_inventory(unreadable, None)
            })
            .as_ref()
            .map_err(Clone::clone)?;
        Ok(cursor_display(position, displays))
    }

    fn shape_due(&mut self, position: LogicalPoint, visible: bool, now: Instant) -> bool {
        let moving = self
            .last_motion
            .is_some_and(|last| now - last < MOTION_WINDOW);
        let moved = self.last_position.is_some_and(|last| last != position);
        self.last_position = Some(position);
        if moved {
            self.last_motion = Some(now);
        }
        let just_shown = visible && !self.was_visible;
        self.was_visible = visible;
        let interval = if moved || moving {
            MOVING_SHAPE_INTERVAL
        } else {
            IDLE_SHAPE_INTERVAL
        };
        let due = self.pending.is_none()
            && (self.last_request.is_none_or(|last| now - last >= interval)
                || just_shown
                || (moved && !moving));
        if due {
            self.last_request = Some(now);
        }
        due
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::{cell::Cell, fmt::Debug, sync::Arc};
    use tracing::{
        Event, Level, Metadata, Subscriber,
        field::Field,
        span::{Attributes, Id, Record},
    };

    #[test]
    fn shape_sampling_slows_at_rest_and_resumes_on_movement_or_visibility() {
        let mut sampler = CursorSampler::default();
        let start = Instant::now();
        let at = |ms| start + Duration::from_millis(ms);
        let still = LogicalPoint::default();
        let moved = LogicalPoint { x: 1.0, y: 0.0 };
        assert!(sampler.shape_due(still, true, at(0)));
        assert!(!sampler.shape_due(still, true, at(50)));
        assert!(sampler.shape_due(still, true, at(67)));
        assert!(sampler.shape_due(moved, true, at(83)));
        assert!(!sampler.shape_due(moved, false, at(100)));
        assert!(sampler.shape_due(moved, true, at(105)));

        let (_done, pending) = mpsc::sync_channel(1);
        sampler.pending = Some(pending);
        assert!(!sampler.shape_due(moved, true, at(500)));
    }

    #[test]
    fn a_callback_after_intentional_stop_cannot_close_the_replacement_output() {
        with_platform_context(|| {
            let (sender, old_frames) = frame_channel();
            let old = Output::new(sender, PixelFormat::Bgra, None, None, None);
            let (sender, current_frames) = frame_channel();
            let current = Output::new(sender, PixelFormat::Bgra, None, None, None);
            assert!(old.mark_stopped(None));
            assert!(!old.mark_stopped(Some(CaptureError::PermissionDenied)));
            assert!(old_frames.is_closed());
            assert!(old_frames.terminal_error().is_none());
            assert!(!current_frames.is_closed());
            assert!(current.mark_stopped(Some(CaptureError::PermissionDenied)));
            assert!(matches!(
                current_frames.terminal_error(),
                Some(CaptureError::PermissionDenied)
            ));
        });
    }

    #[test]
    fn display_resize_probe_ignores_old_samples_and_wrong_sizes() {
        with_platform_context(|| {
            let (sender, _frames) = frame_channel();
            let output = Output::new(sender, PixelFormat::Bgra, None, None, None);
            let (first, mut received) = tokio::sync::oneshot::channel();
            let requested = Instant::now();
            output.ivars().frames.lock().unwrap().resize = Some(DisplayResize {
                size: (4, 2),
                requested,
                first,
            });
            let frame = |width: u32, timestamp| {
                CpuFrame {
                    width,
                    height: 2,
                    stride: width as usize * 4,
                    format: PixelFormat::Bgra,
                    data: vec![0; width as usize * 8].into(),
                    timestamp,
                    dirty_rects: None,
                }
                .into()
            };
            output.publish(frame(4, requested - Duration::from_millis(1)));
            output.publish(frame(2, requested));
            assert!(matches!(
                received.try_recv(),
                Err(tokio::sync::oneshot::error::TryRecvError::Empty)
            ));
            output.publish(frame(4, requested));
            assert_eq!(received.try_recv().unwrap().width, 4);
        });
    }

    fn test_display(id: u32, is_primary: bool, is_virtual: bool) -> DisplayInfo {
        DisplayInfo {
            id: id.to_string(),
            name: format!("Display {id}"),
            width: 1920,
            height: 1080,
            scale_factor: 1.0,
            position_points: LogicalPoint::default(),
            position_pixels: Point::default(),
            is_primary,
            is_virtual,
        }
    }

    #[test]
    fn screen_names_match_quartz_numbers_even_in_a_different_order() {
        let names = ScreenNames::from([
            (42, "虚拟 16:9".into()),
            (7, "Built-in Retina Display".into()),
        ]);
        assert_eq!(
            display_name(7, None, Some(&names)),
            "Built-in Retina Display"
        );
        assert_eq!(display_name(42, None, Some(&names)), "虚拟 16:9");
        assert_eq!(
            display_name(42, Some(VirtualDisplayKind::WindowMatch), Some(&names)),
            "Window Match"
        );
    }

    #[test]
    fn missing_screen_names_use_quartz_number() {
        let names = ScreenNames::from([(42, "  ".into())]);
        assert_eq!(display_name(7, None, Some(&names)), "Display 7");
        assert_eq!(display_name(42, None, Some(&names)), "Display 42");
        assert_eq!(display_name(42, None, None), "Display 42");
    }

    struct DisplayEvents(Arc<Mutex<Vec<(Level, String, String)>>>);

    impl Subscriber for DisplayEvents {
        fn enabled(&self, metadata: &Metadata<'_>) -> bool {
            matches!(*metadata.level(), Level::WARN | Level::INFO)
        }

        fn event(&self, event: &Event<'_>) {
            let mut entry = (*event.metadata().level(), String::new(), String::new());
            event.record(&mut |field: &Field, value: &dyn Debug| match field.name() {
                "display_id" => entry.1 = format!("{value:?}"),
                "error" => entry.2 = format!("{value:?}"),
                _ => {}
            });
            self.0.lock().unwrap().push(entry);
        }

        fn new_span(&self, _: &Attributes<'_>) -> Id {
            Id::from_u64(1)
        }
        fn record(&self, _: &Id, _: &Record<'_>) {}
        fn record_follows_from(&self, _: &Id, _: &Id) {}
        fn enter(&self, _: &Id) {}
        fn exit(&self, _: &Id) {}
    }

    #[test]
    fn every_session_lists_the_matched_display_with_other_visible_displays() {
        let physical = 1;
        let workspace = 2;
        let remote = 3;
        let matched = 4;
        let app_view = 5;
        let inventory = || {
            session_inventory(
                &mut BTreeSet::new(),
                &[physical, workspace, remote, matched, app_view],
                |id| id == workspace || id == app_view,
                |id| {
                    assert!(id != workspace && id != app_view);
                    Ok(test_display(
                        id,
                        id == matched,
                        id == remote || id == matched,
                    ))
                },
            )
            .unwrap()
        };
        let owner = inventory();
        let observer = inventory();
        assert_eq!(owner, observer);
        assert_eq!(
            observer
                .iter()
                .map(|info| info.id.as_str())
                .collect::<Vec<_>>(),
            ["1", "3", "4"]
        );
        assert!(observer[2].is_virtual && observer[2].is_primary);
    }

    #[test]
    fn unreadable_displays_are_skipped_and_log_only_on_transitions() {
        let events = Arc::new(Mutex::new(Vec::new()));
        let _subscriber = tracing::subscriber::set_default(DisplayEvents(events.clone()));
        let [unreadable, physical, matched, inactive, remote] = [1, 2, 3, 4, 5];
        let mut failures = BTreeSet::new();
        let mut scan = |uuid_available: bool| {
            session_inventory(
                &mut failures,
                &[unreadable, physical, matched, inactive, remote],
                |_| false,
                |id| {
                    let error = match id {
                        id if id == unreadable && !uuid_available => "display UUID unavailable",
                        id if id == matched => "display mode unavailable",
                        id if id == inactive => "display bounds unavailable",
                        _ => return Ok(test_display(id, id == physical, id == remote)),
                    };
                    Err(CaptureError::Platform(error.into()))
                },
            )
            .unwrap()
        };
        assert_eq!(
            scan(false),
            [
                test_display(physical, true, false),
                test_display(remote, false, true)
            ]
        );
        for (uuid_available, expected_logs) in [(false, 3), (true, 4), (false, 5)] {
            for _ in 0..5 {
                assert_eq!(
                    scan(uuid_available).len(),
                    if uuid_available { 3 } else { 2 }
                );
                assert_eq!(events.lock().unwrap().len(), expected_logs);
            }
        }
        assert_eq!(
            *events.lock().unwrap(),
            [
                (
                    Level::WARN,
                    unreadable.to_string(),
                    CaptureError::Platform("display UUID unavailable".into()).to_string()
                ),
                (
                    Level::WARN,
                    matched.to_string(),
                    CaptureError::Platform("display mode unavailable".into()).to_string()
                ),
                (
                    Level::WARN,
                    inactive.to_string(),
                    CaptureError::Platform("display bounds unavailable".into()).to_string()
                ),
                (Level::INFO, unreadable.to_string(), String::new()),
                (
                    Level::WARN,
                    unreadable.to_string(),
                    CaptureError::Platform("display UUID unavailable".into()).to_string()
                ),
            ]
        );
    }

    #[test]
    fn cursor_uses_one_inventory_per_display_configuration() {
        let mut inventory = DisplayInventory {
            unreadable: BTreeSet::new(),
            snapshot: None,
        };
        let queries = Cell::new(0);
        let enumerate = |_: &mut BTreeSet<u32>| {
            let count = queries.get() + 1;
            queries.set(count);
            Ok(vec![test_display(count, true, false)])
        };
        for generation in 0..2 {
            for _ in 0..60 {
                let displays = inventory
                    .read(generation, true, enumerate)
                    .as_ref()
                    .unwrap();
                assert_eq!(displays[0].id, (generation + 1).to_string());
            }
        }
        assert_eq!(queries.get(), 2);
        assert!(
            inventory
                .read(2, true, |_| Err(CaptureError::Unsupported))
                .is_err()
        );
        assert!(
            inventory
                .read(2, true, |_| panic!("repeated an unsuccessful query"))
                .is_err()
        );
        // The explicit inventory read also refreshes the cache if metadata recovered.
        assert_eq!(
            inventory.read(2, false, enumerate).as_ref().unwrap()[0].id,
            "3"
        );
        assert_eq!(
            inventory.read(2, true, enumerate).as_ref().unwrap()[0].id,
            "3"
        );
        assert_eq!(queries.get(), 3);
    }

    #[test]
    fn inventory_requires_a_readable_display() {
        let mut unreadable = BTreeSet::from([1, 2]);
        let result = session_inventory(
            &mut unreadable,
            &[1, 2],
            |_| false,
            |id| Err(CaptureError::DisplayNotFound(id.to_string())),
        );
        assert!(matches!(result, Err(CaptureError::DisplayNotFound(id)) if id == "1"));

        let result = session_inventory(
            &mut unreadable,
            &[1],
            |_| true,
            |_| panic!("workspace display was queried"),
        );
        assert!(
            matches!(result, Err(CaptureError::Platform(error)) if error == "no usable displays")
        );
    }

    #[test]
    fn display_geometry_rejects_missing_bounds_or_mode_dimensions() {
        let display = u32::MAX - 1;
        let bounds = |width| CGRect::new(CGPoint::default(), CGSize::new(width, 1080.0));
        let result = display_geometry(display, bounds(0.0), || panic!("bounds are unavailable"));
        assert!(
            matches!(result, Err(CaptureError::Platform(error)) if error == "display bounds unavailable")
        );
        let result = display_geometry(display, bounds(1920.0), || Ok((1920, 0)));
        assert!(
            matches!(result, Err(CaptureError::Platform(error)) if error == "display mode has no pixels")
        );
    }
}
