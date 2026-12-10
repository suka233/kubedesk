//! Seat-wide keyboard and absolute pointer for the privileged Linux helper.

use std::{
    fs::{File, OpenOptions},
    io::{self, Write},
    os::fd::AsRawFd,
};

use crate::{
    DisplayGeometry, HidUsage, InputError, InputInjector, MouseButton, Result, ScrollUnit,
    mapping::{CODE_TABLE, hid_to_evdev},
    native::{Displays, HeldInput, HeldInputs},
};

const EV_SYN: u16 = 0;
const EV_KEY: u16 = 1;
const EV_REL: u16 = 2;
const EV_ABS: u16 = 3;
const ABS_X: u16 = 0;
const ABS_Y: u16 = 1;
const REL_HWHEEL: u16 = 6;
const REL_WHEEL: u16 = 8;
const REL_WHEEL_HI_RES: u16 = 11;
const REL_HWHEEL_HI_RES: u16 = 12;
const KEY_LEFTSHIFT: u16 = 42;
const ABS_MAX: i32 = 65535;
const WHEEL_TICKS: i32 = 120;

#[repr(C)]
struct DeviceSetup {
    id: libc::input_id,
    name: [u8; 80],
    ff_effects_max: u32,
}

#[repr(C)]
struct AbsoluteSetup {
    code: u16,
    info: libc::input_absinfo,
}

mod ioctl {
    use super::{AbsoluteSetup, DeviceSetup};
    nix::ioctl_none!(create, b'U', 1);
    nix::ioctl_none!(destroy, b'U', 2);
    nix::ioctl_write_ptr!(setup, b'U', 3, DeviceSetup);
    nix::ioctl_write_ptr!(abs_setup, b'U', 4, AbsoluteSetup);
    nix::ioctl_write_int!(event, b'U', 100);
    nix::ioctl_write_int!(key, b'U', 101);
    nix::ioctl_write_int!(relative, b'U', 102);
    nix::ioctl_write_int!(absolute, b'U', 103);
    nix::ioctl_write_int!(property, b'U', 110);
}

fn os<E: Into<io::Error>>(operation: &'static str) -> impl FnOnce(E) -> InputError {
    move |source| InputError::Os {
        operation,
        source: source.into(),
    }
}

fn button_code(button: MouseButton) -> u16 {
    match button {
        MouseButton::Left => 0x110,
        MouseButton::Right => 0x111,
        MouseButton::Middle => 0x112,
        MouseButton::Back => 0x113,
        MouseButton::Forward => 0x114,
    }
}

fn physical_code(hid: HidUsage) -> Result<u16> {
    hid_to_evdev(hid).ok_or(InputError::UnsupportedKey(hid))
}

fn us_key(ch: char) -> Result<(u16, bool)> {
    let (usage, shift) = match ch {
        'a'..='z' => (4 + ch as u16 - b'a' as u16, false),
        'A'..='Z' => (4 + ch as u16 - b'A' as u16, true),
        '\r' | '\n' => (0x28, false),
        '\x08' => (0x2a, false),
        '\t' => (0x2b, false),
        ' ' => (0x2c, false),
        _ => {
            let unshifted = "1234567890-=[]\\;'`,./";
            let shifted = "!@#$%^&*()_+{}|:\"~<>?";
            let (index, shift) = unshifted
                .chars()
                .position(|key| key == ch)
                .map(|index| (index, false))
                .or_else(|| {
                    shifted
                        .chars()
                        .position(|key| key == ch)
                        .map(|index| (index, true))
                })
                .ok_or_else(|| InputError::Os {
                    operation: "uinput character",
                    source: io::Error::new(
                        io::ErrorKind::InvalidInput,
                        format!("{ch:?} has no key on a US keyboard"),
                    ),
                })?;
            // HID leaves a slot after the main backslash key for non-US keyboards.
            let usage = if index < 10 {
                0x1e + index
            } else {
                0x2d + (index - 10) + usize::from(index >= 15)
            };
            (usage as u16, shift)
        }
    };
    Ok((physical_code(HidUsage::keyboard(usage))?, shift))
}

fn key_code(input: HeldInput) -> Result<(u16, bool)> {
    match input {
        HeldInput::Key(hid) => Ok((physical_code(hid)?, false)),
        HeldInput::Char(ch) => us_key(ch),
        HeldInput::Button(button) => Ok((button_code(button), false)),
    }
}

#[derive(Clone, Copy, Default)]
struct Wheel {
    high_resolution: bool,
    remainder: f64,
}

impl Wheel {
    fn advance(&mut self, delta: f64) -> Result<(i32, i32)> {
        // Track the high-resolution and legacy detents from the same accumulator.
        let next = self.remainder + delta * f64::from(WHEEL_TICKS);
        if !next.is_finite() || next.abs() > f64::from(i32::MAX) {
            return Err(InputError::InvalidScroll);
        }
        let detents = next as i32 / WHEEL_TICKS;
        let high = if self.high_resolution {
            (next as i32)
                .checked_sub(self.remainder as i32)
                .ok_or(InputError::InvalidScroll)?
        } else {
            0
        };
        self.remainder = next - f64::from(detents * WHEEL_TICKS);
        Ok((detents, high))
    }
}

struct Device(File);

impl Device {
    fn new() -> Result<(Self, [Wheel; 2])> {
        // SAFETY: geteuid has no pointer arguments or side effects.
        if unsafe { libc::geteuid() } != 0 {
            return Err(InputError::Os {
                operation: "uinput requires the root desktop helper",
                source: io::ErrorKind::PermissionDenied.into(),
            });
        }
        let file = OpenOptions::new()
            .write(true)
            .open("/dev/uinput")
            .map_err(os("open /dev/uinput"))?;
        let fd = file.as_raw_fd();
        let setup = (|| -> nix::Result<[Wheel; 2]> {
            // SAFETY: fd is open, all arguments match the Linux uinput UAPI, and
            // the kernel reads setup records only during the ioctl.
            unsafe {
                for kind in [EV_KEY, EV_REL, EV_ABS] {
                    ioctl::event(fd, kind.into())?;
                }
                ioctl::property(fd, 0)?; // INPUT_PROP_POINTER
                for code in CODE_TABLE
                    .iter()
                    .filter_map(|row| row.evdev)
                    .chain(0x110..=0x114)
                {
                    ioctl::key(fd, code.into())?;
                }
                for code in [ABS_X, ABS_Y] {
                    ioctl::absolute(fd, code.into())?;
                    ioctl::abs_setup(
                        fd,
                        &AbsoluteSetup {
                            code,
                            info: libc::input_absinfo {
                                value: 0,
                                minimum: 0,
                                maximum: ABS_MAX,
                                fuzz: 0,
                                flat: 0,
                                resolution: 0,
                            },
                        },
                    )?;
                }
                ioctl::relative(fd, REL_HWHEEL.into())?;
                ioctl::relative(fd, REL_WHEEL.into())?;
                let mut wheels = [Wheel::default(); 2];
                for (wheel, code) in wheels.iter_mut().zip([REL_HWHEEL_HI_RES, REL_WHEEL_HI_RES]) {
                    wheel.high_resolution = match ioctl::relative(fd, code.into()) {
                        Ok(_) => true,
                        Err(nix::errno::Errno::EINVAL) => false,
                        Err(error) => return Err(error),
                    };
                }
                let mut setup = DeviceSetup {
                    id: libc::input_id {
                        bustype: 0x06,
                        vendor: 0,
                        product: 0,
                        version: 1,
                    },
                    name: [0; 80],
                    ff_effects_max: 0,
                };
                let name = b"KubeDesk virtual keyboard and pointer";
                setup.name[..name.len()].copy_from_slice(name);
                ioctl::setup(fd, &setup)?;
                ioctl::create(fd)?;
                Ok(wheels)
            }
        })()
        .map_err(os("configure /dev/uinput"))?;
        Ok((Self(file), setup))
    }

    fn emit(&self, events: &[(u16, u16, i32)]) -> Result<()> {
        if events.is_empty() {
            return Ok(());
        }
        let events: Vec<libc::input_event> = events
            .iter()
            .copied()
            .chain([(EV_SYN, 0, 0)])
            .map(|(kind, code, value)| {
                // SAFETY: input_event is a C struct of integer fields.
                let mut event: libc::input_event = unsafe { std::mem::zeroed() };
                event.type_ = kind;
                event.code = code;
                event.value = value;
                event
            })
            .collect();
        // SAFETY: input_event's integer fields occupy the complete kernel event
        // record. The slice remains valid for the duration of write_all.
        let bytes = unsafe {
            std::slice::from_raw_parts(
                events.as_ptr().cast::<u8>(),
                std::mem::size_of_val(events.as_slice()),
            )
        };
        (&self.0).write_all(bytes).map_err(os("write /dev/uinput"))
    }
}

impl Drop for Device {
    fn drop(&mut self) {
        // SAFETY: the fd owns a successfully created device.
        if let Err(error) = unsafe { ioctl::destroy(self.0.as_raw_fd()) } {
            tracing::debug!(%error, "could not destroy uinput device");
        }
    }
}

fn uses_code(input: HeldInput, code: u16) -> bool {
    key_code(input).is_ok_and(|(key, shift)| key == code || (code == KEY_LEFTSHIFT && shift))
}

fn release(device: &Device, input: HeldInput, held: &HeldInputs) -> Result<()> {
    let (code, shift) = key_code(input)?;
    let mut events = Vec::with_capacity(2);
    let used = |code| {
        held.iter()
            .any(|other| other != input && uses_code(other, code))
    };
    if !used(code) {
        events.push((EV_KEY, code, 0));
    }
    if shift && !used(KEY_LEFTSHIFT) {
        events.push((EV_KEY, KEY_LEFTSHIFT, 0));
    }
    device.emit(&events)
}

/// Root-only composite uinput device, bound to the capture's physical desktop layout.
pub struct UinputInjector {
    device: Device,
    displays: Displays,
    held: HeldInputs,
    wheel: [Wheel; 2],
}

impl UinputInjector {
    /// Creates a seat-wide keyboard and pointer. Recreate it when outputs change.
    pub fn new(displays: Vec<DisplayGeometry>) -> Result<Self> {
        let displays = Displays::new(displays)?;
        let (device, wheel) = Device::new()?;
        Ok(Self {
            device,
            displays,
            held: HeldInputs::default(),
            wheel,
        })
    }

    fn post(&mut self, input: HeldInput, down: bool) -> Result<()> {
        let (code, shift) = key_code(input)?;
        if !down {
            if self.held.iter().any(|item| item == input) {
                release(&self.device, input, &self.held)?;
                self.held.remove(input);
            }
            return Ok(());
        }
        let mut events = Vec::with_capacity(2);
        if shift
            && !self
                .held
                .iter()
                .any(|other| uses_code(other, KEY_LEFTSHIFT))
        {
            events.push((EV_KEY, KEY_LEFTSHIFT, 1));
        }
        let already_down = self.held.iter().any(|other| uses_code(other, code));
        // Track before writing because a failed batch can post a prefix.
        if self.held.press(input) {
            if !matches!(input, HeldInput::Button(_)) {
                events.push((EV_KEY, code, 2));
            }
        } else if !already_down {
            events.push((EV_KEY, code, 1));
        }
        self.device.emit(&events)
    }
}

impl InputInjector for UinputInjector {
    fn mouse_move(&mut self, display: u64, x: f64, y: f64) -> Result<()> {
        let (x, y) = self.displays.normalized(display, x, y)?;
        self.device.emit(&[(EV_ABS, ABS_X, x), (EV_ABS, ABS_Y, y)])
    }

    fn mouse_button(&mut self, button: MouseButton, down: bool) -> Result<()> {
        self.post(HeldInput::Button(button), down)
    }

    fn mouse_wheel(&mut self, dx: f64, dy: f64, unit: ScrollUnit) -> Result<()> {
        let factor = match unit {
            ScrollUnit::Pixel => 1.0 / 40.0,
            ScrollUnit::Line => 1.0,
        };
        let mut wheel = self.wheel;
        let (x, x_high) = wheel[0].advance(dx * factor)?;
        let (y, y_high) = wheel[1].advance(dy * factor)?;
        let events: Vec<_> = [
            (REL_HWHEEL_HI_RES, x_high),
            (REL_WHEEL_HI_RES, y_high),
            (REL_HWHEEL, x),
            (REL_WHEEL, y),
        ]
        .into_iter()
        .filter(|&(_, value)| value != 0)
        .map(|(code, value)| (EV_REL, code, value))
        .collect();
        self.device.emit(&events)?;
        self.wheel = wheel;
        Ok(())
    }

    fn key(&mut self, hid: HidUsage, down: bool) -> Result<()> {
        self.post(HeldInput::Key(hid), down)
    }

    fn key_char(&mut self, ch: char, down: bool) -> Result<()> {
        self.post(HeldInput::Char(ch), down)
    }

    fn text(&mut self, text: &str) -> Result<()> {
        for ch in text.chars() {
            let (code, _) = us_key(ch)?;
            if self.held.iter().any(|input| uses_code(input, code)) {
                return Err(InputError::CharacterHeld);
            }
        }
        for ch in text.chars() {
            self.key_char(ch, true)?;
            self.key_char(ch, false)?;
        }
        Ok(())
    }

    fn release_all(&mut self) -> Result<()> {
        self.held
            .release_all_with(|input, held| release(&self.device, input, held))
    }
}

impl Drop for UinputInjector {
    fn drop(&mut self) {
        if let Err(error) = self.release_all() {
            tracing::warn!(%error, "could not release uinput keys");
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn maps_display_local_pixels_to_the_whole_desktop() {
        let display = |id, origin_x, origin_y| DisplayGeometry {
            id,
            origin_x,
            origin_y,
            pixel_width: 100,
            pixel_height: 100,
            scale_factor: 1.0,
        };
        let displays =
            Displays::new(vec![display(1, 0.0, 0.0), display(2, -100.0, -50.0)]).unwrap();
        assert_eq!(displays.normalized(2, 0.0, 0.0).unwrap(), (0, 0));
        assert_eq!(
            displays.normalized(1, 99.0, 99.0).unwrap(),
            (ABS_MAX, ABS_MAX)
        );
        assert_eq!(displays.normalized(1, 0.0, 0.0).unwrap(), (32932, 21992));
        assert!(displays.normalized(1, 100.0, 0.0).is_err());
        assert!(displays.normalized(3, 0.0, 0.0).is_err());
    }

    #[test]
    fn maps_us_characters_and_physical_hid_keys() {
        for ch in ' '..='~' {
            assert!(us_key(ch).is_ok(), "{ch}");
        }
        assert_eq!(us_key('a').unwrap(), (30, false));
        assert_eq!(us_key('A').unwrap(), (30, true));
        assert_eq!(us_key('@').unwrap(), (3, true));
        assert_eq!(us_key('|').unwrap(), (43, true));
        assert_eq!(us_key('~').unwrap(), (41, true));
        assert_eq!(us_key('?').unwrap(), (53, true));
        assert_eq!(us_key('\n').unwrap(), (28, false));
        assert!(us_key('你').is_err());
        assert_eq!(
            physical_code(HidUsage::keyboard(0xe1)).unwrap(),
            KEY_LEFTSHIFT
        );
        assert_eq!(physical_code(HidUsage::keyboard(0x52)).unwrap(), 103);
    }

    #[test]
    fn high_resolution_and_legacy_ticks_accumulate_in_both_directions() {
        let mut high = Wheel {
            high_resolution: true,
            ..Wheel::default()
        };
        let mut legacy = Wheel::default();
        for _ in 0..3 {
            assert_eq!(high.advance(0.25).unwrap(), (0, 30));
            assert_eq!(legacy.advance(-0.25).unwrap(), (0, 0));
        }
        assert_eq!(high.advance(0.25).unwrap(), (1, 30));
        assert_eq!(legacy.advance(-0.25).unwrap(), (-1, 0));
        assert!(high.advance(f64::NAN).is_err());
    }
}
