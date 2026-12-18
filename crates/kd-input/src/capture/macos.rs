use std::{cell::Cell, ffi::c_void, ptr, sync::mpsc::TryRecvError, time::Duration};

use core_foundation::{
    base::{CFType, TCFType},
    boolean::CFBoolean,
    dictionary::{CFDictionary, CFDictionaryRef},
    mach_port::{CFMachPort, CFMachPortRef},
    runloop::{CFRunLoop, CFRunLoopSource, CFRunLoopSourceRef, kCFRunLoopDefaultMode},
    string::CFString,
};
use core_graphics::{
    display::{CGDisplay, CGPoint},
    event::{CGEvent, CGEventType, EventField},
    event_source::{CGEventSource, CGEventSourceStateID},
};

use super::*;

const TAP_DISABLED_TIMEOUT: u32 = 0xffff_fffe;
const TAP_DISABLED_USER: u32 = 0xffff_ffff;
const CAN_SLEEP: u32 = 0xe000_0270;
const WILL_SLEEP: u32 = 0xe000_0280;
const DEFAULT_MODE: fn() -> core_foundation::string::CFStringRef =
    || unsafe { kCFRunLoopDefaultMode };

#[link(name = "CoreGraphics", kind = "framework")]
unsafe extern "C" {
    fn CGPreflightListenEventAccess() -> bool;
    fn CGRequestListenEventAccess() -> bool;
    fn CGSessionCopyCurrentDictionary() -> CFDictionaryRef;
    fn CGEventSourceKeyState(state: i32, key: u16) -> bool;
    fn CGEventSourceButtonState(state: i32, button: u32) -> bool;
    fn CGAssociateMouseAndMouseCursorPosition(connected: u32) -> i32;
    fn CGWarpMouseCursorPosition(point: CGPoint) -> i32;
    fn CGDisplayHideCursor(display: u32) -> i32;
    fn CGDisplayShowCursor(display: u32) -> i32;
    fn CGEventTapCreate(
        location: u32,
        placement: u32,
        options: u32,
        mask: u64,
        callback: unsafe extern "C" fn(*const c_void, u32, *mut c_void, *mut c_void) -> *mut c_void,
        context: *mut c_void,
    ) -> CFMachPortRef;
    fn CGEventTapEnable(tap: CFMachPortRef, enable: bool);
    fn CGEventGetIntegerValueField(event: *mut c_void, field: u32) -> i64;
    fn CGEventKeyboardGetUnicodeString(
        event: *mut c_void,
        max: usize,
        len: *mut usize,
        text: *mut u16,
    );
}

#[link(name = "Carbon", kind = "framework")]
unsafe extern "C" {
    fn IsSecureEventInputEnabled() -> bool;
}

#[link(name = "IOKit", kind = "framework")]
unsafe extern "C" {
    fn IORegisterForSystemPower(
        context: *mut c_void,
        port: *mut *mut c_void,
        callback: unsafe extern "C" fn(*mut c_void, u32, u32, *mut c_void),
        notifier: *mut u32,
    ) -> u32;
    fn IONotificationPortGetRunLoopSource(port: *mut c_void) -> CFRunLoopSourceRef;
    fn IOAllowPowerChange(connection: u32, cookie: isize) -> i32;
    fn IODeregisterForSystemPower(notifier: *mut u32) -> i32;
    fn IOServiceClose(connection: u32) -> i32;
    fn IONotificationPortDestroy(port: *mut c_void);
}

fn desktop_locked() -> bool {
    // SAFETY: Copy returns an owned dictionary or null when the session is unavailable.
    let dictionary = unsafe { CGSessionCopyCurrentDictionary() };
    if dictionary.is_null() {
        return true;
    }
    let dictionary =
        unsafe { CFDictionary::<CFString, CFType>::wrap_under_create_rule(dictionary) };
    let flag = |name| {
        dictionary
            .find(CFString::from_static_string(name))
            .and_then(|value| value.downcast::<CFBoolean>())
            .map(bool::from)
    };
    flag("CGSSessionScreenIsLocked") == Some(true) || flag("kCGSSessionOnConsoleKey") == Some(false)
}

pub(super) fn status() -> Status {
    let access = crate::permission_status() == crate::PermissionStatus::Granted;
    // SAFETY: These queries only read OS policy and session state.
    let (monitor, secure_input) =
        unsafe { (CGPreflightListenEventAccess(), IsSecureEventInputEnabled()) };
    Status {
        supported: true,
        permission: capture_permission(access, monitor),
        secure_input,
        locked: desktop_locked(),
    }
}

fn capture_permission(access: bool, monitor: bool) -> Permission {
    match (access, monitor) {
        (true, true) => Permission::Granted,
        (false, true) => Permission::NeedAccessibility,
        (true, false) => Permission::NeedInputMonitoring,
        (false, false) => Permission::NeedBoth,
    }
}

pub(super) fn request_input_monitoring() {
    // SAFETY: Quartz makes the request for the calling process without any borrowed arguments.
    unsafe { CGRequestListenEventAccess() };
}

#[cfg(test)]
#[test]
fn input_monitoring_and_accessibility_are_independent() {
    assert_eq!(
        capture_permission(true, false),
        Permission::NeedInputMonitoring
    );
    assert_eq!(
        capture_permission(false, true),
        Permission::NeedAccessibility
    );
    assert_eq!(capture_permission(false, false), Permission::NeedBoth);
    assert_eq!(capture_permission(true, true), Permission::Granted);
}

fn key_down(usage: u16) -> bool {
    // SAFETY: HID system state is read only and indexed by a mapped Quartz key code.
    mapping::hid_to_macos(HidUsage::keyboard(usage))
        .is_some_and(|key| unsafe { CGEventSourceKeyState(1, key) })
}

fn modifiers() -> u8 {
    (0..8).fold(0, |mask, i| mask | (u8::from(key_down(0xe0 + i)) << i))
}

pub(super) fn cursor() -> Option<Cursor> {
    let location =
        CGEvent::new(CGEventSource::new(CGEventSourceStateID::CombinedSessionState).ok()?)
            .ok()?
            .location();
    let modifiers = modifiers();
    let switch_slot = (0x1e..=0x21)
        .find(|usage| key_down(*usage))
        .and_then(|usage| shortcut(HidUsage::keyboard(usage), modifiers));
    // SAFETY: Button indices address the HID system state.
    let dragging = (0..5).any(|button| unsafe { CGEventSourceButtonState(1, button) });
    Some(Cursor {
        point: Point {
            x: location.x,
            y: location.y,
        },
        modifiers,
        switch_slot,
        dragging,
    })
}

struct Tap<'a> {
    events: &'a Events,
    hotkey: Hotkey,
    modifiers: Cell<u8>,
    released: Cell<Option<Release>>,
    run_loop: CFRunLoop,
    power: Cell<u32>,
    sleep_cookie: Cell<Option<isize>>,
}

impl Tap<'_> {
    fn release(&self, reason: Release) {
        self.released.set(Some(reason));
        self.run_loop.stop();
    }

    fn event(&self, kind: u32, event: *mut c_void) -> Result<Option<Event>, Release> {
        // SAFETY: Quartz owns this event for the duration of the callback.
        let field = |id| unsafe { CGEventGetIntegerValueField(event, id) };
        let event = match kind {
            10..=12 => {
                let code = field(EventField::KEYBOARD_EVENT_KEYCODE) as u16;
                let Some(usage) = mapping::macos_to_hid(code) else {
                    return Ok(None);
                };
                let before = self.modifiers.get();
                let mask = if usage.is_modifier() {
                    1 << (usage.usage() - 0xe0)
                } else {
                    0
                };
                let down = match kind {
                    10 => true,
                    11 => false,
                    _ if mask != 0 => before & mask == 0,
                    _ => unsafe { CGEventSourceKeyState(1, code) },
                };
                let modifiers = if down { before | mask } else { before & !mask };
                self.modifiers.set(modifiers);
                if down && self.hotkey.matches(usage, modifiers) {
                    return Err(Release::Hotkey);
                }
                if let Some(slot) = shortcut(usage, modifiers) {
                    return Ok(down.then_some(Event::Switch(slot)));
                }
                let character = if kind != 12 && collapsed(modifiers) & 0b1101 == 0 {
                    let mut text = [0; 2];
                    let mut len = 0;
                    // SAFETY: Both output buffers are valid and the string is capped at two UTF-16 units.
                    unsafe {
                        CGEventKeyboardGetUnicodeString(
                            event,
                            text.len(),
                            &mut len,
                            text.as_mut_ptr(),
                        )
                    };
                    char::decode_utf16(text.into_iter().take(len))
                        .next()
                        .and_then(Result::ok)
                        .filter(|c| !c.is_control())
                } else {
                    None
                };
                Event::Key {
                    usage,
                    down,
                    modifiers,
                    scan_code: u32::from(code),
                    virtual_key: u32::from(code),
                    character,
                }
            }
            5..=7 | 27 => Event::Motion {
                dx: field(EventField::MOUSE_EVENT_DELTA_X) as i32,
                dy: field(EventField::MOUSE_EVENT_DELTA_Y) as i32,
            },
            22 => {
                let continuous = field(EventField::SCROLL_WHEEL_EVENT_IS_CONTINUOUS) != 0;
                let (x, y, unit) = if continuous {
                    (
                        EventField::SCROLL_WHEEL_EVENT_POINT_DELTA_AXIS_2,
                        EventField::SCROLL_WHEEL_EVENT_POINT_DELTA_AXIS_1,
                        ScrollUnit::Pixel,
                    )
                } else {
                    (
                        EventField::SCROLL_WHEEL_EVENT_DELTA_AXIS_2,
                        EventField::SCROLL_WHEEL_EVENT_DELTA_AXIS_1,
                        ScrollUnit::Line,
                    )
                };
                Event::Wheel {
                    dx: -(field(x) as f64),
                    dy: -(field(y) as f64),
                    unit,
                }
            }
            1..=4 | 25 | 26 => {
                let button = match field(EventField::MOUSE_EVENT_BUTTON_NUMBER) {
                    0 => MouseButton::Left,
                    1 => MouseButton::Right,
                    2 => MouseButton::Middle,
                    3 => MouseButton::Back,
                    4 => MouseButton::Forward,
                    _ => return Ok(None),
                };
                Event::Button {
                    button,
                    down: matches!(kind, 1 | 3 | 25),
                }
            }
            _ => return Ok(None),
        };
        Ok(Some(event))
    }
}

unsafe extern "C" fn call_tap(
    _: *const c_void,
    kind: u32,
    event: *mut c_void,
    context: *mut c_void,
) -> *mut c_void {
    // SAFETY: The tap is installed on the worker run loop and removed before its context drops.
    let tap = unsafe { &*context.cast::<Tap<'_>>() };
    if matches!(kind, TAP_DISABLED_TIMEOUT | TAP_DISABLED_USER) {
        tap.release(Release::CaptureLost);
        return event;
    }
    if event.is_null() || tap.released.get().is_some() {
        return event;
    }
    // SAFETY: Quartz supplies a live event for this invocation.
    if unsafe { CGEventGetIntegerValueField(event, EventField::EVENT_SOURCE_USER_DATA) }
        == i64::from(INJECTED_TAG)
    {
        return event;
    }
    match tap
        .event(kind, event)
        .and_then(|event| event.map_or(Ok(()), |event| tap.events.push(event)))
    {
        Ok(()) => {}
        Err(reason) => tap.release(reason),
    }
    ptr::null_mut()
}

unsafe extern "C" fn power_event(context: *mut c_void, _: u32, kind: u32, cookie: *mut c_void) {
    // SAFETY: The power source shares the tap's worker run loop and context lifetime.
    let tap = unsafe { &*context.cast::<Tap<'_>>() };
    if kind == WILL_SLEEP {
        tap.sleep_cookie.set(Some(cookie as isize));
        tap.release(Release::Desktop);
    } else if kind == CAN_SLEEP {
        // SAFETY: The registration provides both the connection and acknowledgement cookie.
        unsafe { IOAllowPowerChange(tap.power.get(), cookie as isize) };
    }
}

struct PowerSource {
    port: *mut c_void,
    notifier: u32,
    connection: u32,
    source: Option<CFRunLoopSource>,
}

impl PowerSource {
    fn install(tap: &Tap<'_>) -> Self {
        let mut power = Self {
            port: ptr::null_mut(),
            notifier: 0,
            connection: 0,
            source: None,
        };
        // SAFETY: Registration is removed before the stack-owned context goes out of scope.
        unsafe {
            power.connection = IORegisterForSystemPower(
                ptr::from_ref(tap).cast_mut().cast(),
                &mut power.port,
                power_event,
                &mut power.notifier,
            );
            if power.connection != 0 {
                tap.power.set(power.connection);
                let source = IONotificationPortGetRunLoopSource(power.port);
                if !source.is_null() {
                    let source = CFRunLoopSource::wrap_under_get_rule(source);
                    tap.run_loop.add_source(&source, DEFAULT_MODE());
                    power.source = Some(source);
                }
            }
        }
        power
    }
}

impl Drop for PowerSource {
    fn drop(&mut self) {
        if let Some(source) = &self.source {
            CFRunLoop::get_current().remove_source(source, DEFAULT_MODE());
        }
        // SAFETY: The registration and port are owned here and cleaned up once.
        unsafe {
            if self.connection != 0 {
                IODeregisterForSystemPower(&mut self.notifier);
                IOServiceClose(self.connection);
            }
            if !self.port.is_null() {
                IONotificationPortDestroy(self.port);
            }
        }
    }
}

struct CursorGuard {
    anchor: Point,
    display: u32,
}

impl CursorGuard {
    fn new(anchor: Point) -> Result<Self, Error> {
        let display = CGDisplay::main().id;
        // SAFETY: Cursor association and visibility are balanced by the guard on the same worker.
        unsafe {
            if CGAssociateMouseAndMouseCursorPosition(0) != 0 {
                return Err(Error::Os(std::io::Error::other(
                    "could not disassociate cursor",
                )));
            }
            if CGDisplayHideCursor(display) != 0 {
                CGAssociateMouseAndMouseCursorPosition(1);
                return Err(Error::Os(std::io::Error::other("could not hide cursor")));
            }
        }
        Ok(Self { anchor, display })
    }
}

impl Drop for CursorGuard {
    fn drop(&mut self) {
        // SAFETY: Balances the two successful cursor operations in new.
        unsafe {
            CGAssociateMouseAndMouseCursorPosition(1);
            CGWarpMouseCursorPosition(CGPoint::new(self.anchor.x, self.anchor.y));
            CGDisplayShowCursor(self.display);
        }
    }
}

fn release_local_keys() {
    let Ok(source) = CGEventSource::new(CGEventSourceStateID::Private) else {
        return;
    };
    let mut released = [false; 256];
    for row in mapping::CODE_TABLE {
        let Some(key) = row.macos else { continue };
        if usize::from(key) >= released.len()
            || released[usize::from(key)]
            || !unsafe { CGEventSourceKeyState(1, key) }
        {
            continue;
        }
        if let Ok(event) = CGEvent::new_keyboard_event(source.clone(), key, false) {
            if row.hid.is_some_and(HidUsage::is_modifier) {
                event.set_type(CGEventType::FlagsChanged);
            }
            event.set_integer_value_field(
                EventField::EVENT_SOURCE_USER_DATA,
                i64::from(INJECTED_TAG),
            );
            event.post(core_graphics::event::CGEventTapLocation::HID);
            released[usize::from(key)] = true;
        }
    }
}

pub(super) fn run(
    settings: Settings,
    events: &Events,
    stop: &Receiver<Option<Point>>,
    ready: SyncSender<Result<(), Error>>,
) {
    let tap = Tap {
        events,
        hotkey: settings.hotkey,
        modifiers: Cell::new(settings.modifiers),
        released: Cell::new(None),
        run_loop: CFRunLoop::get_current(),
        power: Cell::new(0),
        sleep_cookie: Cell::new(None),
    };
    let mask = [1, 2, 3, 4, 5, 6, 7, 10, 11, 12, 22, 25, 26, 27]
        .into_iter()
        .fold(0, |mask, kind| mask | (1 << kind));
    // SAFETY: Active session tap, installed on this thread's loop with a live context.
    let port = unsafe {
        CGEventTapCreate(
            1,
            0,
            0,
            mask,
            call_tap,
            ptr::from_ref(&tap).cast_mut().cast(),
        )
    };
    if port.is_null() {
        let permission = status().permission;
        let error = if permission == Permission::Granted {
            Error::Desktop
        } else {
            Error::Permission(permission)
        };
        let _ = ready.send(Err(error));
        return;
    }
    // SAFETY: The create call returned an owned, non-null port.
    let port = unsafe { CFMachPort::wrap_under_create_rule(port) };
    let Ok(source) = port.create_runloop_source(0) else {
        let _ = ready.send(Err(Error::Desktop));
        return;
    };
    let _power = PowerSource::install(&tap);
    let mut cursor = match CursorGuard::new(settings.anchor) {
        Ok(cursor) => cursor,
        Err(error) => {
            let _ = ready.send(Err(error));
            return;
        }
    };
    tap.run_loop.add_source(&source, DEFAULT_MODE());
    // SAFETY: The port remains live until removed from the worker run loop below.
    unsafe { CGEventTapEnable(port.as_concrete_TypeRef(), true) };
    release_local_keys();
    let _ = ready.send(Ok(()));
    while tap.released.get().is_none() {
        if events.expired() {
            tap.release(Release::CaptureLost);
            break;
        }
        match stop.try_recv() {
            Ok(restore) => {
                cursor.anchor = restore.unwrap_or(settings.anchor);
                break;
            }
            Err(TryRecvError::Disconnected) => break,
            Err(TryRecvError::Empty) => {}
        }
        if desktop_locked() {
            tap.release(Release::Desktop);
            break;
        }
        // SAFETY: Query is read-only and does not change Secure Input.
        if unsafe { IsSecureEventInputEnabled() } {
            tap.release(Release::CaptureLost);
            break;
        }
        CFRunLoop::run_in_mode(DEFAULT_MODE(), Duration::from_millis(12), false);
    }
    unsafe { CGEventTapEnable(port.as_concrete_TypeRef(), false) };
    tap.run_loop.remove_source(&source, DEFAULT_MODE());
    drop(cursor);
    if let Some(cookie) = tap.sleep_cookie.get() {
        // SAFETY: Acknowledges the system callback only after restoring the cursor.
        unsafe { IOAllowPowerChange(tap.power.get(), cookie) };
    }
    if let Some(reason) = tap.released.get() {
        events.released(reason);
    }
}
