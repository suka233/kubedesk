use std::ffi::c_void;
use std::mem::size_of;
use std::ptr::{NonNull, null_mut};

use objc2::MainThreadMarker;

type EventTarget = *mut c_void;
type Event = *mut c_void;
type EventHandler = *mut c_void;
type EventHotKey = *mut c_void;
type OSStatus = i32;

const KEYBOARD: u32 = u32::from_be_bytes(*b"keyb");
const HOT_KEY_PRESSED: u32 = 5;
const DIRECT_OBJECT: u32 = u32::from_be_bytes(*b"----");
const HOT_KEY_ID: u32 = u32::from_be_bytes(*b"hkid");
const SIGNATURE: u32 = u32::from_be_bytes(*b"KDMR");
const EVENT_NOT_HANDLED: OSStatus = -9874;
const ANSI_R: u32 = 0x0f;
const CONTROL_OPTION_COMMAND: u32 = (1 << 12) | (1 << 11) | (1 << 8);

#[repr(C)]
struct EventType {
    class: u32,
    kind: u32,
}

#[repr(C)]
struct HotKeyId {
    signature: u32,
    id: u32,
}

#[link(name = "Carbon", kind = "framework")]
unsafe extern "C" {
    fn GetApplicationEventTarget() -> EventTarget;
    fn InstallEventHandler(
        target: EventTarget,
        handler: extern "C" fn(*mut c_void, Event, *mut c_void) -> OSStatus,
        count: usize,
        types: *const EventType,
        context: *mut c_void,
        installed: *mut EventHandler,
    ) -> OSStatus;
    fn RemoveEventHandler(handler: EventHandler) -> OSStatus;
    fn RegisterEventHotKey(
        code: u32,
        modifiers: u32,
        id: HotKeyId,
        target: EventTarget,
        options: u32,
        registered: *mut EventHotKey,
    ) -> OSStatus;
    fn UnregisterEventHotKey(key: EventHotKey) -> OSStatus;
    fn GetEventParameter(
        event: Event,
        name: u32,
        desired_type: u32,
        actual_type: *mut u32,
        buffer_size: usize,
        actual_size: *mut usize,
        data: *mut c_void,
    ) -> OSStatus;
}

pub(super) struct HotKey {
    _main: MainThreadMarker,
    key: NonNull<c_void>,
    handler: NonNull<c_void>,
}

impl HotKey {
    pub(super) fn register(main: MainThreadMarker, id: u32) -> Result<Self, OSStatus> {
        // SAFETY: Carbon hot keys and their application target are main-thread only.
        let (target, handler) = unsafe {
            let target = GetApplicationEventTarget();
            let mut handler = null_mut();
            let status = InstallEventHandler(
                target,
                pressed,
                1,
                &EventType {
                    class: KEYBOARD,
                    kind: HOT_KEY_PRESSED,
                },
                null_mut(),
                &mut handler,
            );
            (target, handle(status, handler)?)
        };
        let mut key = null_mut();
        // SAFETY: the application target remains valid and the out pointer is writable.
        let status = unsafe {
            RegisterEventHotKey(
                ANSI_R,
                CONTROL_OPTION_COMMAND,
                HotKeyId {
                    signature: SIGNATURE,
                    id,
                },
                target,
                0,
                &mut key,
            )
        };
        match handle(status, key) {
            Ok(key) => Ok(Self {
                _main: main,
                key,
                handler,
            }),
            Err(status) => {
                // SAFETY: registration failed and this handler has no other owner.
                unsafe { RemoveEventHandler(handler.as_ptr()) };
                Err(status)
            }
        }
    }
}

fn handle(status: OSStatus, reference: *mut c_void) -> Result<NonNull<c_void>, OSStatus> {
    if status == 0 {
        NonNull::new(reference).ok_or(EVENT_NOT_HANDLED)
    } else {
        Err(status)
    }
}

impl Drop for HotKey {
    fn drop(&mut self) {
        // SAFETY: these are live owned registrations on the same main thread.
        unsafe {
            UnregisterEventHotKey(self.key.as_ptr());
            RemoveEventHandler(self.handler.as_ptr());
        }
    }
}

extern "C" fn pressed(_: *mut c_void, event: Event, _: *mut c_void) -> OSStatus {
    let mut id = HotKeyId {
        signature: 0,
        id: 0,
    };
    // SAFETY: Carbon supplies the event for this invocation. The buffer matches EventHotKeyID.
    let status = unsafe {
        GetEventParameter(
            event,
            DIRECT_OBJECT,
            HOT_KEY_ID,
            null_mut(),
            size_of::<HotKeyId>(),
            null_mut(),
            (&mut id as *mut HotKeyId).cast(),
        )
    };
    if status == 0 && id.signature == SIGNATURE && super::invoke(id.id, super::Trigger::Shortcut) {
        0
    } else {
        EVENT_NOT_HANDLED
    }
}
