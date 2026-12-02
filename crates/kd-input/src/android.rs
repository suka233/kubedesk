//! AccessibilityService adapter installed by the Android application.

use crate::{
    DisplayGeometry, HidUsage, InputError, InputInjector, MouseButton, PermissionStatus, Result,
    ScrollUnit,
};
use std::sync::{Mutex, OnceLock};

/// Synchronous adapter to the application's service. Text is borrowed UTF-8 for
/// the duration of the call; the callback must copy it before returning.
pub type AccessibilityCallback = unsafe extern "C" fn(u32, f64, f64, *const u8, usize) -> bool;
fn bridge() -> &'static Mutex<Option<AccessibilityCallback>> {
    static BRIDGE: OnceLock<Mutex<Option<AccessibilityCallback>>> = OnceLock::new();
    BRIDGE.get_or_init(Mutex::default)
}
/// Registers the live service adapter, or removes it when the service stops.
pub fn set_callback(callback: Option<AccessibilityCallback>) {
    *bridge().lock().expect("accessibility bridge poisoned") = callback;
}
/// Whether the application has connected its system-authorized service.
pub fn permission_status() -> PermissionStatus {
    if bridge()
        .lock()
        .expect("accessibility bridge poisoned")
        .is_some()
    {
        PermissionStatus::Granted
    } else {
        PermissionStatus::Denied
    }
}
fn send(kind: u32, x: f64, y: f64, text: &str) -> Result<()> {
    let callback = *bridge().lock().expect("accessibility bridge poisoned");
    let callback = callback.ok_or(InputError::PermissionDenied)?;
    // SAFETY: registration guarantees a live synchronous callback; text stays borrowed here.
    if unsafe { callback(kind, x, y, text.as_ptr(), text.len()) } {
        Ok(())
    } else {
        Err(InputError::PermissionDenied)
    }
}

/// Ordered touch-pointer and text adapter for one captured phone display.
pub struct AndroidInjector {
    display: DisplayGeometry,
}
impl AndroidInjector {
    /// Builds an injector only while the accessibility service is connected.
    pub fn new(displays: Vec<DisplayGeometry>) -> Result<Self> {
        if permission_status() != PermissionStatus::Granted {
            return Err(InputError::PermissionDenied);
        }
        if displays.len() != 1 || displays[0].pixel_width == 0 || displays[0].pixel_height == 0 {
            return Err(InputError::InvalidGeometry(
                "Android requires one nonempty display",
            ));
        }
        Ok(Self {
            display: displays[0],
        })
    }
}
impl InputInjector for AndroidInjector {
    fn mouse_move(&mut self, display: u64, x: f64, y: f64) -> Result<()> {
        if display != self.display.id {
            return Err(InputError::UnknownDisplay(display));
        }
        if !x.is_finite()
            || !y.is_finite()
            || x < 0.0
            || y < 0.0
            || x >= f64::from(self.display.pixel_width)
            || y >= f64::from(self.display.pixel_height)
        {
            return Err(InputError::InvalidCoordinates);
        }
        send(
            0,
            x / f64::from(self.display.pixel_width),
            y / f64::from(self.display.pixel_height),
            "",
        )
    }
    fn mouse_button(&mut self, button: MouseButton, down: bool) -> Result<()> {
        let code = match button {
            MouseButton::Left => 0,
            MouseButton::Right => 1,
            _ => return Ok(()),
        };
        send(1, f64::from(code), if down { 1.0 } else { 0.0 }, "")
    }
    fn mouse_wheel(&mut self, dx: f64, dy: f64, unit: ScrollUnit) -> Result<()> {
        if !dx.is_finite() || !dy.is_finite() {
            return Err(InputError::InvalidScroll);
        }
        let multiplier = if unit == ScrollUnit::Line { 40.0 } else { 1.0 };
        send(
            2,
            dx * multiplier / f64::from(self.display.pixel_width),
            dy * multiplier / f64::from(self.display.pixel_height),
            "",
        )
    }
    fn key(&mut self, usage: HidUsage, down: bool) -> Result<()> {
        if !matches!(usage.0, 0x0007_0028..=0x0007_002a) {
            return Err(InputError::UnsupportedKey(usage));
        }
        send(3, f64::from(usage.0), if down { 1.0 } else { 0.0 }, "")
    }
    fn key_char(&mut self, ch: char, down: bool) -> Result<()> {
        if down {
            self.text(ch.encode_utf8(&mut [0; 4]))
        } else {
            Ok(())
        }
    }
    fn text(&mut self, text: &str) -> Result<()> {
        send(4, 0.0, 0.0, text)
    }
    fn release_all(&mut self) -> Result<()> {
        send(5, 0.0, 0.0, "")
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    static CALLS: Mutex<Vec<(u32, f64, f64, String)>> = Mutex::new(Vec::new());
    unsafe extern "C" fn callback(kind: u32, x: f64, y: f64, text: *const u8, len: usize) -> bool {
        // SAFETY: the injector calls with borrowed UTF-8 for this synchronous callback.
        let text = unsafe { std::str::from_utf8(std::slice::from_raw_parts(text, len)).unwrap() };
        CALLS.lock().unwrap().push((kind, x, y, text.into()));
        true
    }
    #[test]
    fn service_permission_and_capture_coordinate_mapping() {
        set_callback(None);
        assert!(AndroidInjector::new(Vec::new()).is_err());
        set_callback(Some(callback));
        let display = DisplayGeometry {
            id: 7,
            pixel_width: 540,
            pixel_height: 1200,
            scale_factor: 1.0,
            origin_x: 0.0,
            origin_y: 0.0,
        };
        let mut input = AndroidInjector::new(vec![display]).unwrap();
        assert!(input.mouse_move(8, 10.0, 20.0).is_err());
        assert!(input.mouse_move(7, f64::NAN, 20.0).is_err());
        input.mouse_move(7, 270.0, 300.0).unwrap();
        input.text("你好").unwrap();
        input
            .scroll(0.0, 0.0, Some(crate::ScrollPhase::Began), None)
            .unwrap();
        input
            .scroll(13.5, -30.0, Some(crate::ScrollPhase::Changed), None)
            .unwrap();
        input
            .scroll(0.0, 0.0, None, Some(crate::MomentumPhase::Ended))
            .unwrap();
        assert!(input.key(HidUsage(0x0007_0004), true).is_err());
        input.release_all().unwrap();
        let calls = CALLS.lock().unwrap();
        assert_eq!(calls[0], (0, 0.5, 0.25, String::new()));
        assert_eq!(calls[1].3, "你好");
        assert_eq!(calls[2], (2, 0.025, -0.025, String::new()));
        assert_eq!(calls.len(), 4);
        set_callback(None);
        assert!(input.text("blocked").is_err());
    }
}
