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
    ptr::NonNull,
    sync::{Mutex, mpsc},
    time::{Duration, Instant},
};

pub(super) mod annotation_filter;
pub(super) mod virtual_display;

const CALLBACK_TIMEOUT: Duration = Duration::from_secs(10);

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

fn display_info(display: u32) -> Result<DisplayInfo> {
    // SAFETY: The system returns an owned CFUUID for the active display identifier.
    let uuid = unsafe { CGDisplayCreateUUIDFromDisplayID(display) }
        .ok_or_else(|| CaptureError::Platform("display UUID unavailable".into()))?;
    // SAFETY: The create-rule reference is transferred exactly once.
    let uuid = unsafe { CFRetained::from_raw(uuid) };
    let id = CFUUID::new_string(None, Some(&uuid))
        .ok_or_else(|| CaptureError::Platform("display UUID string unavailable".into()))?
        .to_string();
    let bounds = CGDisplayBounds(display);
    let (width, height, scale_factor) = display_geometry(display, bounds, || {
        let mode = CGDisplayCopyDisplayMode(display)
            .ok_or_else(|| CaptureError::Platform("display mode unavailable".into()))?;
        Ok((
            CGDisplayMode::pixel_width(Some(&mode)),
            CGDisplayMode::pixel_height(Some(&mode)),
        ))
    })?;
    Ok(DisplayInfo {
        id,
        name: format!("Display {display}"),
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
        is_virtual: virtual_display::is_remote_display(display)
            || virtual_display::is_matched_display(display),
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
    let mut count = 0;
    // SAFETY: The count pointer is valid; a null list requests the current count.
    let error = unsafe { CGGetActiveDisplayList(0, std::ptr::null_mut(), &mut count) };
    if error.0 != 0 {
        return Err(CaptureError::Platform(format!(
            "display enumeration: {error:?}"
        )));
    }
    let mut displays = vec![0; count as usize];
    // SAFETY: The allocated list holds count identifiers and the count output is valid.
    let error = unsafe { CGGetActiveDisplayList(count, displays.as_mut_ptr(), &mut count) };
    if error.0 != 0 {
        return Err(CaptureError::Platform(format!(
            "display enumeration: {error:?}"
        )));
    }
    displays.truncate(count as usize);
    Ok(displays)
}

fn enumerate_displays() -> Result<Vec<DisplayInfo>> {
    session_inventory(
        active_display_ids()?,
        virtual_display::is_workspace_display,
        display_info,
    )
}

fn session_inventory(
    ids: impl IntoIterator<Item = u32>,
    is_workspace: impl Fn(u32) -> bool,
    read_info: impl Fn(u32) -> Result<DisplayInfo>,
) -> Result<Vec<DisplayInfo>> {
    let mut displays = Vec::new();
    let mut first_error = None;
    for id in ids.into_iter().filter(|&id| !is_workspace(id)) {
        match read_info(id) {
            Ok(info) => displays.push(info),
            Err(error) => {
                tracing::warn!(%error, display_id = id, "skipping display with unavailable metadata");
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

pub(super) fn work_areas() -> Result<Vec<Rect>> {
    if let Some(main) = MainThreadMarker::new() {
        return Ok(work_areas_on_main(main));
    }
    const TIMEOUT: Duration = Duration::from_secs(1);
    let started = Instant::now();
    let (tx, rx) = mpsc::sync_channel(1);
    DispatchQueue::main().exec_async(move || {
        if started.elapsed() < TIMEOUT
            && let Some(main) = MainThreadMarker::new()
        {
            let _ = tx.send(work_areas_on_main(main));
        }
    });
    rx.recv_timeout(TIMEOUT)
        .map_err(|_| CaptureError::Timeout("reading macOS work areas"))
}

fn work_areas_on_main(main: MainThreadMarker) -> Vec<Rect> {
    let screens = NSScreen::screens(main);
    let primary_height = screens
        .firstObject()
        .map_or(0.0, |screen| screen.frame().size.height);
    screens
        .iter()
        .filter(|screen| {
            let key = NSString::from_str("NSScreenNumber");
            screen
                .deviceDescription()
                .objectForKey(&key)
                .is_none_or(|number| {
                    number.downcast::<NSNumber>().ok().is_none_or(|number| {
                        !virtual_display::is_workspace_display(number.unsignedIntValue())
                    })
                })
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
    let (sender, receiver) = mpsc::sync_channel(1);
    let callback = RcBlock::new(
        move |content: *mut SCShareableContent, error: *mut NSError| {
            // SAFETY: Callback arguments are live for this invocation; retain the immutable
            // content snapshot before returning it to the waiting caller.
            let result = unsafe {
                if let Some(error) = error.as_ref() {
                    Err(CaptureError::Platform(error.to_string()))
                } else {
                    Retained::retain(content)
                        .ok_or_else(|| CaptureError::Platform("empty display snapshot".into()))
                }
            };
            let _ = sender.send(result);
        },
    );
    // SAFETY: The framework copies the block; captures remain alive through completion.
    unsafe {
        SCShareableContent::getShareableContentWithCompletionHandler(&callback);
    }
    receiver
        .recv_timeout(CALLBACK_TIMEOUT)
        .map_err(|_| CaptureError::Timeout("enumerating capture content"))?
}

fn complete(stream: &SCStream, start: bool) -> Result<()> {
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
        .recv_timeout(CALLBACK_TIMEOUT)
        .map_err(|_| CaptureError::Timeout("changing stream state"))?
}

struct OutputState {
    sender: Mutex<Option<FrameSender>>,
    format: PixelFormat,
}

define_class!(
    // SAFETY: NSObject has no additional subclassing requirements; fields are synchronized.
    #[unsafe(super = NSObject)]
    #[name = "KDCaptureStreamOutput"]
    #[ivars = OutputState]
    struct Output;

    // SAFETY: NSObjectProtocol imposes no additional requirements.
    unsafe impl NSObjectProtocol for Output {}

    // SAFETY: Method signatures match the framework protocol; buffers are copied before return.
    unsafe impl SCStreamOutput for Output {
        #[unsafe(method(stream:didOutputSampleBuffer:ofType:))]
        fn did_output(
            &self,
            _stream: &SCStream,
            sample: &CMSampleBuffer,
            kind: SCStreamOutputType,
        ) {
            if kind != SCStreamOutputType::Screen {
                return;
            }
            match copy_frame(sample, self.ivars().format) {
                Ok(Some(frame)) => {
                    if let Ok(sender) = self.ivars().sender.lock()
                        && let Some(sender) = sender.as_ref()
                    {
                        sender.send(frame);
                    }
                }
                Ok(None) => {}
                Err(error) => {
                    tracing::error!(%error, "screen frame processing failed");
                    self.close();
                }
            }
        }
    }

    // SAFETY: The error callback signature matches SCStreamDelegate.
    unsafe impl SCStreamDelegate for Output {
        #[unsafe(method(stream:didStopWithError:))]
        fn did_stop(&self, _stream: &SCStream, error: &NSError) {
            tracing::error!(%error, "screen capture stopped");
            self.close();
        }
    }
);

impl Output {
    fn new(sender: FrameSender, format: PixelFormat) -> Retained<Self> {
        let this = Self::alloc().set_ivars(OutputState {
            sender: Mutex::new(Some(sender)),
            format,
        });
        // SAFETY: NSObject init is called once after initializing Rust ivars.
        unsafe { msg_send![super(this), init] }
    }

    fn close(&self) -> bool {
        self.ivars()
            .sender
            .lock()
            .is_ok_and(|mut sender| sender.take().is_some())
    }
}

struct Session {
    display_stream: Option<annotation_filter::DisplayStream>,
    stream: Retained<SCStream>,
    output: Retained<Output>,
    _queue: DispatchRetained<DispatchQueue>,
}

impl Drop for Session {
    fn drop(&mut self) {
        self.display_stream.take();
        self.output.close();
        // SAFETY: The stream remains owned for this asynchronous stop request.
        unsafe {
            self.stream.stopCaptureWithCompletionHandler(None);
        }
    }
}

#[derive(Default)]
pub(super) struct MacCapturer {
    session: Option<Session>,
}

fn matches_window(item: &SCWindow, target: WindowTarget) -> bool {
    // SAFETY: The window and application originate from a retained snapshot.
    unsafe {
        u64::from(item.windowID()) == target.id
            && !annotation_filter::is_excluded(target.id)
            && item.owningApplication().is_some_and(|app| {
                let pid: i32 = msg_send![&*app, processID];
                pid as u32 == target.owner_pid
            })
    }
}

pub(super) fn visible_windows() -> Result<Vec<WindowTarget>> {
    let windows = CGWindowListCopyWindowInfo(
        CGWindowListOption::OptionOnScreenOnly | CGWindowListOption::ExcludeDesktopElements,
        kCGNullWindowID,
    )
    .ok_or_else(|| CaptureError::Platform("Core Graphics window server unavailable".into()))?;
    // SAFETY: The window list contains CF dictionaries keyed by CF strings.
    let windows = unsafe { windows.cast_unchecked::<CFDictionary<CFString, CFType>>() };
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
    fn display_capture_factory(&self) -> Option<crate::DisplayCaptureFactory> {
        Some(Box::new(|| Box::<Self>::default()))
    }

    fn displays(&self) -> Result<Vec<DisplayInfo>> {
        enumerate_displays()
    }

    fn independent_display_capturer(&self) -> Option<Box<dyn Capturer>> {
        Some(Box::<Self>::default())
    }

    fn start(&mut self, display_id: &str, options: CaptureOptions) -> Result<FrameReceiver> {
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
                !virtual_display::is_workspace_display(id)
                    && display_info(id).is_ok_and(|info| info.id == display_id)
            })
            .ok_or_else(|| CaptureError::DisplayNotFound(display_id.into()))?;
        // SAFETY: display is a live SCDisplay from the current snapshot.
        let info = display_info(unsafe { display.displayID() })?;
        let mut registry = annotation_filter::registry();
        let filter = registry.filter(&display);
        let frames = self.start_filter(
            &filter,
            info.width as usize,
            info.height as usize,
            options,
            false,
        )?;
        let session = self.session.as_mut().expect("capture just started");
        session.display_stream = Some(registry.add(display, session.stream.clone()));
        Ok(frames)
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
        if let Some(mut session) = self.session.take() {
            session.display_stream.take();
            if session.output.close() {
                complete(&session.stream, false)?;
            }
        }
        Ok(())
    }
}

impl MacCapturer {
    fn start_filter(
        &mut self,
        filter: &SCContentFilter,
        width: usize,
        height: usize,
        options: CaptureOptions,
        window: bool,
    ) -> Result<FrameReceiver> {
        self.stop()?;
        let (sender, receiver) = frame_channel();
        let output = Output::new(sender, options.preferred_format);
        let queue = DispatchQueue::new("capture.frames", None);
        // SAFETY: All Objective-C arguments have the documented types and outlive setup.
        let stream = unsafe {
            let config = SCStreamConfiguration::new();
            config.setWidth(width);
            config.setHeight(height);
            if window && objc2::available!(macos = 14.0) {
                config.setIgnoreShadowsSingleWindow(true);
                config.setIgnoreGlobalClipSingleWindow(true);
                config.setCaptureResolution(SCCaptureResolutionType::Best);
            }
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
            let stream = SCStream::initWithFilter_configuration_delegate(
                SCStream::alloc(),
                filter,
                &config,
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
        let session = Session {
            display_stream: None,
            stream,
            output,
            _queue: queue,
        };
        complete(&session.stream, true)?;
        self.session = Some(session);
        Ok(receiver)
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
    let timestamp = Instant::now();
    let metadata = attachments(sample);
    if let Some(metadata) = &metadata {
        // SAFETY: Framework key is valid and retained for the duration of this lookup.
        if let Some(status) = metadata.objectForKey(unsafe { SCStreamFrameInfoStatus })
            && let Some(status) = status.downcast_ref::<NSNumber>()
            && status.integerValue() != SCFrameStatus::Complete.0
        {
            return Ok(None);
        }
    }
    // SAFETY: The sample buffer is borrowed from the callback and valid until return.
    let Some(buffer) = (unsafe { sample.image_buffer() }) else {
        return Ok(None);
    };
    // SAFETY: Screen samples contain CVPixelBuffer objects (CVImageBuffer is its alias).
    let code = unsafe { CVPixelBufferLockBaseAddress(&buffer, CVPixelBufferLockFlags::ReadOnly) };
    if code != 0 {
        return Err(CaptureError::Platform(format!("pixel buffer lock: {code}")));
    }
    let _lock = PixelLock(&buffer);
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
    let frame = Frame {
        width: width as u32,
        height: height as u32,
        stride,
        format,
        data: data.into(),
        timestamp,
        dirty_rects: metadata
            .as_ref()
            .and_then(|value| dirty_rects(value, width as u32, height as u32)),
    };
    Ok(Some(if preference == PixelFormat::I420 {
        frame.converted(PixelFormat::I420)?
    } else {
        frame
    }))
}

pub(super) struct MacCursorSource;

impl CursorSource for MacCursorSource {
    fn poll(&mut self) -> Result<CursorState> {
        let _main = MainThreadMarker::new().ok_or_else(|| {
            CaptureError::Platform("cursor polling requires the main thread".into())
        })?;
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
        let shape = CursorShape::new(
            width as u32,
            height as u32,
            Point {
                x: (hotspot.x * width as f64 / size.width).round() as i32,
                y: (hotspot.y * height as f64 / size.height).round() as i32,
            },
            rgba.into(),
        );
        let event = CGEvent::new(None)
            .ok_or_else(|| CaptureError::Platform("cursor event unavailable".into()))?;
        let position = CGEvent::location(Some(&event));
        let position_points = LogicalPoint {
            x: position.x,
            y: position.y,
        };
        let display = enumerate_displays()?.into_iter().find(|info| {
            position.x >= info.position_points.x
                && position.y >= info.position_points.y
                && position.x < info.position_points.x + f64::from(info.width) / info.scale_factor
                && position.y < info.position_points.y + f64::from(info.height) / info.scale_factor
        });
        let position_pixels = display
            .as_ref()
            .map(|info| {
                let local = info.point_to_local_pixel(position_points);
                Point {
                    x: info.position_pixels.x + local.x,
                    y: info.position_pixels.y + local.y,
                }
            })
            .unwrap_or(Point {
                x: position.x.round() as i32,
                y: position.y.round() as i32,
            });
        #[allow(deprecated)]
        let visible = CGCursorIsVisible();
        Ok(CursorState {
            shape,
            position_pixels,
            position_points,
            display_id: display.map(|info| info.id),
            visible,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::{fmt::Debug, sync::Arc};
    use tracing::{
        Event, Level, Metadata, Subscriber,
        field::Field,
        span::{Attributes, Id, Record},
    };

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

    struct DisplayWarnings(Arc<Mutex<Vec<(String, String)>>>);

    impl Subscriber for DisplayWarnings {
        fn enabled(&self, metadata: &Metadata<'_>) -> bool {
            *metadata.level() == Level::WARN
        }

        fn event(&self, event: &Event<'_>) {
            assert_eq!(*event.metadata().level(), Level::WARN);
            let mut warning = (String::new(), String::new());
            event.record(&mut |field: &Field, value: &dyn Debug| match field.name() {
                "display_id" => warning.0 = format!("{value:?}"),
                "error" => warning.1 = format!("{value:?}"),
                _ => {}
            });
            self.0.lock().unwrap().push(warning);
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
        let inventory = || {
            session_inventory(
                [physical, workspace, remote, matched],
                |id| id == workspace,
                |id| {
                    assert_ne!(id, workspace);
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
    fn unreadable_displays_are_warned_and_skipped() {
        let warnings = Arc::new(Mutex::new(Vec::new()));
        let _subscriber = tracing::subscriber::set_default(DisplayWarnings(warnings.clone()));
        let [unreadable, physical, matched, inactive, remote] = [1, 2, 3, 4, 5];
        let inventory = session_inventory(
            [unreadable, physical, matched, inactive, remote],
            |_| false,
            |id| {
                let error = match id {
                    id if id == unreadable => "display UUID unavailable",
                    id if id == matched => "display mode unavailable",
                    id if id == inactive => "display bounds unavailable",
                    _ => return Ok(test_display(id, id == physical, id == remote)),
                };
                Err(CaptureError::Platform(error.into()))
            },
        )
        .unwrap();
        assert_eq!(
            inventory,
            [
                test_display(physical, true, false),
                test_display(remote, false, true)
            ]
        );
        assert_eq!(
            *warnings.lock().unwrap(),
            [
                (
                    unreadable.to_string(),
                    CaptureError::Platform("display UUID unavailable".into()).to_string()
                ),
                (
                    matched.to_string(),
                    CaptureError::Platform("display mode unavailable".into()).to_string()
                ),
                (
                    inactive.to_string(),
                    CaptureError::Platform("display bounds unavailable".into()).to_string()
                ),
            ]
        );
    }

    #[test]
    fn inventory_requires_a_readable_display() {
        let result = session_inventory(
            [1, 2],
            |_| false,
            |id| Err(CaptureError::DisplayNotFound(id.to_string())),
        );
        assert!(matches!(result, Err(CaptureError::DisplayNotFound(id)) if id == "1"));

        let result = session_inventory([1], |_| true, |_| panic!("workspace display was queried"));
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
