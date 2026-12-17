use core_foundation::{
    base::TCFType,
    boolean::CFBoolean,
    dictionary::{CFDictionary, CFDictionaryRef},
    string::{CFString, CFStringRef},
};
use core_graphics::{
    display::CGDisplay,
    event::{
        CGEvent, CGEventFlags, CGEventTapLocation, CGEventType, CGMouseButton, CGScrollEventUnit,
        EventField, ScrollEventUnit,
    },
    event_source::{CGEventSource, CGEventSourceStateID},
    geometry::CGPoint,
};
use objc2_app_kit::{NSEvent, NSEventModifierFlags, NSEventType};
use objc2_foundation::NSPoint;

use crate::native::{Displays, HeldInput, HeldInputs, WheelAccumulator};
use crate::{
    DisplayGeometry, HidUsage, InputError, MomentumPhase, MouseButton, PermissionStatus, Result,
    ScrollPhase, ScrollUnit, mapping,
};

pub mod input_source;

// CGEventTypes.h. These fields are not exposed as constants by core-graphics.
const SCROLL_WHEEL_EVENT_SCROLL_PHASE: u32 = 99;
const SCROLL_WHEEL_EVENT_MOMENTUM_PHASE: u32 = 123;

#[link(name = "ApplicationServices", kind = "framework")]
unsafe extern "C" {
    fn AXIsProcessTrusted() -> u8;
    fn AXIsProcessTrustedWithOptions(options: CFDictionaryRef) -> u8;
    static kAXTrustedCheckOptionPrompt: CFStringRef;
}

#[link(name = "CoreGraphics", kind = "framework")]
unsafe extern "C" {
    fn CGEventSourceFlagsState(state: CGEventSourceStateID) -> u64;
    fn CGEventPost(tap: u32, event: *const std::ffi::c_void);
    fn CGEventSetIntegerValueField(event: *const std::ffi::c_void, field: u32, value: i64);
}

pub(crate) fn permission_status() -> PermissionStatus {
    // SAFETY: This system query has no pointer parameters or ownership transfer.
    if unsafe { AXIsProcessTrusted() } != 0 {
        PermissionStatus::Granted
    } else {
        PermissionStatus::Denied
    }
}

pub(crate) fn request_permission() -> PermissionStatus {
    // SAFETY: The framework owns this immutable, process-lifetime CFString.
    let key = unsafe { CFString::wrap_under_get_rule(kAXTrustedCheckOptionPrompt) };
    let options =
        CFDictionary::from_CFType_pairs(&[(key.as_CFType(), CFBoolean::true_value().as_CFType())]);
    // SAFETY: The CFDictionary and its retained contents remain live for the call.
    if unsafe { AXIsProcessTrustedWithOptions(options.as_concrete_TypeRef()) } != 0 {
        PermissionStatus::Granted
    } else {
        PermissionStatus::Denied
    }
}

fn ensure_permission() -> Result<()> {
    if permission_status() == PermissionStatus::Granted {
        Ok(())
    } else {
        Err(InputError::PermissionDenied)
    }
}

fn event_error(_: ()) -> InputError {
    InputError::Os {
        operation: "create Quartz event",
        source: std::io::Error::other("Quartz returned null"),
    }
}

pub(crate) struct Platform {
    source: CGEventSource,
    position: CGPoint,
    relative_motion: bool,
    caps_lock: bool,
    pixels: WheelAccumulator,
    lines: WheelAccumulator,
    scrolling: bool,
    momentum: bool,
}

impl Platform {
    pub(crate) fn new() -> Result<Self> {
        ensure_permission()?;
        let source = CGEventSource::new(CGEventSourceStateID::Private).map_err(event_error)?;
        let position = CGEvent::new(source.clone())
            .map_err(event_error)?
            .location();
        // SAFETY: Reads a documented system-state identifier, with no borrowed pointers.
        let flags = unsafe { CGEventSourceFlagsState(CGEventSourceStateID::CombinedSessionState) };
        Ok(Self {
            source,
            position,
            relative_motion: false,
            caps_lock: flags & CGEventFlags::CGEventFlagAlphaShift.bits() != 0,
            pixels: WheelAccumulator::default(),
            lines: WheelAccumulator::default(),
            scrolling: false,
            momentum: false,
        })
    }

    fn geometry(display: CGDisplay) -> Result<DisplayGeometry> {
        let bounds = display.bounds();
        let mode = display
            .display_mode()
            .ok_or(InputError::InvalidGeometry("display mode is unavailable"))?;
        let (mut width, mut height) = (mode.pixel_width(), mode.pixel_height());
        if (display.rotation().rem_euclid(180.0) - 90.0).abs() < 0.01 {
            std::mem::swap(&mut width, &mut height);
        }
        if bounds.size.width <= 0.0 || width == 0 || height == 0 {
            return Err(InputError::InvalidGeometry("display is unavailable"));
        }
        Ok(DisplayGeometry {
            id: u64::from(display.id),
            pixel_width: width as u32,
            pixel_height: height as u32,
            scale_factor: width as f64 / bounds.size.width,
            origin_x: bounds.origin.x,
            origin_y: bounds.origin.y,
        })
    }

    pub(crate) fn display_geometries() -> Result<Vec<DisplayGeometry>> {
        let primary = CGDisplay::main().id;
        let mut ids = CGDisplay::active_displays().map_err(|error| InputError::Os {
            operation: "enumerate active displays",
            source: std::io::Error::from_raw_os_error(error),
        })?;
        ids.sort_by_key(|id| *id != primary);
        if ids.is_empty() {
            return Err(InputError::InvalidGeometry("no active displays"));
        }
        ids.into_iter()
            .map(|id| Self::geometry(CGDisplay::new(id)))
            .collect()
    }

    pub(crate) fn check(&self, input: HeldInput) -> Result<()> {
        ensure_permission()?;
        if let HeldInput::Key(hid) = input
            && mapping::hid_to_macos(hid).is_none()
            && media_key(hid).is_none()
        {
            return Err(InputError::UnsupportedKey(hid));
        }
        Ok(())
    }

    pub(crate) fn emit(
        &mut self,
        input: HeldInput,
        down: bool,
        repeated: bool,
        held: &HeldInputs,
    ) -> Result<()> {
        self.check(input)?;
        let mut flags = modifier_flags(self.caps_lock, held, if down { None } else { Some(input) });
        match input {
            HeldInput::Key(hid) => {
                if let Some(key) = media_key(hid) {
                    return post_media_key(key, down, repeated, flags);
                }
                let keycode = mapping::hid_to_macos(hid).ok_or(InputError::UnsupportedKey(hid))?;
                let event = CGEvent::new_keyboard_event(self.source.clone(), keycode, down)
                    .map_err(event_error)?;
                let toggles_caps = hid == HidUsage::keyboard(0x39) && down && !repeated;
                if toggles_caps {
                    flags.toggle(CGEventFlags::CGEventFlagAlphaShift);
                }
                if hid.is_modifier() || hid == HidUsage::keyboard(0x39) || hid.0 == 0x010097 {
                    event.set_type(CGEventType::FlagsChanged);
                }
                if mapping::hid_to_code(hid).is_some_and(|code| code.starts_with("Numpad")) {
                    flags.insert(CGEventFlags::CGEventFlagNumericPad);
                }
                event.set_flags(flags);
                event.set_integer_value_field(
                    EventField::KEYBOARD_EVENT_AUTOREPEAT,
                    i64::from(repeated),
                );
                event.set_integer_value_field(
                    core_graphics::event::EventField::EVENT_SOURCE_USER_DATA,
                    i64::from(crate::capture::INJECTED_TAG),
                );
                event.post(CGEventTapLocation::HID);
                if toggles_caps {
                    self.caps_lock = !self.caps_lock;
                }
            }
            HeldInput::Char(ch) => {
                let event = CGEvent::new_keyboard_event(self.source.clone(), 0, down)
                    .map_err(event_error)?;
                let mut buffer = [0; 2];
                event.set_string_from_utf16_unchecked(ch.encode_utf16(&mut buffer));
                event.set_flags(flags);
                event.set_integer_value_field(
                    EventField::KEYBOARD_EVENT_AUTOREPEAT,
                    i64::from(repeated),
                );
                event.set_integer_value_field(
                    core_graphics::event::EventField::EVENT_SOURCE_USER_DATA,
                    i64::from(crate::capture::INJECTED_TAG),
                );
                event.post(CGEventTapLocation::HID);
            }
            HeldInput::Button(button) => {
                let event = self.button_event(button, down)?;
                event.set_integer_value_field(EventField::MOUSE_EVENT_CLICK_STATE, 1);
                event.set_flags(flags);
                event.set_integer_value_field(
                    core_graphics::event::EventField::EVENT_SOURCE_USER_DATA,
                    i64::from(crate::capture::INJECTED_TAG),
                );
                event.post(CGEventTapLocation::HID);
            }
        }
        Ok(())
    }

    fn button_event(&self, button: MouseButton, down: bool) -> Result<CGEvent> {
        let (native_button, number) = mouse_button(button);
        let kind = match (button, down) {
            (MouseButton::Left, true) => CGEventType::LeftMouseDown,
            (MouseButton::Left, false) => CGEventType::LeftMouseUp,
            (MouseButton::Right, true) => CGEventType::RightMouseDown,
            (MouseButton::Right, false) => CGEventType::RightMouseUp,
            (_, true) => CGEventType::OtherMouseDown,
            (_, false) => CGEventType::OtherMouseUp,
        };
        let event =
            CGEvent::new_mouse_event(self.source.clone(), kind, self.position, native_button)
                .map_err(event_error)?;
        event.set_integer_value_field(EventField::MOUSE_EVENT_BUTTON_NUMBER, number);
        Ok(event)
    }

    pub(crate) fn cancel_app_view_button(
        &self,
        button: MouseButton,
        pid: u32,
        held: &HeldInputs,
    ) -> Result<()> {
        if !held.iter().any(|item| item == HeldInput::Button(button)) {
            return Ok(());
        }
        ensure_permission()?;
        let event = self.button_event(button, false)?;
        event.set_integer_value_field(EventField::MOUSE_EVENT_CLICK_STATE, 0);
        event.set_flags(modifier_flags(self.caps_lock, held, None));
        event.post_to_pid(pid as i32);
        Ok(())
    }

    pub(crate) fn mouse_move(
        &mut self,
        displays: &Displays,
        id: u64,
        x: f64,
        y: f64,
        held: &HeldInputs,
    ) -> Result<()> {
        let (x, y) = displays.point(id, x, y, true)?;
        self.post_motion(CGPoint::new(x, y), false, None, held)
    }

    pub(crate) fn mouse_move_relative(
        &mut self,
        displays: &Displays,
        display: u64,
        dx: i32,
        dy: i32,
        held: &HeldInputs,
    ) -> Result<()> {
        if !self.relative_motion {
            self.sync_pointer_position()?;
        }
        let position = self.position;
        let (x, y) = displays.relative_point(display, (position.x, position.y), dx, dy)?;
        self.post_motion(
            CGPoint::new(x, y),
            false,
            Some((i64::from(dx), i64::from(dy))),
            held,
        )
    }

    pub(crate) fn sync_pointer_position(&mut self) -> Result<()> {
        ensure_permission()?;
        self.position = CGEvent::new(self.source.clone())
            .map_err(event_error)?
            .location();
        Ok(())
    }

    pub(crate) fn move_pointer(&mut self, x: f64, y: f64, held: &HeldInputs) -> Result<()> {
        self.post_motion(CGPoint::new(x, y), true, None, held)
    }

    fn post_motion(
        &mut self,
        position: CGPoint,
        absolute: bool,
        delta: Option<(i64, i64)>,
        held: &HeldInputs,
    ) -> Result<()> {
        ensure_permission()?;
        if absolute {
            // Workspace targets are already in global Quartz points. Anchor the
            // cursor there before posting, independent of the last HID position.
            CGDisplay::warp_mouse_cursor_position(position).map_err(|error| InputError::Os {
                operation: "position workspace cursor",
                source: std::io::Error::from_raw_os_error(error),
            })?;
        }
        let drag = held
            .iter()
            .filter_map(|input| {
                if let HeldInput::Button(button) = input {
                    Some(button)
                } else {
                    None
                }
            })
            .last();
        let kind = match drag {
            Some(MouseButton::Left) => CGEventType::LeftMouseDragged,
            Some(MouseButton::Right) => CGEventType::RightMouseDragged,
            Some(_) => CGEventType::OtherMouseDragged,
            None => CGEventType::MouseMoved,
        };
        let (button, number) = mouse_button(drag.unwrap_or(MouseButton::Left));
        let event = CGEvent::new_mouse_event(self.source.clone(), kind, position, button)
            .map_err(event_error)?;
        event.set_integer_value_field(EventField::MOUSE_EVENT_BUTTON_NUMBER, number);
        if !absolute {
            let (dx, dy) = delta.unwrap_or((
                (position.x - self.position.x).round() as i64,
                (position.y - self.position.y).round() as i64,
            ));
            event.set_integer_value_field(EventField::MOUSE_EVENT_DELTA_X, dx);
            event.set_integer_value_field(EventField::MOUSE_EVENT_DELTA_Y, dy);
        }
        event.set_flags(modifier_flags(self.caps_lock, held, None));
        event.set_integer_value_field(
            core_graphics::event::EventField::EVENT_SOURCE_USER_DATA,
            i64::from(crate::capture::INJECTED_TAG),
        );
        event.post(CGEventTapLocation::HID);
        self.position = position;
        self.relative_motion = delta.is_some();
        Ok(())
    }

    pub(crate) fn mouse_wheel(
        &mut self,
        dx: f64,
        dy: f64,
        unit: ScrollUnit,
        held: &HeldInputs,
    ) -> Result<()> {
        self.scroll(dx, dy, unit, (None, None), held)
    }

    pub(crate) fn scroll(
        &mut self,
        dx: f64,
        dy: f64,
        unit: ScrollUnit,
        (phase, momentum): (Option<ScrollPhase>, Option<MomentumPhase>),
        held: &HeldInputs,
    ) -> Result<()> {
        ensure_permission()?;
        let accumulator = match unit {
            ScrollUnit::Pixel => &mut self.pixels,
            ScrollUnit::Line => &mut self.lines,
        };
        let (x, y, rest_x, rest_y) = accumulator.preview(dx, dy)?;
        if let Some(wheel) = quartz_scroll_event(unit, x, y, phase, momentum) {
            let event = CGEvent::new_scroll_event(
                self.source.clone(),
                wheel.unit,
                2,
                wheel.vertical,
                wheel.horizontal,
                0,
            )
            .map_err(event_error)?;
            event.set_location(self.position);
            if wheel.phase != 0 || wheel.momentum != 0 {
                event.set_integer_value_field(SCROLL_WHEEL_EVENT_SCROLL_PHASE, wheel.phase);
                event.set_integer_value_field(SCROLL_WHEEL_EVENT_MOMENTUM_PHASE, wheel.momentum);
            }
            event.set_flags(modifier_flags(self.caps_lock, held, None));
            event.set_integer_value_field(
                core_graphics::event::EventField::EVENT_SOURCE_USER_DATA,
                i64::from(crate::capture::INJECTED_TAG),
            );
            event.post(CGEventTapLocation::HID);
        }
        accumulator.x = rest_x;
        accumulator.y = rest_y;
        if let Some(phase) = phase {
            self.scrolling = matches!(phase, ScrollPhase::Began | ScrollPhase::Changed);
        }
        if let Some(momentum) = momentum {
            self.momentum = matches!(momentum, MomentumPhase::Began | MomentumPhase::Continued);
        }
        Ok(())
    }

    pub(crate) fn release_scroll(&mut self, held: &HeldInputs) -> Result<()> {
        if self.scrolling {
            self.scroll(
                0.0,
                0.0,
                ScrollUnit::Pixel,
                (Some(ScrollPhase::Cancelled), None),
                held,
            )?;
        }
        if self.momentum {
            self.scroll(
                0.0,
                0.0,
                ScrollUnit::Pixel,
                (None, Some(MomentumPhase::Ended)),
                held,
            )?;
        }
        Ok(())
    }
}

fn quartz_scroll_phases(phase: Option<ScrollPhase>, momentum: Option<MomentumPhase>) -> (i64, i64) {
    // CGScrollPhase is a bit mask. CGMomentumScrollPhase is ordinal.
    let phase = match phase {
        None => 0,
        Some(ScrollPhase::Began) => 1,
        Some(ScrollPhase::Changed) => 2,
        Some(ScrollPhase::Ended) => 4,
        Some(ScrollPhase::Cancelled) => 8,
    };
    let momentum = match momentum {
        None => 0,
        Some(MomentumPhase::Began) => 1,
        Some(MomentumPhase::Continued) => 2,
        Some(MomentumPhase::Ended) => 3,
    };
    (phase, momentum)
}

struct QuartzWheel {
    unit: CGScrollEventUnit,
    vertical: i32,
    horizontal: i32,
    phase: i64,
    momentum: i64,
}

fn quartz_scroll_event(
    unit: ScrollUnit,
    x: i32,
    y: i32,
    phase: Option<ScrollPhase>,
    momentum: Option<MomentumPhase>,
) -> Option<QuartzWheel> {
    let (phase, momentum) = quartz_scroll_phases(phase, momentum);
    // A phase transition is meaningful even with no whole pixel of delta.
    if x == 0 && y == 0 && phase == 0 && momentum == 0 {
        return None;
    }
    Some(QuartzWheel {
        unit: match unit {
            ScrollUnit::Pixel => ScrollEventUnit::PIXEL,
            ScrollUnit::Line => ScrollEventUnit::LINE,
        },
        vertical: y,
        // Quartz horizontal deltas are positive to the left.
        horizontal: -x,
        phase,
        momentum,
    })
}

fn modifier_flags(caps_lock: bool, held: &HeldInputs, released: Option<HeldInput>) -> CGEventFlags {
    let mut bits = if caps_lock {
        CGEventFlags::CGEventFlagAlphaShift.bits()
    } else {
        0
    };
    for input in held.iter().filter(|input| Some(*input) != released) {
        if let HeldInput::Key(hid) = input {
            bits |= match hid.0 {
                0x0700e0 => 0x00040001,
                0x0700e1 => 0x00020002,
                0x0700e2 => 0x00080020,
                0x0700e3 => 0x00100008,
                0x0700e4 => 0x00042000,
                0x0700e5 => 0x00020004,
                0x0700e6 => 0x00080040,
                0x0700e7 => 0x00100010,
                0x010097 => 0x00800000,
                _ => 0,
            };
        }
    }
    CGEventFlags::from_bits_retain(bits)
}

fn mouse_button(button: MouseButton) -> (CGMouseButton, i64) {
    match button {
        MouseButton::Left => (CGMouseButton::Left, 0),
        MouseButton::Right => (CGMouseButton::Right, 1),
        MouseButton::Middle => (CGMouseButton::Center, 2),
        MouseButton::Back => (CGMouseButton::Center, 3),
        MouseButton::Forward => (CGMouseButton::Center, 4),
    }
}

fn media_key(hid: HidUsage) -> Option<u16> {
    // NX_KEYTYPE_* values are system-defined auxiliary controls, not kVK codes.
    match hid.0 {
        0x070080 | 0x0c00e9 => Some(0),
        0x070081 | 0x0c00ea => Some(1),
        0x0c006f => Some(2),
        0x0c0070 => Some(3),
        0x07007f | 0x0c00e2 => Some(7),
        0x0c00b8 => Some(14),
        0x0c00cd => Some(16),
        0x0c00b5 => Some(17),
        0x0c00b6 => Some(18),
        0x0c00b3 => Some(19),
        0x0c00b4 => Some(20),
        _ => None,
    }
}

fn post_media_key(key: u16, down: bool, repeated: bool, flags: CGEventFlags) -> Result<()> {
    objc2::rc::autoreleasepool(|_| {
        let state = if down { 0x0a } else { 0x0b };
        let data = ((key as isize) << 16) | (state << 8) | isize::from(repeated);
        let event = NSEvent::otherEventWithType_location_modifierFlags_timestamp_windowNumber_context_subtype_data1_data2(
            NSEventType::SystemDefined, NSPoint::new(0.0, 0.0),
            NSEventModifierFlags::from_bits_retain(flags.bits() as usize),
            0.0, 0, None, 8, data, -1,
        ).ok_or_else(|| event_error(()))?;
        let cg_event = event.CGEvent().ok_or_else(|| event_error(()))?;
        // SAFETY: The retained CGEvent is live across this borrowed, non-owning
        // call. NSEvent and Quartz expose the same native CGEventRef type.
        unsafe {
            let native = std::ptr::from_ref(&*cg_event).cast();
            CGEventSetIntegerValueField(
                native,
                core_graphics::event::EventField::EVENT_SOURCE_USER_DATA,
                i64::from(crate::capture::INJECTED_TAG),
            );
            CGEventPost(0, native);
        };
        Ok(())
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn quartz_scroll_uses_distinct_gesture_and_momentum_values() {
        for (phase, expected) in [
            (None, 0),
            (Some(ScrollPhase::Began), 1),
            (Some(ScrollPhase::Changed), 2),
            (Some(ScrollPhase::Ended), 4),
            (Some(ScrollPhase::Cancelled), 8),
        ] {
            assert_eq!(quartz_scroll_phases(phase, None), (expected, 0));
        }
        for (momentum, expected) in [
            (None, 0),
            (Some(MomentumPhase::Began), 1),
            (Some(MomentumPhase::Continued), 2),
            (Some(MomentumPhase::Ended), 3),
        ] {
            assert_eq!(quartz_scroll_phases(None, momentum), (0, expected));
        }
    }

    #[test]
    fn quartz_wheel_parameters_keep_pixel_units_and_zero_delta_boundaries() {
        let changed =
            quartz_scroll_event(ScrollUnit::Pixel, 7, 3, Some(ScrollPhase::Changed), None).unwrap();
        assert_eq!(changed.unit, ScrollEventUnit::PIXEL);
        assert_eq!((changed.vertical, changed.horizontal), (3, -7));
        assert_eq!((changed.phase, changed.momentum), (2, 0));
        let end =
            quartz_scroll_event(ScrollUnit::Pixel, 0, 0, None, Some(MomentumPhase::Ended)).unwrap();
        assert_eq!((end.vertical, end.horizontal), (0, 0));
        assert_eq!((end.phase, end.momentum), (0, 3));
        assert!(quartz_scroll_event(ScrollUnit::Pixel, 0, 0, None, None).is_none());
    }

    #[test]
    fn releasing_one_shift_preserves_the_other() {
        let mut held = HeldInputs::default();
        held.press(HeldInput::Key(HidUsage::keyboard(0xe1)));
        held.press(HeldInput::Key(HidUsage::keyboard(0xe5)));
        let flags = modifier_flags(false, &held, Some(HeldInput::Key(HidUsage::keyboard(0xe1))));
        assert!(flags.contains(CGEventFlags::CGEventFlagShift));
        assert_eq!(flags.bits() & 0x6, 0x4);
    }
}
