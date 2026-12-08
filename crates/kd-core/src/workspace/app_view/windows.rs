//! Reads standard AX windows, including windows outside the active Space.

use std::{
    ffi::{c_char, c_void},
    ptr,
    sync::OnceLock,
};

use kd_a11y::{
    Error, Result, WindowId,
    workspace::{Process, Window},
};
use objc2_foundation::{NSString, ns_string};

type Cf = *const c_void;
type WindowNumber = unsafe extern "C" fn(Cf, *mut u32) -> i32;

#[link(name = "ApplicationServices", kind = "framework")]
unsafe extern "C" {
    fn AXUIElementCreateApplication(pid: i32) -> Cf;
    fn AXUIElementGetTypeID() -> usize;
    fn AXUIElementCopyAttributeValue(element: Cf, attribute: Cf, value: *mut Cf) -> i32;
    fn AXUIElementSetMessagingTimeout(element: Cf, timeout: f32) -> i32;
}

#[link(name = "CoreFoundation", kind = "framework")]
unsafe extern "C" {
    fn CFRelease(value: Cf);
    fn CFEqual(left: Cf, right: Cf) -> u8;
    fn CFGetTypeID(value: Cf) -> usize;
    fn CFArrayGetTypeID() -> usize;
    fn CFArrayGetCount(array: Cf) -> isize;
    fn CFArrayGetValueAtIndex(array: Cf, index: isize) -> Cf;
}

struct Retained(Cf);

impl Drop for Retained {
    fn drop(&mut self) {
        // SAFETY: This wrapper owns one reference from an AX create or copy call.
        unsafe { CFRelease(self.0) }
    }
}

fn status(code: i32) -> Result<()> {
    match code {
        0 => Ok(()),
        -25211 => Err(Error::PermissionDenied("macOS accessibility")),
        -25202 => Err(Error::StaleElement),
        _ => Err(Error::Platform(format!("AXError {code}"))),
    }
}

fn attribute(element: Cf, key: &NSString) -> Result<Option<Retained>> {
    let mut value = ptr::null();
    // SAFETY: NSString bridges to CFString, and the output points to a writable CFTypeRef.
    let code =
        unsafe { AXUIElementCopyAttributeValue(element, ptr::from_ref(key).cast(), &mut value) };
    if matches!(code, -25205 | -25212) {
        return Ok(None);
    }
    status(code)?;
    Ok((!value.is_null()).then_some(()).map(|()| Retained(value)))
}

fn equals(value: &Retained, expected: &NSString) -> bool {
    // SAFETY: Both objects are live CF values. NSString bridges to CFString.
    unsafe { CFEqual(value.0, ptr::from_ref(expected).cast()) != 0 }
}

fn window_number() -> Option<WindowNumber> {
    unsafe extern "C" {
        fn dlsym(handle: *mut c_void, symbol: *const c_char) -> *mut c_void;
    }
    static LOOKUP: OnceLock<Option<WindowNumber>> = OnceLock::new();
    *LOOKUP.get_or_init(|| {
        const RTLD_DEFAULT: *mut c_void = ptr::without_provenance_mut((-2_isize) as usize);
        // SAFETY: RTLD_DEFAULT looks up the declared symbol in already loaded images.
        let symbol = unsafe { dlsym(RTLD_DEFAULT, c"_AXUIElementGetWindow".as_ptr()) };
        if symbol.is_null() {
            None
        } else {
            // SAFETY: This AX function takes an element and a CGWindowID output.
            Some(unsafe { std::mem::transmute::<*mut c_void, WindowNumber>(symbol) })
        }
    })
}

pub(super) fn supported() -> bool {
    window_number().is_some()
}

pub(super) fn standard(owner: Process) -> Result<Vec<Window>> {
    let window_number = window_number().ok_or(Error::Unsupported("macOS AX window identity"))?;
    // SAFETY: The identity was resolved through the local application's catalog.
    let raw = unsafe { AXUIElementCreateApplication(owner.pid as i32) };
    if raw.is_null() {
        return Err(Error::WindowNotFound);
    }
    let app = Retained(raw);
    // SAFETY: The retained element is a live AX application reference.
    status(unsafe { AXUIElementSetMessagingTimeout(app.0, 0.5) })?;
    let Some(windows) = attribute(app.0, ns_string!("AXWindows"))? else {
        return Ok(Vec::new());
    };
    // SAFETY: The attribute result is retained as a CF object.
    if unsafe { CFGetTypeID(windows.0) != CFArrayGetTypeID() } {
        return Err(Error::Unavailable("AXWindows array".into()));
    }
    let mut result = Vec::new();
    // SAFETY: The retained AXWindows array already passed its CF type check.
    let element_type = unsafe { AXUIElementGetTypeID() };
    for index in 0..unsafe { CFArrayGetCount(windows.0) } {
        // SAFETY: Each index belongs to the retained CFArray.
        let element = unsafe { CFArrayGetValueAtIndex(windows.0, index) };
        // SAFETY: AXWindows holds retained CF objects at these indices.
        if element.is_null() || unsafe { CFGetTypeID(element) } != element_type {
            continue;
        }
        let subrole = match attribute(element, ns_string!("AXSubrole")) {
            Ok(subrole) => subrole,
            Err(Error::StaleElement) => continue,
            Err(error) => return Err(error),
        };
        if !subrole.is_some_and(|value| equals(&value, ns_string!("AXStandardWindow"))) {
            continue;
        }
        let mut id = 0;
        // SAFETY: The element remains live through the array and the output is writable.
        match status(unsafe { window_number(element, &mut id) }) {
            Ok(()) if id != 0 => result.push(Window {
                id: WindowId(u64::from(id)),
                owner,
            }),
            Err(error @ Error::PermissionDenied(_)) => return Err(error),
            _ => {}
        }
    }
    if let Some(main) = attribute(app.0, ns_string!("AXMainWindow")).ok().flatten()
        // SAFETY: The copy-rule result is a live CF object.
        && unsafe { CFGetTypeID(main.0) } == element_type
    {
        let mut id = 0;
        // SAFETY: AXMainWindow returns a retained AX window reference.
        if unsafe { window_number(main.0, &mut id) } == 0
            && let Some(index) = result
                .iter()
                .position(|window| window.id.0 == u64::from(id))
        {
            result.swap(0, index);
        }
    }
    Ok(result)
}
