/// Returns the system computer name, bounded to the device-label wire limit.
pub fn default_device_name() -> String {
    let name = system_name().unwrap_or_else(|| crate::build_config().product_name.into());
    let mut name: String = name.trim().chars().filter(|ch| !ch.is_control()).collect();
    while name.len() > 128 {
        name.pop();
    }
    if name.is_empty() {
        crate::build_config().product_name.into()
    } else {
        name
    }
}

pub(crate) fn validate(name: &str) -> crate::Result<&str> {
    let name = name.trim();
    if name.is_empty() || name.len() > 128 || name.chars().any(char::is_control) {
        return Err(crate::host_security::failure(
            "invalid_argument",
            "Device name must contain 1 to 128 printable UTF-8 bytes",
        ));
    }
    Ok(name)
}

#[cfg(target_os = "macos")]
fn system_name() -> Option<String> {
    use std::{
        ffi::{c_char, c_void},
        ptr,
    };
    #[link(name = "SystemConfiguration", kind = "framework")]
    unsafe extern "C" {
        fn SCDynamicStoreCopyComputerName(
            store: *const c_void,
            encoding: *mut u32,
        ) -> *const c_void;
    }
    #[link(name = "CoreFoundation", kind = "framework")]
    unsafe extern "C" {
        fn CFStringGetCString(
            value: *const c_void,
            buffer: *mut c_char,
            size: isize,
            encoding: u32,
        ) -> u8;
        fn CFRelease(value: *const c_void);
    }
    // SAFETY: The copy call owns a CFString, released after bounded UTF-8 conversion.
    unsafe {
        let value = SCDynamicStoreCopyComputerName(ptr::null(), ptr::null_mut());
        if value.is_null() {
            return None;
        }
        let mut bytes = [0u8; 4096];
        let valid = CFStringGetCString(
            value,
            bytes.as_mut_ptr().cast(),
            bytes.len() as isize,
            0x08000100,
        ) != 0;
        CFRelease(value);
        valid.then(|| {
            String::from_utf8_lossy(
                &bytes[..bytes
                    .iter()
                    .position(|byte| *byte == 0)
                    .unwrap_or(bytes.len())],
            )
            .into_owned()
        })
    }
}
#[cfg(windows)]
fn system_name() -> Option<String> {
    #[link(name = "kernel32")]
    unsafe extern "system" {
        fn GetComputerNameW(buffer: *mut u16, size: *mut u32) -> i32;
    }
    let mut name = [0u16; 256];
    let mut size = name.len() as u32;
    // SAFETY: The buffer has the capacity supplied to the OS and lives through the call.
    (unsafe { GetComputerNameW(name.as_mut_ptr(), &mut size) } != 0)
        .then(|| String::from_utf16_lossy(&name[..size as usize]))
}
#[cfg(target_os = "linux")]
fn system_name() -> Option<String> {
    unsafe extern "C" {
        fn gethostname(buffer: *mut std::ffi::c_char, length: usize) -> i32;
    }
    let mut name = [0u8; 256];
    // SAFETY: The writable buffer is valid for the supplied capacity.
    (unsafe { gethostname(name.as_mut_ptr().cast(), name.len()) } == 0).then(|| {
        String::from_utf8_lossy(
            &name[..name
                .iter()
                .position(|byte| *byte == 0)
                .unwrap_or(name.len())],
        )
        .into_owned()
    })
}
#[cfg(target_os = "android")]
fn system_name() -> Option<String> {
    use std::ffi::{CStr, c_char};

    unsafe extern "C" {
        fn __system_property_get(name: *const c_char, value: *mut c_char) -> i32;
    }

    fn property(name: &CStr) -> Option<String> {
        let mut value = [0; 92];
        // SAFETY: name is NUL-terminated and value has Android's PROP_VALUE_MAX bytes.
        let len = unsafe { __system_property_get(name.as_ptr(), value.as_mut_ptr()) };
        (len > 0).then(|| {
            // SAFETY: Android NUL-terminates a present property value.
            unsafe { CStr::from_ptr(value.as_ptr()) }
                .to_string_lossy()
                .into_owned()
        })
    }

    let names = [
        property(c"ro.product.manufacturer"),
        property(c"ro.product.model"),
    ];
    Some(names.into_iter().flatten().collect::<Vec<_>>().join(" "))
}

#[cfg(not(any(
    target_os = "macos",
    windows,
    target_os = "linux",
    target_os = "android"
)))]
fn system_name() -> Option<String> {
    None
}
