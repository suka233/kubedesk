use std::{ffi::c_void, mem::size_of_val, ptr};

use windows::core::{GUID, HRESULT};

// Shared with the driver so a single ETW session captures both processes.
const PROVIDER: GUID = GUID::from_u128(0x16a871a8_7493_4746_b169_8ff66132eb47);
const EVENT_PROVIDER_SET_TRAITS: u32 = 2;
const EVENT_METADATA: u32 = 1;
const PROVIDER_METADATA: u32 = 2;

#[repr(C)]
struct EventDescriptor {
    id: u16,
    version: u8,
    channel: u8,
    level: u8,
    opcode: u8,
    task: u16,
    keyword: u64,
}

#[repr(C)]
struct DataDescriptor {
    address: u64,
    size: u32,
    kind: u32,
}

impl DataDescriptor {
    fn new<T>(value: &T, kind: u32) -> Self {
        Self {
            address: ptr::from_ref(value) as usize as u64,
            size: size_of_val(value) as u32,
            kind,
        }
    }
}

#[repr(C)]
struct Metadata<const N: usize> {
    size: [u8; 2],
    data: [u8; N],
}

impl<const N: usize> Metadata<N> {
    fn new(data: [u8; N]) -> Self {
        Self {
            size: ((N + 2) as u16).to_le_bytes(),
            data,
        }
    }
}

type EnableCallback =
    unsafe extern "system" fn(*const GUID, u32, u8, u64, u64, *mut c_void, *mut c_void);

#[link(name = "advapi32")]
unsafe extern "system" {
    fn EventRegister(
        provider: *const GUID,
        callback: Option<EnableCallback>,
        context: *mut c_void,
        handle: *mut u64,
    ) -> u32;
    fn EventSetInformation(handle: u64, class: u32, value: *const c_void, size: u32) -> u32;
    fn EventWrite(
        handle: u64,
        event: *const EventDescriptor,
        count: u32,
        data: *const DataDescriptor,
    ) -> u32;
    fn EventUnregister(handle: u64) -> u32;
}

// The client sees CreateFileW failures returned before WDF receives a request.
pub(super) fn write(status: HRESULT) {
    let provider = Metadata::new(*b"KubeDesk.VirtualDisplay\0");
    // TraceLogging metadata contains event tags, the event name and a hex UInt32 field (0x14).
    let fields = Metadata::new(*b"\0ControlOpen\0HResult\0\x14");
    let event = EventDescriptor {
        id: 0,
        version: 0,
        channel: 11, // TraceLogging
        level: 4,    // Information
        opcode: 0,
        task: 0,
        keyword: 1,
    };
    let data = [
        DataDescriptor::new(&provider, PROVIDER_METADATA),
        DataDescriptor::new(&fields, EVENT_METADATA),
        DataDescriptor::new(&status.0, 0),
    ];
    let mut handle = 0;
    // SAFETY: The SDK descriptors and their data remain live until the synchronous write returns.
    unsafe {
        if EventRegister(&PROVIDER, None, ptr::null_mut(), &mut handle) != 0 {
            return;
        }
        if EventSetInformation(
            handle,
            EVENT_PROVIDER_SET_TRAITS,
            ptr::from_ref(&provider).cast(),
            size_of_val(&provider) as u32,
        ) == 0
        {
            EventWrite(handle, &event, data.len() as u32, data.as_ptr());
        }
        EventUnregister(handle);
    }
}
