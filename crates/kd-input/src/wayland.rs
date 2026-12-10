use kd_portal::{InputEvent, Monitor, PortalError, PortalSession};

use crate::{
    DisplayGeometry, HidUsage, InputError, InputInjector, InputIssue, MomentumPhase, MouseButton,
    Result, ScrollPhase, ScrollUnit,
    linux::unicode_keysym,
    mapping::hid_to_evdev,
    native::{HeldInput, HeldInputs},
};

/// Injects keyboard and pointer events through the session that grants screen sharing.
pub struct PortalInjector {
    session: PortalSession,
    displays: Vec<Target>,
    held: HeldInputs,
    wheel: (f64, f64),
    smooth: bool,
}

struct Target {
    geometry: DisplayGeometry,
    node: u32,
    logical_size: (u32, u32),
}

impl PortalInjector {
    /// Binds host display IDs to the corresponding PipeWire node IDs.
    pub fn new(
        session: PortalSession,
        displays: Vec<DisplayGeometry>,
        bindings: &[(u64, u32)],
    ) -> Result<Self> {
        if !session.has_input() {
            return Err(InputError::PermissionDenied);
        }
        let displays = displays
            .into_iter()
            .map(|geometry| {
                let node = bindings
                    .iter()
                    .find(|(id, _)| *id == geometry.id)
                    .map(|(_, node)| *node)
                    .ok_or(InputError::UnknownDisplay(geometry.id))?;
                let monitor = session
                    .monitors()
                    .iter()
                    .find(|monitor| monitor.node_id == node)
                    .ok_or(InputError::UnknownDisplay(geometry.id))?;
                Ok(Target::new(geometry, monitor))
            })
            .collect::<Result<Vec<_>>>()?;
        Ok(Self {
            session,
            displays,
            held: HeldInputs::default(),
            wheel: (0.0, 0.0),
            smooth: false,
        })
    }

    fn post(&mut self, input: HeldInput, down: bool) -> Result<()> {
        let event = held_event(input, down)?;
        if down {
            self.held.press(input);
        }
        self.session.notify(event).map_err(platform)?;
        if !down {
            self.held.remove(input);
        }
        Ok(())
    }

    fn smooth_scroll(&mut self, dx: f64, dy: f64, finish: bool) -> Result<()> {
        if !dx.is_finite() || !dy.is_finite() {
            return Err(InputError::InvalidScroll);
        }
        if dx != 0.0 || dy != 0.0 || (finish && self.smooth) {
            self.session
                .notify(InputEvent::Axis {
                    dx,
                    dy: -dy,
                    finish,
                })
                .map_err(platform)?;
        }
        self.smooth = !finish && (self.smooth || dx != 0.0 || dy != 0.0);
        Ok(())
    }

    fn discrete_scroll(&mut self, dx: f64, dy: f64) -> Result<()> {
        let (x, y) = (self.wheel.0 + dx, self.wheel.1 - dy);
        for amount in [x, y] {
            if !amount.is_finite() || amount.abs() > f64::from(i16::MAX) {
                return Err(InputError::InvalidScroll);
            }
        }
        let notify = |horizontal, amount: f64| -> Result<f64> {
            let steps = amount.trunc() as i32;
            if steps != 0 {
                self.session
                    .notify(InputEvent::Steps { horizontal, steps })
                    .map_err(platform)?;
            }
            Ok(amount.fract())
        };
        self.wheel.0 = notify(true, x)?;
        self.wheel.1 = notify(false, y)?;
        Ok(())
    }
}

impl Target {
    fn new(geometry: DisplayGeometry, monitor: &Monitor) -> Self {
        Self {
            geometry,
            node: monitor.node_id,
            logical_size: monitor
                .logical_size
                .unwrap_or((geometry.pixel_width, geometry.pixel_height)),
        }
    }

    fn motion(&self, x: f64, y: f64) -> Result<InputEvent> {
        let width = f64::from(self.geometry.pixel_width);
        let height = f64::from(self.geometry.pixel_height);
        if !(0.0..width).contains(&x) || !(0.0..height).contains(&y) {
            return Err(InputError::InvalidCoordinates);
        }
        Ok(InputEvent::Motion {
            node: self.node,
            x: x / width * f64::from(self.logical_size.0),
            y: y / height * f64::from(self.logical_size.1),
        })
    }
}

impl InputInjector for PortalInjector {
    fn status(&mut self) -> Option<InputIssue> {
        self.session
            .is_closed()
            .then_some(InputIssue::InjectionFailed)
    }

    fn mouse_move(&mut self, display: u64, x: f64, y: f64) -> Result<()> {
        let target = self
            .displays
            .iter()
            .find(|target| target.geometry.id == display)
            .ok_or(InputError::UnknownDisplay(display))?;
        self.session.notify(target.motion(x, y)?).map_err(platform)
    }

    fn mouse_button(&mut self, button: MouseButton, down: bool) -> Result<()> {
        self.post(HeldInput::Button(button), down)
    }

    fn mouse_wheel(&mut self, dx: f64, dy: f64, unit: ScrollUnit) -> Result<()> {
        match unit {
            ScrollUnit::Pixel => self.smooth_scroll(dx, dy, true),
            ScrollUnit::Line => self.discrete_scroll(dx, dy),
        }
    }

    fn scroll(
        &mut self,
        dx: f64,
        dy: f64,
        phase: Option<ScrollPhase>,
        momentum: Option<MomentumPhase>,
    ) -> Result<()> {
        let finish = match momentum {
            Some(momentum) => momentum == MomentumPhase::Ended,
            None => phase
                .is_none_or(|phase| matches!(phase, ScrollPhase::Ended | ScrollPhase::Cancelled)),
        };
        self.smooth_scroll(dx, dy, finish)
    }

    fn key(&mut self, hid: HidUsage, down: bool) -> Result<()> {
        self.post(HeldInput::Key(hid), down)
    }

    fn key_char(&mut self, ch: char, down: bool) -> Result<()> {
        self.post(HeldInput::Char(ch), down)
    }

    fn text(&mut self, text: &str) -> Result<()> {
        if self
            .held
            .iter()
            .any(|held| matches!(held, HeldInput::Char(ch) if text.contains(ch)))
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
        if self.session.is_closed() {
            self.held = HeldInputs::default();
            self.smooth = false;
            return Ok(());
        }
        let scroll = self.smooth_scroll(0.0, 0.0, true);
        let held = self.held.release_all_with(|input, _| {
            self.session
                .notify(held_event(input, false)?)
                .map_err(platform)
        });
        scroll.and(held)
    }
}

impl Drop for PortalInjector {
    fn drop(&mut self) {
        if let Err(error) = self.release_all() {
            tracing::warn!(%error, "could not release portal input");
        }
    }
}

fn held_event(input: HeldInput, down: bool) -> Result<InputEvent> {
    Ok(match input {
        HeldInput::Key(hid) => InputEvent::Keycode {
            code: i32::from(hid_to_evdev(hid).ok_or(InputError::UnsupportedKey(hid))?),
            down,
        },
        HeldInput::Char(ch) => InputEvent::Keysym {
            symbol: unicode_keysym(ch).ok_or_else(|| InputError::Os {
                operation: "Wayland portal input",
                source: std::io::Error::other("unsupported control character"),
            })? as i32,
            down,
        },
        HeldInput::Button(button) => InputEvent::Button {
            code: match button {
                MouseButton::Left => 0x110,    // BTN_LEFT
                MouseButton::Right => 0x111,   // BTN_RIGHT
                MouseButton::Middle => 0x112,  // BTN_MIDDLE
                MouseButton::Back => 0x113,    // BTN_SIDE
                MouseButton::Forward => 0x114, // BTN_EXTRA
            },
            down,
        },
    })
}

fn platform(error: PortalError) -> InputError {
    InputError::Os {
        operation: "Wayland portal input",
        source: std::io::Error::other(error),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn maps_unicode_and_special_characters_to_keysym() {
        assert!(matches!(
            held_event(HeldInput::Char('é'), true).unwrap(),
            InputEvent::Keysym {
                symbol: 0xe9,
                down: true
            }
        ));
        assert!(matches!(
            held_event(HeldInput::Char('界'), false).unwrap(),
            InputEvent::Keysym {
                symbol: 0x0100_754c,
                down: false
            }
        ));
        assert!(matches!(
            held_event(HeldInput::Char('\n'), true).unwrap(),
            InputEvent::Keysym { symbol: 0xff0d, .. }
        ));
        assert!(held_event(HeldInput::Char('\0'), true).is_err());
    }

    #[test]
    fn absolute_motion_is_scaled_and_local_to_the_selected_node() {
        let target = Target::new(
            DisplayGeometry {
                id: 3,
                pixel_width: 1920,
                pixel_height: 1080,
                scale_factor: 1.5,
                origin_x: -1920.0,
                origin_y: 180.0,
            },
            &Monitor {
                id: "portal:external".into(),
                node_id: 46,
                position: Some((-1280, 120)),
                logical_size: Some((1280, 720)),
            },
        );
        assert!(matches!(
            target.motion(960.0, 540.0).unwrap(),
            InputEvent::Motion {
                node: 46,
                x: 640.0,
                y: 360.0
            }
        ));
        assert!(target.motion(1920.0, 0.0).is_err());
        assert!(target.motion(0.0, f64::NAN).is_err());
    }
}
