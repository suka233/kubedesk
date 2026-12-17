/// Phase of a single pen pointer.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PenPhase {
    /// The pen is in range without contact.
    Hover,
    /// The pen touched the display.
    Down,
    /// The pen moved while touching the display.
    Move,
    /// The pen lifted.
    Up,
    /// The current contact was interrupted.
    Cancel,
    /// The pen left hover range.
    Leave,
}

/// A pen sample in global physical screen pixels.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct PenSample {
    pub x: i32,
    pub y: i32,
    pub phase: PenPhase,
    /// Normalized pressure when the device reports it.
    pub pressure: Option<f32>,
    /// Tilt about each screen axis in degrees, when available.
    pub tilt: (Option<i32>, Option<i32>),
}

/// Whether the OS exposes the native synthetic pen APIs.
pub fn native_pen_available() -> bool {
    #[cfg(windows)]
    {
        windows::available()
    }
    #[cfg(not(windows))]
    {
        false
    }
}

#[cfg(windows)]
mod windows;
#[cfg(windows)]
pub use windows::WindowsPen;

#[cfg(any(windows, test))]
impl PenSample {
    fn windows_position(self, origin: (i32, i32)) -> (i32, i32) {
        (
            self.x.saturating_sub(origin.0),
            self.y.saturating_sub(origin.1),
        )
    }

    fn windows_pressure(self) -> Option<u32> {
        self.pressure
            .map(|value| (value.clamp(0.0, 1.0) * 1024.0).round() as u32)
    }
}

#[cfg(test)]
#[test]
fn physical_pen_position_and_pressure_match_windows_units() {
    let mut sample = PenSample {
        x: -500,
        y: 600,
        phase: PenPhase::Down,
        pressure: Some(0.625),
        tilt: (None, None),
    };
    assert_eq!(sample.windows_position((-1920, -200)), (1420, 800));
    assert_eq!(sample.windows_pressure(), Some(640));
    sample.pressure = Some(1.0);
    assert_eq!(sample.windows_pressure(), Some(1024));
    sample.pressure = None;
    assert_eq!(sample.windows_pressure(), None);
}
