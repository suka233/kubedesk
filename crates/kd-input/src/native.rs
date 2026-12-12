use crate::HidUsage;

#[cfg(target_os = "macos")]
use crate::macos::Platform;
#[cfg(target_os = "windows")]
use crate::windows::Platform;

/// Errors reported at the input boundary or by the operating system.
#[derive(Debug, thiserror::Error)]
pub enum InputError {
    /// The supplied display list is empty, duplicated, or contains invalid geometry.
    #[error("invalid display geometry: {0}")]
    InvalidGeometry(&'static str),
    /// The requested display is absent from the constructor's display list.
    #[error("unknown display: {0}")]
    UnknownDisplay(u64),
    /// Display-local coordinates must be finite and inside the pixel rectangle.
    #[error("coordinates are outside the display")]
    InvalidCoordinates,
    /// Scroll distances must be finite and representable by the native API.
    #[error("invalid scroll distance")]
    InvalidScroll,
    /// The OS has no injectable equivalent for this physical usage.
    #[error("unsupported HID usage: {raw:#010x}", raw = .0.0)]
    UnsupportedKey(HidUsage),
    /// Accessibility access has not been granted to this process.
    #[error("accessibility permission is required for input injection")]
    PermissionDenied,
    /// Text would release a character currently held by `key_char`.
    #[error("text includes a character that is already held")]
    CharacterHeld,
    /// Native injection is unavailable on the current target.
    #[error("native input injection is unavailable on this platform")]
    UnsupportedPlatform,
    /// The system rejected an operation.
    #[error("{operation}: {source}")]
    Os {
        /// Operation that failed.
        operation: &'static str,
        /// Native error, when available.
        #[source]
        source: std::io::Error,
    },
    /// SendInput may accept only a prefix; held inputs remain tracked for cleanup.
    #[error("SendInput accepted {sent} of {expected} events (system error {error_code})")]
    PartialInjection {
        /// Number of events accepted.
        sent: u32,
        /// Number of events requested.
        expected: u32,
        /// GetLastError value; zero can indicate an integrity-level restriction.
        error_code: u32,
    },
}

/// Result returned by input operations.
pub type Result<T> = std::result::Result<T, InputError>;

/// Display geometry provided by the caller; it has no capture-crate dependency.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct DisplayGeometry {
    /// Caller-owned display identifier.
    pub id: u64,
    /// Captured display width in physical pixels.
    pub pixel_width: u32,
    /// Captured display height in physical pixels.
    pub pixel_height: u32,
    /// Physical pixels per logical point on macOS; informational on Windows.
    pub scale_factor: f64,
    /// Global top-left X, in macOS Quartz points or Windows physical pixels.
    pub origin_x: f64,
    /// Global top-left Y, in macOS Quartz points or Windows physical pixels.
    pub origin_y: f64,
}

/// Supported mouse buttons.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum MouseButton {
    /// Primary button.
    Left,
    /// Secondary button.
    Right,
    /// Wheel/middle button.
    Middle,
    /// First auxiliary button.
    Back,
    /// Second auxiliary button.
    Forward,
}

/// Unit for scroll distances. Positive X scrolls right; positive Y scrolls up.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum ScrollUnit {
    /// Physical pixels.
    Pixel,
    /// Wheel lines; Windows sends one WHEEL_DELTA (120) per unit.
    Line,
}

/// Contact phase of a pixel scroll gesture.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum ScrollPhase {
    /// The scroll gesture started.
    Began,
    /// The contact moved.
    Changed,
    /// The contact was lifted.
    Ended,
    /// The gesture was interrupted.
    Cancelled,
}

/// Phase of a momentum scroll driven by the controller.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum MomentumPhase {
    /// The first momentum event.
    Began,
    /// Another momentum frame.
    Continued,
    /// The last momentum event.
    Ended,
}

/// Input access status for the current process.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum PermissionStatus {
    /// The process may post input (Windows can still reject elevated targets).
    Granted,
    /// macOS Accessibility permission is missing.
    Denied,
    /// There is no native backend for this target.
    Unsupported,
}

/// A synchronous, ordered input stream, normally owned by one session.
///
/// Call `release_all` on disconnect and before transferring ownership to another
/// session. Native implementations also attempt cleanup when dropped. Calls
/// preserve the caller's key and modifier ordering. A failed operation can have
/// partially posted events; cleanup can be retried.
pub trait InputInjector {
    /// Whether this injector uses the macOS desktop's keyboard input sources.
    #[cfg(target_os = "macos")]
    fn uses_system_input_sources(&self) -> bool {
        false
    }

    /// Current platform obstacle, queried without injecting an event or displaying UI.
    fn status(&mut self) -> Option<InputIssue> {
        None
    }
    /// Moves within a display's physical pixel rectangle, with top-left origin.
    fn mouse_move(&mut self, display: u64, x: f64, y: f64) -> Result<()>;

    /// Whether this backend can inject signed relative pointer movement.
    fn supports_relative_mouse(&self) -> bool {
        false
    }

    /// Moves the pointer by a signed physical-pixel delta.
    fn mouse_move_relative(&mut self, _display: u64, _dx: i32, _dy: i32) -> Result<()> {
        Err(InputError::UnsupportedPlatform)
    }

    /// Refreshes the position used by a button or wheel event without moving the cursor.
    fn sync_pointer_position(&mut self) -> Result<()> {
        Ok(())
    }

    /// Moves within a host-owned private workspace, in Quartz desktop points.
    fn mouse_move_workspace(&mut self, _x: f64, _y: f64) -> Result<()> {
        Err(InputError::UnsupportedPlatform)
    }
    /// Presses or releases a mouse button.
    fn mouse_button(&mut self, button: MouseButton, down: bool) -> Result<()>;
    /// Ends a drag in its original application without routing a click through the current window.
    fn cancel_app_view_button(&mut self, _button: MouseButton, _pid: u32) -> Result<()> {
        Err(InputError::UnsupportedPlatform)
    }
    /// Scrolls on both axes in the given units; fractional deltas accumulate.
    fn mouse_wheel(&mut self, dx: f64, dy: f64, unit: ScrollUnit) -> Result<()>;
    /// Scrolls in pixels with optional gesture and momentum phases.
    fn scroll(
        &mut self,
        dx: f64,
        dy: f64,
        _phase: Option<ScrollPhase>,
        _momentum: Option<MomentumPhase>,
    ) -> Result<()> {
        if dx == 0.0 && dy == 0.0 {
            return Ok(());
        }
        self.mouse_wheel(dx, dy, ScrollUnit::Pixel)
    }
    /// Injects a physical key; the receiving OS interprets its own layout.
    fn key(&mut self, hid_usage: HidUsage, down: bool) -> Result<()>;
    /// Injects a Unicode scalar, independent of the receiving keyboard layout.
    fn key_char(&mut self, ch: char, down: bool) -> Result<()>;
    /// Injects committed Unicode text as balanced character events.
    fn text(&mut self, text: &str) -> Result<()>;
    /// Releases held characters, keys, and buttons in reverse press order.
    /// All releases are attempted even if an earlier release fails.
    fn release_all(&mut self) -> Result<()>;
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
#[cfg(any(target_os = "macos", target_os = "windows", target_os = "linux", test))]
pub(crate) enum HeldInput {
    Key(HidUsage),
    Char(char),
    Button(MouseButton),
}

#[derive(Default)]
#[cfg(any(target_os = "macos", target_os = "windows", target_os = "linux", test))]
pub(crate) struct HeldInputs(Vec<HeldInput>);

#[cfg(any(target_os = "macos", target_os = "windows", target_os = "linux", test))]
impl HeldInputs {
    pub(crate) fn press(&mut self, input: HeldInput) -> bool {
        let repeated = self.0.contains(&input);
        if !repeated {
            self.0.push(input);
        }
        repeated
    }

    pub(crate) fn remove(&mut self, input: HeldInput) {
        self.0.retain(|held| *held != input);
    }

    #[cfg(any(target_os = "macos", target_os = "linux"))]
    pub(crate) fn iter(&self) -> impl Iterator<Item = HeldInput> + '_ {
        self.0.iter().copied()
    }

    pub(crate) fn release_all_with(
        &mut self,
        mut release: impl FnMut(HeldInput, &Self) -> Result<()>,
    ) -> Result<()> {
        let mut first_error = None;
        for input in self.0.clone().into_iter().rev() {
            match release(input, self) {
                Ok(()) => self.remove(input),
                Err(error) => {
                    if first_error.is_none() {
                        first_error = Some(error);
                    }
                }
            }
        }
        first_error.map_or(Ok(()), Err)
    }
}

#[cfg(any(
    target_os = "macos",
    target_os = "windows",
    all(target_os = "linux", feature = "uinput"),
    test
))]
pub(crate) struct Displays(Vec<DisplayGeometry>);

#[cfg(any(
    target_os = "macos",
    target_os = "windows",
    all(target_os = "linux", feature = "uinput"),
    test
))]
impl Displays {
    pub(crate) fn new(displays: Vec<DisplayGeometry>) -> Result<Self> {
        if displays.is_empty() {
            return Err(InputError::InvalidGeometry("empty display list"));
        }
        for (index, display) in displays.iter().enumerate() {
            if display.pixel_width == 0 || display.pixel_height == 0 {
                return Err(InputError::InvalidGeometry("zero pixel dimensions"));
            }
            if !display.scale_factor.is_finite() || display.scale_factor <= 0.0 {
                return Err(InputError::InvalidGeometry("invalid scale factor"));
            }
            let right = display.origin_x + f64::from(display.pixel_width) / display.scale_factor;
            let bottom = display.origin_y + f64::from(display.pixel_height) / display.scale_factor;
            if !display.origin_x.is_finite()
                || !display.origin_y.is_finite()
                || !right.is_finite()
                || !bottom.is_finite()
                || right <= display.origin_x
                || bottom <= display.origin_y
                || display.origin_x.abs() > f64::from(i32::MAX) / 2.0
                || display.origin_y.abs() > f64::from(i32::MAX) / 2.0
            {
                return Err(InputError::InvalidGeometry(
                    "invalid desktop position or extent",
                ));
            }
            if displays[..index].iter().any(|other| other.id == display.id) {
                return Err(InputError::InvalidGeometry("duplicate display identifier"));
            }
        }
        Ok(Self(displays))
    }

    pub(crate) fn point(&self, id: u64, x: f64, y: f64, logical: bool) -> Result<(f64, f64)> {
        let display = self
            .0
            .iter()
            .find(|display| display.id == id)
            .ok_or(InputError::UnknownDisplay(id))?;
        if !x.is_finite()
            || !y.is_finite()
            || x < 0.0
            || y < 0.0
            || x >= f64::from(display.pixel_width)
            || y >= f64::from(display.pixel_height)
        {
            return Err(InputError::InvalidCoordinates);
        }
        let scale = if logical { display.scale_factor } else { 1.0 };
        Ok((display.origin_x + x / scale, display.origin_y + y / scale))
    }

    #[cfg(target_os = "macos")]
    pub(crate) fn relative_point(
        &self,
        id: u64,
        position: (f64, f64),
        dx: i32,
        dy: i32,
    ) -> Result<(f64, f64)> {
        let display = self
            .0
            .iter()
            .find(|display| display.id == id)
            .ok_or(InputError::UnknownDisplay(id))?;
        let scale = display.scale_factor;
        Ok((
            (position.0 + f64::from(dx) / scale).clamp(
                display.origin_x,
                display.origin_x + f64::from(display.pixel_width - 1) / scale,
            ),
            (position.1 + f64::from(dy) / scale).clamp(
                display.origin_y,
                display.origin_y + f64::from(display.pixel_height - 1) / scale,
            ),
        ))
    }

    #[cfg(any(
        target_os = "windows",
        all(target_os = "linux", feature = "uinput"),
        test
    ))]
    pub(crate) fn normalized(&self, id: u64, x: f64, y: f64) -> Result<(i32, i32)> {
        let (x, y) = self.point(id, x, y, false)?;
        let left = self
            .0
            .iter()
            .map(|d| d.origin_x)
            .fold(f64::INFINITY, f64::min);
        let top = self
            .0
            .iter()
            .map(|d| d.origin_y)
            .fold(f64::INFINITY, f64::min);
        let right = self
            .0
            .iter()
            .map(|d| d.origin_x + f64::from(d.pixel_width))
            .fold(f64::NEG_INFINITY, f64::max);
        let bottom = self
            .0
            .iter()
            .map(|d| d.origin_y + f64::from(d.pixel_height))
            .fold(f64::NEG_INFINITY, f64::max);
        let normalize = |value: f64, origin: f64, span: f64| {
            if span <= 1.0 {
                0
            } else {
                (((value - origin) / (span - 1.0) * 65535.0)
                    .round()
                    .clamp(0.0, 65535.0)) as i32
            }
        };
        Ok((
            normalize(x, left, right - left),
            normalize(y, top, bottom - top),
        ))
    }
}

/// Accumulates fractional native wheel units, preserving sub-unit input.
#[derive(Default)]
#[cfg(any(target_os = "macos", target_os = "windows", test))]
pub(crate) struct WheelAccumulator {
    pub(crate) x: f64,
    pub(crate) y: f64,
}

#[cfg(any(target_os = "macos", target_os = "windows", test))]
impl WheelAccumulator {
    pub(crate) fn preview(&self, dx: f64, dy: f64) -> Result<(i32, i32, f64, f64)> {
        let x = self.x + dx;
        let y = self.y + dy;
        if !x.is_finite()
            || !y.is_finite()
            || x.abs() > f64::from(i32::MAX)
            || y.abs() > f64::from(i32::MAX)
        {
            return Err(InputError::InvalidScroll);
        }
        Ok((x.trunc() as i32, y.trunc() as i32, x.fract(), y.fract()))
    }
}

#[cfg(any(target_os = "windows", test))]
pub(crate) fn windows_pixel_wheel_factor(units: u32, unit_pixels: f64, page_pixels: f64) -> f64 {
    match units {
        0 => 0.0,
        // WHEEL_PAGESCROLL. The focused app's viewport size is unknown.
        u32::MAX => 120.0 / page_pixels,
        _ => 120.0 / (f64::from(units) * unit_pixels),
    }
}

/// Native backend with held-input tracking and best-effort drop cleanup.
#[cfg(any(target_os = "macos", target_os = "windows"))]
pub struct NativeInjector {
    displays: Displays,
    held: HeldInputs,
    platform: Platform,
}

#[cfg(any(target_os = "macos", target_os = "windows"))]
impl NativeInjector {
    /// Creates a session injector from the caller's current display snapshot.
    /// Recreate it after a display layout change. Construction checks permission.
    pub fn new(displays: Vec<DisplayGeometry>) -> Result<Self> {
        let displays = Displays::new(displays)?;
        Ok(Self {
            displays,
            held: HeldInputs::default(),
            platform: Platform::new()?,
        })
    }

    /// Moves the pointer in physical pixels on a Windows session's input desktop.
    #[cfg(target_os = "windows")]
    pub fn with_physical_cursor(displays: Vec<DisplayGeometry>) -> Result<Self> {
        let mut injector = Self::new(displays)?;
        injector.platform.physical_cursor = true;
        Ok(injector)
    }

    fn emit(&mut self, input: HeldInput, down: bool) -> Result<()> {
        self.platform.check(input)?;
        // Track before FFI: a failed batch can still have posted a prefix.
        let repeated = down && self.held.press(input);
        self.platform.emit(input, down, repeated, &self.held)?;
        if !down {
            self.held.remove(input);
        }
        Ok(())
    }
}

#[cfg(any(target_os = "macos", target_os = "windows"))]
impl InputInjector for NativeInjector {
    #[cfg(target_os = "macos")]
    fn uses_system_input_sources(&self) -> bool {
        true
    }

    fn status(&mut self) -> Option<InputIssue> {
        injection_issue()
    }
    fn mouse_move(&mut self, display: u64, x: f64, y: f64) -> Result<()> {
        self.platform
            .mouse_move(&self.displays, display, x, y, &self.held)
    }

    fn supports_relative_mouse(&self) -> bool {
        true
    }

    fn mouse_move_relative(&mut self, display: u64, dx: i32, dy: i32) -> Result<()> {
        #[cfg(target_os = "macos")]
        return self
            .platform
            .mouse_move_relative(&self.displays, display, dx, dy, &self.held);
        #[cfg(target_os = "windows")]
        {
            let _ = display;
            self.platform.mouse_move_relative(dx, dy)
        }
    }

    #[cfg(target_os = "macos")]
    fn sync_pointer_position(&mut self) -> Result<()> {
        self.platform.sync_pointer_position()
    }

    #[cfg(target_os = "macos")]
    fn mouse_move_workspace(&mut self, x: f64, y: f64) -> Result<()> {
        self.platform.move_pointer(x, y, &self.held)
    }

    fn mouse_button(&mut self, button: MouseButton, down: bool) -> Result<()> {
        self.emit(HeldInput::Button(button), down)
    }

    #[cfg(target_os = "macos")]
    fn cancel_app_view_button(&mut self, button: MouseButton, pid: u32) -> Result<()> {
        self.platform
            .cancel_app_view_button(button, pid, &self.held)?;
        self.held.remove(HeldInput::Button(button));
        Ok(())
    }

    fn mouse_wheel(&mut self, dx: f64, dy: f64, unit: ScrollUnit) -> Result<()> {
        self.platform.mouse_wheel(dx, dy, unit, &self.held)
    }

    #[cfg(target_os = "macos")]
    fn scroll(
        &mut self,
        dx: f64,
        dy: f64,
        phase: Option<ScrollPhase>,
        momentum: Option<MomentumPhase>,
    ) -> Result<()> {
        self.platform
            .scroll(dx, dy, ScrollUnit::Pixel, (phase, momentum), &self.held)
    }

    fn key(&mut self, hid_usage: HidUsage, down: bool) -> Result<()> {
        self.emit(HeldInput::Key(hid_usage), down)
    }

    fn key_char(&mut self, ch: char, down: bool) -> Result<()> {
        self.emit(HeldInput::Char(ch), down)
    }

    fn text(&mut self, text: &str) -> Result<()> {
        if text
            .chars()
            .any(|ch| self.held.0.contains(&HeldInput::Char(ch)))
        {
            return Err(InputError::CharacterHeld);
        }
        for ch in text.chars() {
            self.key_char(ch, true)?;
            self.key_char(ch, false)?;
        }
        Ok(())
    }

    fn release_all(&mut self) -> Result<()> {
        let platform = &mut self.platform;
        #[cfg(target_os = "macos")]
        let scroll = platform.release_scroll(&self.held);
        let held = self
            .held
            .release_all_with(|input, held| platform.emit(input, false, false, held));
        #[cfg(target_os = "macos")]
        return scroll.and(held);
        #[cfg(target_os = "windows")]
        held
    }
}

#[cfg(any(target_os = "macos", target_os = "windows"))]
impl Drop for NativeInjector {
    fn drop(&mut self) {
        if let Err(error) = self.release_all() {
            tracing::warn!(%error, "failed to release held input during cleanup");
        }
    }
}

/// Creates a native injector. Unsupported targets return an explicit error.
pub fn create_injector(displays: Vec<DisplayGeometry>) -> Result<Box<dyn InputInjector>> {
    #[cfg(target_os = "android")]
    return Ok(Box::new(crate::android::AndroidInjector::new(displays)?));
    #[cfg(target_os = "linux")]
    return Ok(Box::new(crate::linux::X11Injector::new(displays)?));
    #[cfg(any(target_os = "macos", target_os = "windows"))]
    {
        Ok(Box::new(NativeInjector::new(displays)?))
    }
    #[cfg(not(any(
        target_os = "macos",
        target_os = "windows",
        target_os = "linux",
        target_os = "android"
    )))]
    {
        let _ = displays;
        Err(InputError::UnsupportedPlatform)
    }
}

/// Checks input access without displaying a prompt.
pub fn permission_status() -> PermissionStatus {
    #[cfg(target_os = "android")]
    return crate::android::permission_status();
    #[cfg(target_os = "linux")]
    return crate::linux::permission_status();
    #[cfg(target_os = "macos")]
    {
        crate::macos::permission_status()
    }
    #[cfg(target_os = "windows")]
    {
        PermissionStatus::Granted
    }
    #[cfg(not(any(
        target_os = "macos",
        target_os = "windows",
        target_os = "linux",
        target_os = "android"
    )))]
    {
        PermissionStatus::Unsupported
    }
}

/// Requests macOS Accessibility access; the prompt is asynchronous.
/// Recheck `permission_status` after the user changes system settings.
pub fn request_permission() -> PermissionStatus {
    #[cfg(target_os = "macos")]
    {
        crate::macos::request_permission()
    }
    #[cfg(not(target_os = "macos"))]
    {
        permission_status()
    }
}

/// Reads all active displays, with the primary display first, for input demos.
/// Windows coordinates are read in physical pixels without changing process DPI
/// awareness. Applications with capture data should pass their own snapshot.
pub fn display_geometries() -> Result<Vec<DisplayGeometry>> {
    #[cfg(target_os = "linux")]
    return crate::linux::display_geometries();
    #[cfg(any(target_os = "macos", target_os = "windows"))]
    {
        Platform::display_geometries()
    }
    #[cfg(not(any(target_os = "macos", target_os = "windows", target_os = "linux")))]
    {
        Err(InputError::UnsupportedPlatform)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn display(
        id: u64,
        origin_x: f64,
        origin_y: f64,
        width: u32,
        height: u32,
        scale: f64,
    ) -> DisplayGeometry {
        DisplayGeometry {
            id,
            origin_x,
            origin_y,
            pixel_width: width,
            pixel_height: height,
            scale_factor: scale,
        }
    }

    #[test]
    fn retina_uses_display_local_scaling_and_preserves_global_origins() {
        let displays = Displays::new(vec![
            display(1, 0.0, 0.0, 3840, 2160, 2.0),
            display(2, -1280.0, -120.0, 2560, 1440, 2.0),
        ])
        .expect("display list");
        assert_eq!(
            displays.point(1, 1920.0, 1080.0, true).expect("center"),
            (960.0, 540.0)
        );
        assert_eq!(
            displays
                .point(2, 256.0, 240.0, true)
                .expect("second display"),
            (-1152.0, 0.0)
        );
        assert_eq!(
            displays.point(2, 256.0, 240.0, false).expect("physical"),
            (-1024.0, 120.0)
        );
    }

    #[test]
    fn windows_virtual_desktop_endpoints_and_single_pixel_axes() {
        let displays = Displays::new(vec![
            display(1, 0.0, 0.0, 1920, 1080, 1.5),
            display(2, -1280.0, -240.0, 1280, 1024, 1.0),
        ])
        .expect("display list");
        assert_eq!(displays.normalized(2, 0.0, 0.0).expect("top left"), (0, 0));
        assert_eq!(
            displays
                .normalized(1, 1919.0, 1079.0)
                .expect("bottom right"),
            (65535, 65535)
        );
        let one = Displays::new(vec![display(3, -1.0, 0.0, 1, 1, 1.0)]).expect("single pixel");
        assert_eq!(one.normalized(3, 0.0, 0.0).expect("point"), (0, 0));
    }

    #[test]
    fn geometry_and_coordinates_are_checked_at_the_boundary() {
        assert!(Displays::new(vec![]).is_err());
        let valid = display(1, 0.0, 0.0, 1920, 1080, 1.0);
        for bad in [
            DisplayGeometry {
                pixel_width: 0,
                ..valid
            },
            DisplayGeometry {
                pixel_height: 0,
                ..valid
            },
            DisplayGeometry {
                scale_factor: 0.0,
                ..valid
            },
            DisplayGeometry {
                scale_factor: f64::NAN,
                ..valid
            },
            DisplayGeometry {
                origin_x: f64::INFINITY,
                ..valid
            },
            DisplayGeometry {
                origin_y: f64::NAN,
                ..valid
            },
            DisplayGeometry {
                scale_factor: f64::MIN_POSITIVE,
                ..valid
            },
        ] {
            assert!(Displays::new(vec![bad]).is_err());
        }
        assert!(Displays::new(vec![valid, valid]).is_err());
        let displays = Displays::new(vec![valid]).expect("display");
        for (x, y) in [
            (-1.0, 0.0),
            (1920.0, 0.0),
            (0.0, 1080.0),
            (f64::NAN, 0.0),
            (0.0, f64::INFINITY),
        ] {
            assert!(matches!(
                displays.point(1, x, y, true),
                Err(InputError::InvalidCoordinates)
            ));
        }
        assert!(matches!(
            displays.point(2, 0.0, 0.0, true),
            Err(InputError::UnknownDisplay(2))
        ));
    }

    #[test]
    fn repeated_down_is_released_once_in_reverse_press_order() {
        let control = HeldInput::Key(HidUsage::keyboard(0xe0));
        let shift = HeldInput::Key(HidUsage::keyboard(0xe1));
        let letter = HeldInput::Key(HidUsage::keyboard(4));
        let character = HeldInput::Char('😀');
        let button = HeldInput::Button(MouseButton::Left);
        let mut held = HeldInputs::default();
        for input in [control, shift, letter, character, button] {
            assert!(!held.press(input));
        }
        assert!(held.press(letter));
        let mut released = Vec::new();
        held.release_all_with(|input, _| {
            released.push(input);
            Ok(())
        })
        .expect("cleanup");
        assert_eq!(released, [button, character, letter, shift, control]);
        assert!(held.0.is_empty());
        held.release_all_with(|_, _| panic!("cleanup must be idempotent"))
            .expect("empty cleanup");
    }

    #[test]
    fn release_failure_does_not_skip_other_keys_and_can_be_retried() {
        let control = HeldInput::Key(HidUsage::keyboard(0xe0));
        let letter = HeldInput::Key(HidUsage::keyboard(4));
        let mut held = HeldInputs::default();
        held.press(control);
        held.press(letter);
        let mut attempted = Vec::new();
        let result = held.release_all_with(|input, _| {
            attempted.push(input);
            if input == letter {
                Err(InputError::PermissionDenied)
            } else {
                Ok(())
            }
        });
        assert!(result.is_err());
        assert_eq!(attempted, [letter, control]);
        assert_eq!(held.0, [letter]);
        held.release_all_with(|input, _| {
            assert_eq!(input, letter);
            Ok(())
        })
        .expect("retry");
        assert!(held.0.is_empty());
    }

    #[test]
    fn fractional_wheel_input_and_native_limits_are_preserved() {
        let mut accumulator = WheelAccumulator::default();
        for _ in 0..3 {
            let (x, y, rx, ry) = accumulator.preview(0.25, -0.25).expect("fraction");
            assert_eq!((x, y), (0, 0));
            accumulator.x = rx;
            accumulator.y = ry;
        }
        let (x, y, rx, ry) = accumulator.preview(0.25, -0.25).expect("whole unit");
        assert_eq!((x, y, rx, ry), (1, -1, 0.0, 0.0));
        for (x, y) in [(f64::NAN, 0.0), (0.0, f64::INFINITY), (f64::MAX, 0.0)] {
            assert!(accumulator.preview(x, y).is_err());
        }
    }

    #[test]
    fn windows_scroll_respects_system_settings_and_preserves_sub_tick_input() {
        let horizontal = windows_pixel_wheel_factor(3, 8.0, 1920.0);
        let vertical = windows_pixel_wheel_factor(3, 40.0, 1080.0);
        assert_eq!((horizontal, vertical), (5.0, 1.0));
        let mut accumulator = WheelAccumulator::default();
        for _ in 0..3 {
            let (x, y, rx, ry) = accumulator
                .preview(0.05 * horizontal, -0.25 * vertical)
                .unwrap();
            assert_eq!((x, y), (0, 0));
            accumulator.x = rx;
            accumulator.y = ry;
        }
        assert_eq!(
            accumulator
                .preview(0.05 * horizontal, -0.25 * vertical)
                .unwrap(),
            (1, -1, 0.0, 0.0),
        );
        assert_eq!(windows_pixel_wheel_factor(1, 40.0, 1080.0), 3.0);
        assert_eq!(windows_pixel_wheel_factor(0, 40.0, 1080.0), 0.0);
        assert_eq!(
            windows_pixel_wheel_factor(u32::MAX, 40.0, 1080.0),
            120.0 / 1080.0
        );
    }
}

/// A platform obstacle to applying authorized input.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum InputIssue {
    /// macOS Accessibility access is absent.
    AccessibilityMissing,
    /// Windows input desktop is secure or cannot be opened by this process.
    SecureDesktop,
    /// The foreground process is elevated above this process.
    ElevatedWindow,
    /// Repeated injection or native initialization failed.
    InjectionFailed,
}

/// Checks the current process's input environment without posting input.
pub fn injection_issue() -> Option<InputIssue> {
    #[cfg(target_os = "macos")]
    if permission_status() == PermissionStatus::Denied {
        return Some(InputIssue::AccessibilityMissing);
    }
    #[cfg(target_os = "windows")]
    return crate::windows::injection_issue();
    #[cfg(not(target_os = "windows"))]
    None
}
