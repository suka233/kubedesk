use super::Frame;
use crate::{Error, Result};
use dispatch2::DispatchQueue;
use objc2::{AnyThread, MainThreadMarker, MainThreadOnly, rc::Retained};
use objc2_app_kit::{
    NSApplication, NSBackingStoreType, NSColor, NSFloatingWindowLevel, NSImage, NSImageView,
    NSScreen, NSWindow, NSWindowCollectionBehavior, NSWindowSharingType, NSWindowStyleMask,
};
use objc2_core_graphics::{
    CGBitmapInfo, CGColorRenderingIntent, CGColorSpace, CGDataProvider, CGImage, CGImageAlphaInfo,
};
use objc2_foundation::{NSPoint, NSRect, NSSize};
use std::{
    cell::RefCell,
    collections::BTreeMap,
    ffi::c_void,
    ptr::{NonNull, null},
    sync::{
        Arc, Mutex,
        atomic::{AtomicU64, Ordering},
    },
};
use tiny_skia::Pixmap;

const SHARING: NSWindowSharingType = NSWindowSharingType::None;
const LEVEL: isize = NSFloatingWindowLevel;
const IGNORES_MOUSE: bool = true;

pub(in crate::annotation) fn supported() -> bool {
    objc2::available!(macos = 12.3)
}

fn window_rect(monitor: &super::Monitor, primary_height: f64) -> NSRect {
    let size = NSSize::new(
        f64::from(monitor.width) / monitor.scale,
        f64::from(monitor.height) / monitor.scale,
    );
    NSRect::new(
        NSPoint::new(
            monitor.logical_x,
            primary_height - monitor.logical_y - size.height,
        ),
        size,
    )
}

struct Surface {
    window: Retained<NSWindow>,
    view: Retained<NSImageView>,
    _exclusion: Arc<kd_capture::AnnotationWindow>,
    ready: bool,
    token: u64,
    frame: Frame,
}

impl Surface {
    fn new(main: MainThreadMarker, frame: &Frame, board: u64, monitor: String) -> Result<Self> {
        let _ = NSApplication::sharedApplication(main);
        let primary_height = NSScreen::screens(main)
            .firstObject()
            .ok_or_else(|| Error::Platform("no AppKit screen".into()))?
            .frame()
            .size
            .height;
        let rect = window_rect(&frame.monitor, primary_height);
        // SAFETY: A borderless window and its image view are created on the AppKit thread.
        let window = unsafe {
            let window = NSWindow::initWithContentRect_styleMask_backing_defer(
                NSWindow::alloc(main),
                rect,
                NSWindowStyleMask::Borderless,
                NSBackingStoreType::Buffered,
                false,
            );
            window.setReleasedWhenClosed(false);
            window
        };
        window.setFrame_display(rect, false);
        window.setOpaque(false);
        window.setBackgroundColor(Some(&NSColor::clearColor()));
        window.setIgnoresMouseEvents(IGNORES_MOUSE);
        window.setHasShadow(false);
        window.setCanHide(false);
        window.setLevel(LEVEL);
        window.setCollectionBehavior(
            NSWindowCollectionBehavior::CanJoinAllSpaces
                | NSWindowCollectionBehavior::Stationary
                | NSWindowCollectionBehavior::FullScreenAuxiliary,
        );
        let view = NSImageView::initWithFrame(
            NSImageView::alloc(main),
            NSRect::new(NSPoint::new(0.0, 0.0), rect.size),
        );
        window.setContentView(Some(&view));
        let id = u32::try_from(window.windowNumber())
            .ok()
            .filter(|&id| id != 0)
            .ok_or_else(|| Error::Platform("annotation window has no capture ID".into()))?;
        let exclusion = Arc::new(kd_capture::reserve_annotation_window(id));
        let token = NEXT_SURFACE.fetch_add(1, Ordering::Relaxed);
        let surface = Self {
            window,
            view,
            _exclusion: exclusion.clone(),
            ready: false,
            token,
            frame: frame.clone(),
        };
        // ScreenCaptureKit needs to see the window in its inventory before it
        // can exclude it. Only order an empty, transparent surface at this point.
        surface.window.orderFrontRegardless();
        let _ = std::thread::Builder::new()
            .name("annotation-capture-filter".into())
            .spawn(move || {
                let result = exclusion.exclude();
                DispatchQueue::main().exec_async(move || {
                    objc2::rc::autoreleasepool(|_| {
                        finish_exclusion(board, &monitor, token, result)
                    });
                });
            })?;
        Ok(surface)
    }

    fn update(&mut self, frame: &Frame) -> Result<()> {
        self.frame = frame.clone();
        if !self.ready {
            return Ok(());
        }
        self.draw()
    }

    fn draw(&self) -> Result<()> {
        let frame = &self.frame;
        let image = bitmap(frame.pixels.clone())?;
        let size = window_rect(&frame.monitor, 0.0).size;
        let image = NSImage::initWithCGImage_size(NSImage::alloc(), &image, size);
        self.view.setImage(Some(&image));
        Ok(())
    }
}

impl Drop for Surface {
    fn drop(&mut self) {
        self.window.orderOut(None);
    }
}

fn bitmap(pixels: Arc<Pixmap>) -> Result<objc2_core_foundation::CFRetained<CGImage>> {
    let space = CGColorSpace::new_device_rgb()
        .ok_or_else(|| Error::Platform("overlay color space".into()))?;
    let data = pixels.data().as_ptr();
    let len = pixels.data().len();
    let (width, height) = (pixels.width() as usize, pixels.height() as usize);
    let retained = Arc::into_raw(pixels);
    // SAFETY: The provider owns a strong reference to the immutable pixel data.
    let provider = unsafe {
        CGDataProvider::with_data(
            retained.cast_mut().cast(),
            data.cast(),
            len,
            Some(release_pixels),
        )
    };
    let Some(provider) = provider else {
        // SAFETY: No provider was created; reclaim the reference here.
        unsafe { drop(Arc::from_raw(retained)) };
        return Err(Error::Platform("overlay pixel provider".into()));
    };
    // SAFETY: The provider supplies width * height premultiplied RGBA pixels.
    unsafe {
        CGImage::new(
            width,
            height,
            8,
            32,
            width * 4,
            Some(&space),
            CGBitmapInfo(CGImageAlphaInfo::PremultipliedLast.0),
            Some(&provider),
            null(),
            false,
            CGColorRenderingIntent::RenderingIntentDefault,
        )
    }
    .ok_or_else(|| Error::Platform("overlay image creation failed".into()))
}

unsafe extern "C-unwind" fn release_pixels(owner: *mut c_void, _: NonNull<c_void>, _: usize) {
    // SAFETY: The owner cookie holds one Arc reference passed to the provider.
    unsafe { drop(Arc::from_raw(owner.cast::<Pixmap>())) };
}

type Frames = BTreeMap<String, Frame>;
type Surfaces = BTreeMap<String, Surface>;

thread_local! {
    static WINDOWS: RefCell<BTreeMap<u64, Surfaces>> = const { RefCell::new(BTreeMap::new()) };
}

static NEXT_BOARD: AtomicU64 = AtomicU64::new(1);
static NEXT_SURFACE: AtomicU64 = AtomicU64::new(1);

pub(super) struct Presenter {
    id: u64,
    queued: Arc<Mutex<Option<Frames>>>,
}

impl Default for Presenter {
    fn default() -> Self {
        Self {
            id: NEXT_BOARD.fetch_add(1, Ordering::Relaxed),
            queued: Arc::new(Mutex::new(None)),
        }
    }
}

impl Presenter {
    pub fn present(&mut self, frames: &Frames) {
        if self
            .queued
            .lock()
            .expect("annotation presenter poisoned")
            .replace(frames.clone())
            .is_some()
        {
            return;
        }
        let id = self.id;
        let queued = self.queued.clone();
        DispatchQueue::main().exec_async(move || {
            objc2::rc::autoreleasepool(|_| {
                let frames = queued
                    .lock()
                    .expect("annotation presenter poisoned")
                    .take()
                    .unwrap_or_default();
                if let Some(main) = MainThreadMarker::new() {
                    show(main, id, frames);
                }
            });
        });
    }

    pub fn poll(&self) {}
}

impl Drop for Presenter {
    fn drop(&mut self) {
        self.present(&Frames::new());
    }
}

fn show(main: MainThreadMarker, board: u64, frames: Frames) {
    WINDOWS.with_borrow_mut(|windows| {
        if frames.is_empty() {
            windows.remove(&board);
            return;
        }
        let surfaces = windows.entry(board).or_default();
        surfaces.retain(|id, surface| {
            frames
                .get(id)
                .is_some_and(|f| f.monitor == surface.frame.monitor)
        });
        for (id, frame) in frames {
            let result = if let Some(surface) = surfaces.get_mut(&id) {
                if Arc::ptr_eq(&frame.pixels, &surface.frame.pixels) {
                    continue;
                }
                surface.update(&frame)
            } else {
                Surface::new(main, &frame, board, id.clone()).map(|surface| {
                    surfaces.insert(id.clone(), surface);
                })
            };
            if let Err(error) = result {
                surfaces.remove(&id);
                tracing::warn!(%error, "annotation overlay unavailable");
            }
        }
    });
}

fn finish_exclusion(board: u64, monitor: &str, token: u64, exclusion: kd_capture::Result<()>) {
    WINDOWS.with_borrow_mut(|windows| {
        let Some(surfaces) = windows.get_mut(&board) else {
            return;
        };
        let Some(surface) = surfaces
            .get_mut(monitor)
            .filter(|surface| surface.token == token)
        else {
            return;
        };
        let result = exclusion
            .map_err(|error| Error::Platform(error.to_string()))
            .and_then(|()| {
                surface.ready = true;
                surface.window.setSharingType(SHARING);
                surface.draw()
            });
        if let Err(error) = result {
            surfaces.remove(monitor);
            tracing::warn!(%error, "annotation overlay unavailable");
        }
    });
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn window_configuration_is_topmost_click_through_and_opted_out_of_sharing() {
        assert_eq!(SHARING, NSWindowSharingType::None);
        assert!(LEVEL > objc2_app_kit::NSNormalWindowLevel);
        assert!(std::hint::black_box(IGNORES_MOUSE));
    }

    #[test]
    fn window_rect_converts_retina_and_negative_desktop_coordinates() {
        let monitor = super::super::Monitor {
            id: "upper-left".into(),
            width: 1600,
            height: 1200,
            scale: 2.0,
            x: -1600,
            y: -1200,
            logical_x: -800.0,
            logical_y: -600.0,
        };
        let rect = window_rect(&monitor, 900.0);
        assert_eq!(
            rect,
            NSRect::new(NSPoint::new(-800.0, 900.0), NSSize::new(800.0, 600.0))
        );
    }
}
