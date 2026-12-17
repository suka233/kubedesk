//! Screen and cursor capture with a bounded, latest-frame stream.
//!
//! On Linux, X11 uses MIT-SHM when available. Wayland hosting uses a
//! desktop portal session and PipeWire shared memory via `PortalCapturer`.
//! The host obtains the session after approving the incoming connection.
//! Only monitors selected in the system dialog are available. Cursor metadata
//! is preferred where supported, and other portals may embed the cursor.
//! RemoteDesktop portals that support persistent grants may restore a session
//! on the next connection. A ScreenCast-only portal asks for each new session.
//! The default host factory can share independent streams for selected monitors.
//! Stopping sharing in the desktop portal invalidates the current session.

#[cfg(all(feature = "native", any(target_os = "android", test)))]
pub mod android;
#[cfg(feature = "camera")]
pub mod camera;
mod channel;
#[cfg(any(
    all(feature = "native", any(target_os = "windows", target_os = "linux")),
    test
))]
mod cursor;
mod cursor_reader;
#[cfg(all(feature = "drm", target_os = "linux"))]
mod drm;
#[cfg(all(feature = "drm", target_os = "linux"))]
pub use drm::DrmCapturer;
mod frame;
mod geometry;
#[cfg(all(feature = "native", target_os = "linux"))]
mod linux;
#[cfg(all(feature = "pipewire", target_os = "linux"))]
mod pipewire_support;
#[cfg(all(feature = "pipewire", target_os = "linux"))]
pub use pipewire_support::OutputMonitor;
#[cfg(all(feature = "native", target_os = "linux"))]
mod wayland;
#[cfg(all(feature = "native", target_os = "linux"))]
pub use kd_portal as portal;
#[cfg(all(feature = "native", target_os = "linux"))]
pub use wayland::PortalCapturer;
#[doc(hidden)]
pub mod popup_trace;
#[cfg(any(all(feature = "native", target_os = "windows"), test))]
mod rotation;

#[cfg(all(feature = "native", target_os = "macos"))]
mod macos;
#[cfg(all(feature = "native", target_os = "windows"))]
pub mod windows;
#[cfg(all(test, not(target_os = "windows")))]
#[path = "windows/virtual_display/model.rs"]
mod windows_virtual_display_tests;
#[cfg(any(
    test,
    all(feature = "native", target_os = "windows"),
    all(feature = "drm", target_os = "linux")
))]
mod worker;

pub use channel::{
    DxgiCaptureTiming, FrameDemand, FrameReceiver, FrameSender, FrameSource, frame_channel,
};
pub use cursor_reader::{CursorPublisher, CursorReader, cursor_channel};
#[cfg(all(feature = "native", target_os = "macos"))]
pub use frame::MacPixelBuffer;
pub use frame::{CpuFrame, Frame, NativeFrame, PixelFormat};
pub use geometry::{
    DisplaySide, LogicalPoint, MoveRect, Point, Rect, merge_dirty_rects, move_rects_to_dirty,
};

use bytes::Bytes;

/// Errors at the operating-system or caller-input boundary.
#[derive(Clone, Debug, thiserror::Error)]
pub enum CaptureError {
    /// The current build has no backend for this platform.
    #[error("screen capture is unsupported on this platform or disabled in this build")]
    Unsupported,
    /// Screen recording has not been authorized.
    #[error("screen recording permission has not been granted")]
    PermissionDenied,
    /// The display was removed or its identifier is unknown.
    #[error("display not found: {0}")]
    DisplayNotFound(String),
    /// The window has closed or is unavailable to the capture framework.
    #[error("window no longer exists or is not capturable")]
    WindowNotFound,
    /// An option or pixel layout is invalid.
    #[error("invalid capture input: {0}")]
    InvalidInput(String),
    /// A platform API failed.
    #[error("capture platform error: {0}")]
    Platform(String),
    /// An operating-system callback did not complete in time.
    #[error("capture operation timed out: {0}")]
    Timeout(&'static str),
    /// All slots for this kind of virtual display are in use.
    #[error("virtual display limit reached")]
    VirtualDisplayLimit,
}

/// A capture operation result.
pub type Result<T> = std::result::Result<T, CaptureError>;

/// A display's current geometry. Enumeration refreshes this information each time.
#[derive(Clone, Debug, PartialEq)]
pub struct DisplayInfo {
    /// Hardware UUID or monitor device path; independent of enumeration order.
    pub id: String,
    /// Human-readable display name.
    pub name: String,
    /// Capture width in physical pixels.
    pub width: u32,
    /// Capture height in physical pixels.
    pub height: u32,
    /// Physical pixels per logical point on this display.
    pub scale_factor: f64,
    /// Virtual-desktop origin in the display's physical-pixel coordinate space.
    /// On mixed-scale desktops, use the conversion methods rather than subtracting
    /// origins belonging to different displays.
    pub position_pixels: Point,
    /// Virtual-desktop origin in logical points, with a top-left origin.
    pub position_points: LogicalPoint,
    /// Whether this is the primary display.
    pub is_primary: bool,
    /// Whether this is a remote session's virtual display.
    pub is_virtual: bool,
}

impl DisplayInfo {
    /// Tests a physical desktop pixel against this display's bounds.
    pub fn contains_pixel(&self, point: Point) -> bool {
        let x = i64::from(point.x) - i64::from(self.position_pixels.x);
        let y = i64::from(point.y) - i64::from(self.position_pixels.y);
        (0..i64::from(self.width)).contains(&x) && (0..i64::from(self.height)).contains(&y)
    }

    /// Converts a display-local physical pixel position to desktop logical points.
    pub fn local_pixel_to_point(&self, point: Point) -> LogicalPoint {
        LogicalPoint {
            x: self.position_points.x + f64::from(point.x) / self.scale_factor,
            y: self.position_points.y + f64::from(point.y) / self.scale_factor,
        }
    }

    /// Converts desktop logical points to display-local physical pixels.
    pub fn point_to_local_pixel(&self, point: LogicalPoint) -> Point {
        Point {
            x: ((point.x - self.position_points.x) * self.scale_factor).round() as i32,
            y: ((point.y - self.position_points.y) * self.scale_factor).round() as i32,
        }
    }
}

/// Purpose of a display created by the host.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum VirtualDisplayKind {
    /// Matches a viewer's window.
    WindowMatch,
    /// Extends the desktop at the request of a remote session.
    Remote,
    /// Isolates the window used by a workspace session.
    Workspace,
    /// Contains a single application's windows.
    AppView,
    /// A separately captured window on an application display.
    AppViewWindow,
}

impl VirtualDisplayKind {
    /// Readable label for clients that only understand the display name.
    pub fn default_name(self) -> &'static str {
        match self {
            Self::WindowMatch => "Window Match",
            Self::Remote => "Virtual Display",
            Self::Workspace => "Workspace Display",
            Self::AppView => "Remote App",
            Self::AppViewWindow => "Remote App Window",
        }
    }
}

/// Options for one display stream. Windows produces BGRA regardless of preference.
#[derive(Clone, Copy, Debug)]
pub struct CaptureOptions {
    /// Maximum requested frames per second. Must be nonzero and fit in an i32.
    pub target_fps: u32,
    /// Composite the cursor into the captured pixels. Defaults to false.
    /// DXGI drivers that already bake a pointer into the desktop surface cannot
    /// have that pointer removed through Desktop Duplication.
    pub show_cursor: bool,
    /// Preferred output format; inspect each frame for the actual format.
    pub preferred_format: PixelFormat,
}

impl Default for CaptureOptions {
    fn default() -> Self {
        Self {
            target_fps: 30,
            show_cursor: false,
            preferred_format: PixelFormat::Bgra,
        }
    }
}

impl CaptureOptions {
    /// Checks options supplied by the caller.
    pub fn validate(self) -> Result<()> {
        if self.target_fps == 0 || self.target_fps > i32::MAX as u32 {
            return Err(CaptureError::InvalidInput(
                "target_fps must be in 1..=i32::MAX".into(),
            ));
        }
        Ok(())
    }
}

/// Constructs a capturer on a worker, without moving the calling thread's resources.
pub type DisplayCaptureFactory = Box<dyn FnOnce() -> Box<dyn Capturer> + Send>;

/// One active display stream per capturer. Dropping the capturer stops capture.
pub trait Capturer {
    /// Enumerates currently attached displays without retaining an old snapshot.
    fn displays(&self) -> Result<Vec<DisplayInfo>>;
    /// Identifies a host-created virtual display from its native inventory ID.
    fn virtual_display_kind(&self, _display_id: &str) -> Option<VirtualDisplayKind> {
        None
    }
    /// Creates another capturer for a different display on the same desktop.
    fn independent_display_capturer(&self) -> Option<Box<dyn Capturer>> {
        None
    }
    /// Creates an owned display source for the same desktop on a worker.
    fn display_capture_factory(&self) -> Option<DisplayCaptureFactory> {
        None
    }
    /// Creates a source that can read this desktop's display inventory on a worker.
    fn display_inventory_factory(&self) -> Option<DisplayCaptureFactory> {
        None
    }
    /// Constructs a filtered application capture source on a worker.
    fn app_view_capture_factory(&self) -> Option<DisplayCaptureFactory> {
        None
    }
    /// Reports when the last application capture start resolved its content filter.
    fn app_view_content_ready(&self) -> Option<std::time::Instant> {
        None
    }
    /// Starts capture, replacing an existing stream. Startup may block on the OS.
    fn start(&mut self, display_id: &str, options: CaptureOptions) -> Result<FrameReceiver>;
    /// Updates the running display stream and signals the first frame at the new pixel size.
    fn update_display_size(
        &mut self,
        _size: (u32, u32),
        _options: CaptureOptions,
    ) -> Result<tokio::sync::oneshot::Receiver<Frame>> {
        Err(CaptureError::Unsupported)
    }
    /// Captures a single window supplied by the host desktop backend.
    fn start_window(
        &mut self,
        _window: WindowTarget,
        _options: CaptureOptions,
    ) -> Result<FrameReceiver> {
        Err(CaptureError::Unsupported)
    }
    /// Captures the workspace display with only its selected window included.
    fn start_virtual_workspace(
        &mut self,
        _display: u32,
        _window: WindowTarget,
        _options: CaptureOptions,
    ) -> Result<FrameReceiver> {
        Err(CaptureError::Unsupported)
    }
    /// Captures an application's windows on the given native macOS display at its current pixel
    /// size. The PID must belong to a different process. Call again after changing display modes.
    fn start_application_on_display(
        &mut self,
        _display: u32,
        _pid: u32,
        _options: CaptureOptions,
    ) -> Result<FrameReceiver> {
        Err(CaptureError::Unsupported)
    }
    /// Starts a display crop containing one application window and its attached popups.
    fn start_app_window(
        &mut self,
        _region: &AppWindowCapture,
        _options: CaptureOptions,
    ) -> Result<FrameReceiver> {
        Err(CaptureError::Unsupported)
    }
    /// Changes a running window crop and filter without replacing its frame stream.
    fn update_app_window(&mut self, _region: &AppWindowCapture) -> Result<()> {
        Err(CaptureError::Unsupported)
    }
    /// Captures the complete application stage, filtered to the specified window surfaces.
    fn start_app_stage(
        &mut self,
        _stage: &AppStageCapture,
        _options: CaptureOptions,
    ) -> Result<FrameReceiver> {
        Err(CaptureError::Unsupported)
    }
    /// Applies an updated stage layout to the running stage capture.
    fn update_app_stage(&mut self, _stage: &AppStageCapture) -> Result<()> {
        Err(CaptureError::Unsupported)
    }
    /// Reads an application display's live geometry without exposing it in ordinary enumeration.
    fn app_view_display_info(&self, _display: u32) -> Result<DisplayInfo> {
        Err(CaptureError::Unsupported)
    }
    /// Stops capture and closes the frame stream; safe to call more than once.
    fn stop(&mut self) -> Result<()>;
}

/// Native window number and expected owner. Capture must verify the owner
/// before binding a filter to a window that may have been closed since discovery.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct WindowTarget {
    pub id: u64,
    pub owner_pid: u32,
}

/// Exact geometry and allowlist for one composite application stage.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct AppStageCapture {
    /// Native display ID of the virtual stage.
    pub display: u32,
    /// Owner process of the captured windows.
    pub pid: u32,
    /// Output size in physical pixels.
    pub pixels: (u32, u32),
    /// Visible surfaces and their stage-local physical bounds, ordered by window ID.
    pub windows: Vec<(u64, Rect)>,
    /// Layout carried by each verified stage frame.
    pub generation: u64,
    /// Highest requested window-presence frame rate.
    pub fps: u32,
}

impl AppStageCapture {
    /// Converts a stage-local Quartz frame to the physical rectangle used to crop it.
    pub fn rect(origin: LogicalPoint, size: (f64, f64), scale: f64) -> Rect {
        Rect {
            x: (origin.x * scale).round() as i32,
            y: (origin.y * scale).round() as i32,
            width: (size.0 * scale).round() as u32,
            height: (size.1 * scale).round() as u32,
        }
    }
}

/// Filter and output geometry for a cropped application window stream.
#[derive(Clone, Debug, PartialEq)]
pub struct AppWindowCapture {
    /// Native ID of the application's virtual display.
    pub display: u32,
    /// Main window first, followed by the popup surfaces that determine its crop.
    pub windows: Vec<WindowTarget>,
    /// Other top-level windows of the same process to omit from this stream.
    pub excluded_windows: Vec<u64>,
    /// Crop origin in display-local logical points.
    pub origin: LogicalPoint,
    /// Crop extent in display-local logical points.
    pub size: (f64, f64),
    /// Output dimensions in physical pixels.
    pub pixels: (u32, u32),
}

impl AppWindowCapture {
    /// Crops the union of the display-local window frames to the stage at its pixel scale.
    pub fn crop(
        display: u32,
        stage_pixels: (u32, u32),
        scale: f64,
        windows: impl IntoIterator<Item = (WindowTarget, LogicalPoint, (f64, f64))>,
    ) -> Option<Self> {
        let mut windows = windows.into_iter();
        let (root, origin, (width, height)) = windows.next()?;
        let mut targets = vec![root];
        let (mut left, mut top) = (origin.x, origin.y);
        let (mut right, mut bottom) = (left + width, top + height);
        for (target, origin, (width, height)) in windows {
            left = left.min(origin.x);
            top = top.min(origin.y);
            right = right.max(origin.x + width);
            bottom = bottom.max(origin.y + height);
            targets.push(target);
        }
        let (stage_width, stage_height) = stage_pixels;
        let left = (left * scale).floor().max(0.0) as u32;
        let top = (top * scale).floor().max(0.0) as u32;
        let right = (right * scale).ceil().min(f64::from(stage_width & !1)) as u32;
        let bottom = (bottom * scale).ceil().min(f64::from(stage_height & !1)) as u32;
        let width = (right.checked_sub(left)? + 1) & !1;
        let height = (bottom.checked_sub(top)? + 1) & !1;
        if width == 0 || height == 0 {
            return None;
        }
        Some(Self {
            display,
            windows: targets,
            excluded_windows: Vec::new(),
            origin: LogicalPoint {
                x: f64::from(left.min(stage_width - width)) / scale,
                y: f64::from(top.min(stage_height - height)) / scale,
            },
            size: (f64::from(width) / scale, f64::from(height) / scale),
            pixels: (width, height),
        })
    }
}

/// The owner of a visible window or the application receiving keyboard input.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct DesktopApplication {
    /// Native process identifier.
    pub pid: u32,
    /// Display name supplied by the window server or workspace.
    pub name: String,
}

/// A desktop window and its Quartz geometry.
#[derive(Clone, Debug)]
pub struct DesktopWindow {
    /// Native window identifier.
    pub id: u64,
    /// Window title reported by the window server, if available.
    pub title: String,
    /// Owning application.
    pub owner: DesktopApplication,
    /// Stacking level reported by the window server.
    pub layer: i32,
    /// Whether the window is onscreen and has nonzero opacity.
    pub visible: bool,
    /// Upper-left corner in logical desktop coordinates.
    pub origin: LogicalPoint,
    /// Width and height in logical points.
    pub size: (f64, f64),
}

impl DesktopWindow {
    /// Tests whether the point falls within the window's bounds.
    pub fn contains(&self, point: LogicalPoint) -> bool {
        let x = point.x - self.origin.x;
        let y = point.y - self.origin.y;
        x >= 0.0 && x < self.size.0 && y >= 0.0 && y < self.size.1
    }
}

/// Progress of a synchronous Windows Graphics Capture diagnostic.
#[cfg(all(feature = "native", target_os = "windows"))]
#[derive(Clone, Copy, Debug)]
pub enum WindowCaptureProgress {
    /// A platform step is about to start.
    Started { step: &'static str },
    /// A platform step returned.
    Finished {
        step: &'static str,
        elapsed: std::time::Duration,
        success: bool,
    },
}

#[cfg(all(feature = "native", target_os = "windows"))]
pub use windows::windows_first_window_frame;

/// Whether the native single-window capture API is available.
pub fn window_capture_supported() -> bool {
    #[cfg(all(feature = "native", target_os = "macos"))]
    return true;
    #[cfg(all(feature = "native", target_os = "windows"))]
    return windows::window_capture_supported();
    #[cfg(not(all(feature = "native", any(target_os = "macos", target_os = "windows"))))]
    false
}

/// Usable display rectangles in Quartz points, excluding the Dock and menu bar.
#[cfg(all(feature = "native", target_os = "macos"))]
pub fn macos_work_areas() -> Result<Vec<Rect>> {
    macos::work_areas(None, std::time::Duration::from_secs(1))
}

#[cfg(all(feature = "native", target_os = "macos"))]
pub use macos::virtual_display::{
    DisplayArrangement, ExtendedDisplay, VirtualDisplay, VirtualDisplayScope,
    macos_display_refresh_hz, macos_physical_display, macos_physical_display_by_id,
};

#[cfg(all(target_os = "macos", feature = "native"))]
pub use macos::annotation_filter::{
    AnnotationWindow, is_second_screen_window, reserve_annotation_window, reserve_display_overlay,
    reserve_second_screen_window,
};

#[cfg(all(feature = "native", target_os = "macos"))]
pub use macos::match_recovery::{MatchRecoveryControls, run_macos_accessory};
#[cfg(all(target_os = "macos", feature = "native"))]
pub use macos::second_screen_window::pin_second_screen_window;

#[cfg(all(target_os = "macos", feature = "native"))]
pub use macos::screen_lock::macos_screen_locked;

#[cfg(all(target_os = "macos", feature = "native"))]
pub use macos::window_preview::macos_window_previews;

#[cfg(all(target_os = "macos", feature = "native"))]
pub use macos::desktop::{
    activate_application as macos_activate_application,
    all_desktop_windows as macos_all_desktop_windows, desktop_windows as macos_desktop_windows,
    foreground_application as macos_foreground_application, visible_window as macos_visible_window,
    window_display as macos_window_display, windows_above as macos_windows_above,
};

/// Tests availability of the macOS workspace display runtime.
#[cfg(all(feature = "native", target_os = "macos"))]
pub fn macos_virtual_display_supported() -> bool {
    macos::virtual_display::supported()
}

/// Whether this Mac meets the OS version requirement for virtual displays.
#[cfg(all(feature = "native", target_os = "macos"))]
pub fn macos_virtual_display_os_supported() -> bool {
    objc2::available!(macos = 14.0)
}

/// Whether the default capture backend supports independent streams for different displays.
pub fn native_multi_display_supported() -> bool {
    #[cfg(all(feature = "native", target_os = "linux"))]
    return kd_portal::LinuxSession::detect() == kd_portal::LinuxSession::X11;
    #[cfg(not(all(feature = "native", target_os = "linux")))]
    cfg!(all(
        feature = "native",
        any(target_os = "macos", target_os = "windows")
    ))
}

/// Current physical display geometry in Quartz desktop points.
#[cfg(all(feature = "native", target_os = "macos"))]
pub fn macos_physical_bounds() -> Result<Vec<(u32, Rect)>> {
    macos::virtual_display::physical_bounds()
}

/// Lists on-screen Quartz windows and their owners without querying display modes.
#[cfg(all(feature = "native", target_os = "macos"))]
pub fn macos_visible_windows() -> Result<Vec<WindowTarget>> {
    macos::visible_windows()
}

/// Runs a synchronous desktop operation on its worker, with an autorelease
/// pool on macOS for the native objects created during the call.
pub fn with_platform_context<T>(work: impl FnOnce() -> T) -> T {
    #[cfg(all(feature = "native", target_os = "macos"))]
    return objc2::rc::autoreleasepool(|_| work());
    #[cfg(not(all(feature = "native", target_os = "macos")))]
    work()
}

/// Renders the local application's icon as 32×32 straight-alpha RGBA pixels.
#[cfg(all(feature = "native", target_os = "macos"))]
pub fn macos_application_icon(path: &std::path::Path) -> Option<Vec<u8>> {
    macos::application_icon(path)
}

/// A straight-alpha RGBA cursor bitmap.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct CursorShape {
    /// Content-derived identifier; unchanged when the pixels and hotspot match.
    pub id: u64,
    /// Physical bitmap width.
    pub width: u32,
    /// Physical bitmap height.
    pub height: u32,
    /// Hotspot in physical bitmap pixels.
    pub hotspot: Point,
    /// Tightly packed RGBA bytes, top to bottom.
    pub rgba: Bytes,
    /// Optional one-byte-per-pixel mask. At marked pixels, XOR the destination RGB
    /// with the RGB bytes in `rgba` instead of alpha blending. This preserves
    /// classic monochrome inversion and masked color cursors exactly.
    pub xor_mask: Option<Bytes>,
}

impl CursorShape {
    /// Builds an RGBA shape and derives an identifier from its pixels and hotspot.
    pub fn new(width: u32, height: u32, hotspot: Point, rgba: Bytes) -> Self {
        Self::with_xor(width, height, hotspot, rgba, None)
    }

    pub(crate) fn with_xor(
        width: u32,
        height: u32,
        hotspot: Point,
        rgba: Bytes,
        xor_mask: Option<Bytes>,
    ) -> Self {
        use std::hash::{Hash, Hasher};
        let mut hash = std::collections::hash_map::DefaultHasher::new();
        (width, height, hotspot, &rgba, &xor_mask).hash(&mut hash);
        Self {
            id: hash.finish(),
            width,
            height,
            hotspot,
            rgba,
            xor_mask,
        }
    }
}

/// A cursor snapshot. Position identifies the hotspot rather than the image corner.
#[derive(Clone, Debug, PartialEq)]
pub struct CursorState {
    /// The latest known cursor shape, even while hidden.
    pub shape: CursorShape,
    /// Desktop physical-pixel position in the containing display's coordinate space.
    pub position_pixels: Point,
    /// Desktop position in logical points, with a top-left origin.
    pub position_points: LogicalPoint,
    /// Display containing the hotspot, when one can be identified.
    pub display_id: Option<String>,
    /// Whether the cursor is currently visible.
    pub visible: bool,
}

impl CursorState {
    /// A hidden cursor with no known position or bitmap.
    pub fn hidden() -> Self {
        Self {
            shape: CursorShape::new(1, 1, Point::default(), Bytes::from_static(&[0; 4])),
            position_pixels: Point::default(),
            position_points: LogicalPoint::default(),
            display_id: None,
            visible: false,
        }
    }
}

/// Synchronously polls the current system cursor on a platform worker.
pub trait CursorSource {
    /// Returns the current shape, hotspot, position and visibility.
    fn poll(&mut self) -> Result<CursorState>;
}

/// Public APIs cannot distinguish a never-requested macOS grant from a denial.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PermissionStatus {
    /// Screen capture is authorized.
    Granted,
    /// Screen capture is not currently authorized.
    Denied,
}

/// Creates the native display capturer.
pub fn default_capturer() -> Result<Box<dyn Capturer>> {
    #[cfg(all(feature = "native", target_os = "android"))]
    return Ok(Box::new(android::AndroidCapturer::default()));
    #[cfg(all(feature = "native", target_os = "macos"))]
    return Ok(Box::new(macos::MacCapturer::default()));
    #[cfg(all(feature = "native", target_os = "windows"))]
    return Ok(Box::new(windows::WindowsCapturer::default()));
    #[cfg(all(feature = "native", target_os = "linux"))]
    return Ok(Box::new(linux::X11Capturer::default()));
    #[cfg(not(all(
        feature = "native",
        any(
            target_os = "macos",
            target_os = "windows",
            target_os = "linux",
            target_os = "android"
        )
    )))]
    Err(CaptureError::Unsupported)
}

/// Creates the native cursor source.
pub fn default_cursor_source() -> Result<Box<dyn CursorSource>> {
    #[cfg(all(feature = "native", target_os = "android"))]
    return Ok(Box::new(android::HiddenCursor));
    #[cfg(all(feature = "native", target_os = "macos"))]
    return Ok(Box::new(macos::MacCursorSource));
    #[cfg(all(feature = "native", target_os = "windows"))]
    return Ok(Box::new(windows::WindowsCursorSource::default()));
    #[cfg(all(feature = "native", target_os = "linux"))]
    return Ok(Box::new(linux::X11CursorSource::new()?));
    #[cfg(not(all(
        feature = "native",
        any(
            target_os = "macos",
            target_os = "windows",
            target_os = "linux",
            target_os = "android"
        )
    )))]
    Err(CaptureError::Unsupported)
}

/// Subscribes to the process's shared native desktop cursor sampler.
pub fn shared_cursor() -> CursorReader {
    #[cfg(all(feature = "native", target_os = "windows"))]
    return windows::shared_cursor(None);
    #[cfg(not(all(feature = "native", target_os = "windows")))]
    {
        static CURSOR: std::sync::OnceLock<CursorReader> = std::sync::OnceLock::new();
        CURSOR
            .get_or_init(|| {
                #[cfg(all(feature = "native", target_os = "macos"))]
                return macos::shared_cursor();
                #[cfg(all(feature = "native", target_os = "linux"))]
                return linux::shared_cursor();
                #[cfg(not(all(
                    feature = "native",
                    any(target_os = "macos", target_os = "linux")
                )))]
                CursorReader::fixed(CursorState::hidden())
            })
            .clone()
    }
}

/// Initializes the Windows cursor sampler with the desktop helper's display inventory.
#[cfg(all(feature = "native", target_os = "windows"))]
pub fn shared_windows_cursor_with_layout(
    display_at: impl Fn(Point) -> Option<DisplayInfo> + Send + 'static,
) -> CursorReader {
    windows::shared_cursor(Some(Box::new(display_at)))
}

/// Checks screen-recording authorization without prompting.
pub fn permission_status() -> PermissionStatus {
    #[cfg(all(feature = "native", target_os = "android"))]
    return if android::is_authorized() {
        PermissionStatus::Granted
    } else {
        PermissionStatus::Denied
    };
    #[cfg(all(feature = "native", target_os = "macos"))]
    return macos::permission_status();
    #[cfg(not(all(feature = "native", any(target_os = "macos", target_os = "android"))))]
    PermissionStatus::Granted
}

/// Requests screen-recording authorization on macOS; other platforms are granted.
pub fn request_permission() -> PermissionStatus {
    #[cfg(all(feature = "native", target_os = "macos"))]
    return macos::request_permission();
    #[cfg(not(all(feature = "native", target_os = "macos")))]
    permission_status()
}
