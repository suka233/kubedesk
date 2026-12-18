use kd_input::{DisplayGeometry, InputInjector, capture};
use kd_proto::v1::{self as wire, session_message::Payload};

use super::{
    Error, Result,
    layout::{self, Located},
};

/// The interactive desktop used by a keyboard and mouse sharing service.
pub trait Desktop {
    /// Whether to browse for devices and advertise the local node.
    fn advertise_lan(&self) -> bool {
        true
    }
    #[cfg(feature = "clipboard")]
    /// Whether transfers can synchronize the desktop clipboard.
    fn clipboard_enabled(&self) -> bool {
        false
    }
    #[cfg(feature = "clipboard")]
    /// Opens the clipboard for the login that owns this transfer.
    fn clipboard_factory(&self) -> Option<kd_session::runtime::ClipboardFactory> {
        None
    }
    /// Reports capture permission and interactive desktop availability.
    fn status(&self) -> capture::Status;
    /// Requests OS permission to monitor physical input.
    fn request_input_monitoring(&self) {}
    /// Samples the physical pointer and shortcut keys without capturing input.
    fn cursor(&self) -> Option<capture::Cursor>;
    /// Updates the display inventory and reports a desktop or geometry change.
    fn refresh_displays(&mut self) -> bool;
    /// The most recent display inventory in physical pixels.
    fn displays(&self) -> &[DisplayGeometry];
    /// Starts exclusive capture with the configured emergency release shortcut.
    fn start(&mut self, hotkey: &str) -> Result<()>;
    /// Releases capture, optionally restoring the pointer position.
    fn stop(&mut self, point: Option<capture::Point>);
    /// Renews an active capture lease.
    fn renew(&self) {}
    /// Reads the next captured event without waiting for input.
    fn event(&self) -> Option<capture::Event>;
    /// Places the pointer on a display at a point in the sharing layout.
    fn place(&mut self, screen: &wire::KvmScreen, point: capture::Point) -> Result<()>;
    /// Validates and applies a key, button or wheel event from the current peer.
    fn inject(&mut self, payload: Payload) -> Result<()>;
    /// Releases keys and buttons held by the peer.
    fn release(&mut self) -> Result<()>;
}

#[derive(Default)]
pub(super) struct Native {
    displays: Vec<DisplayGeometry>,
    capture: Option<capture::Capture>,
    injector: Option<Box<dyn InputInjector>>,
}

impl Native {
    fn injector(&mut self) -> Result<&mut (dyn InputInjector + 'static)> {
        if self.injector.is_none() {
            #[cfg(windows)]
            {
                self.injector = Some(Box::new(kd_input::NativeInjector::with_physical_cursor(
                    self.displays.clone(),
                )?));
            }
            #[cfg(not(windows))]
            {
                self.injector = Some(kd_input::create_injector(self.displays.clone())?);
            }
        }
        self.injector.as_deref_mut().ok_or(Error::Unsupported)
    }
}

impl Desktop for Native {
    #[cfg(feature = "clipboard")]
    fn clipboard_enabled(&self) -> bool {
        cfg!(feature = "clipboard")
    }
    fn status(&self) -> capture::Status {
        capture::status()
    }
    #[cfg(target_os = "macos")]
    fn request_input_monitoring(&self) {
        // The system can prompt the user while the sharing actor keeps polling status.
        tokio::task::spawn_blocking(capture::request_input_monitoring);
    }
    fn cursor(&self) -> Option<capture::Cursor> {
        capture::cursor()
    }
    fn refresh_displays(&mut self) -> bool {
        let displays = kd_input::display_geometries().unwrap_or_default();
        if displays == self.displays {
            return false;
        }
        let _ = self.release();
        self.injector.take();
        self.displays = displays;
        true
    }
    fn displays(&self) -> &[DisplayGeometry] {
        &self.displays
    }
    fn start(&mut self, hotkey: &str) -> Result<()> {
        self.capture = Some(capture::Capture::start(capture::Hotkey::parse(hotkey)?)?);
        Ok(())
    }
    fn stop(&mut self, point: Option<capture::Point>) {
        if let Some(capture) = self.capture.take() {
            capture.stop(point)
        }
    }
    fn renew(&self) {
        if let Some(capture) = &self.capture {
            capture.renew();
        }
    }
    fn event(&self) -> Option<capture::Event> {
        self.capture.as_ref()?.try_event()
    }
    fn place(&mut self, screen: &wire::KvmScreen, point: capture::Point) -> Result<()> {
        self.injector()?
            .mouse_move(screen.display_id, point.x - screen.x, point.y - screen.y)?;
        Ok(())
    }
    fn inject(&mut self, payload: Payload) -> Result<()> {
        kd_session::runtime::inject_kvm_input(self.injector()?, payload)?;
        Ok(())
    }
    fn release(&mut self) -> Result<()> {
        if let Some(injector) = &mut self.injector {
            injector.release_all()?;
        }
        Ok(())
    }
}

pub(super) fn screen(display: &DisplayGeometry) -> wire::KvmScreen {
    wire::KvmScreen {
        display_id: display.id,
        width: display.pixel_width,
        height: display.pixel_height,
        x: display.origin_x,
        y: display.origin_y,
    }
}

fn cursor_pixel(coordinate: f64, origin: f64, scale: f64, pixels: u32) -> f64 {
    let offset = (coordinate - origin) * scale;
    let pixels = f64::from(pixels);
    if offset >= pixels - scale && offset < pixels {
        pixels - 1.0
    } else {
        offset.floor()
    }
}

pub(super) fn observe(
    displays: &[DisplayGeometry],
    screens: &[wire::KvmScreen],
    point: capture::Point,
) -> Option<Located> {
    displays.iter().find_map(|display| {
        let screen = screens
            .iter()
            .find(|screen| screen.display_id == display.id)?;
        let origin = capture::desktop_point(*display, 0.0, 0.0);
        let scale = if cfg!(target_os = "macos") {
            display.scale_factor
        } else {
            1.0
        };
        let point = capture::Point {
            x: screen.x + cursor_pixel(point.x, origin.x, scale, display.pixel_width),
            y: screen.y + cursor_pixel(point.y, origin.y, scale, display.pixel_height),
        };
        layout::contains(screen, point).then_some(Located {
            display: display.id,
            point,
        })
    })
}

pub(super) fn restore(
    displays: &[DisplayGeometry],
    screens: &[wire::KvmScreen],
    position: &wire::KvmPosition,
) -> Option<capture::Point> {
    let point = layout::point_at(screens, position, 4.0)?;
    let screen = screens
        .iter()
        .find(|screen| screen.display_id == point.display)?;
    let display = displays
        .iter()
        .find(|display| display.id == point.display)?;
    Some(capture::desktop_point(
        *display,
        point.point.x - screen.x,
        point.point.y - screen.y,
    ))
}

pub(super) fn swap_modifiers(mut key: wire::KeyEvent) -> wire::KeyEvent {
    if key.mode() == wire::KeyMode::Mapped {
        key.usage_code = match key.usage_code {
            0xe0 | 0xe4 | 0x700e0 | 0x700e4 => key.usage_code + 3,
            0xe3 | 0xe7 | 0x700e3 | 0x700e7 => key.usage_code - 3,
            _ => key.usage_code,
        };
    }
    key.modifiers =
        (key.modifiers & !0x99) | ((key.modifiers & 0x11) << 3) | ((key.modifiers & 0x88) >> 3);
    key
}
