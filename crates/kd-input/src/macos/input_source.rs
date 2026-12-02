//! Main-thread access to the macOS desktop's enabled keyboard input sources.

use std::{ffi::c_void, ptr};

use core_foundation::{
    array::{CFArray, CFArrayRef},
    base::{CFType, CFTypeRef, TCFType},
    boolean::{CFBoolean, CFBooleanRef},
    dictionary::{CFDictionary, CFDictionaryRef},
    string::{CFString, CFStringRef},
};
use core_foundation_sys::notification_center::{
    CFNotificationCenterAddObserver, CFNotificationCenterGetDistributedCenter,
    CFNotificationCenterRef, CFNotificationCenterRemoveObserver,
    CFNotificationSuspensionBehaviorDeliverImmediately,
};
use objc2::MainThreadMarker;

#[link(name = "Carbon", kind = "framework")]
unsafe extern "C" {
    fn TISCopyCurrentKeyboardInputSource() -> CFTypeRef;
    fn TISCopyCurrentASCIICapableKeyboardInputSource() -> CFTypeRef;
    fn TISCreateInputSourceList(properties: CFDictionaryRef, include_all: u8) -> CFArrayRef;
    fn TISGetInputSourceProperty(source: CFTypeRef, key: CFStringRef) -> *const c_void;
    fn TISSelectInputSource(source: CFTypeRef) -> i32;

    static kTISPropertyInputSourceID: CFStringRef;
    static kTISPropertyLocalizedName: CFStringRef;
    static kTISPropertyInputSourceIsASCIICapable: CFStringRef;
    static kTISPropertyInputSourceIsSelectCapable: CFStringRef;
    static kTISPropertyInputSourceCategory: CFStringRef;
    static kTISCategoryKeyboardInputSource: CFStringRef;
    static kTISNotifySelectedKeyboardInputSourceChanged: CFStringRef;
}

/// A retained native input source, tied to the owning thread.
#[derive(Clone, PartialEq)]
pub struct KeyboardInputSource(CFType);

/// Metadata for the current keyboard input source.
pub struct InputSourceInfo {
    /// The system's unique identifier for this keyboard or input mode.
    pub id: String,
    /// The name in the system's current language.
    pub localized_name: String,
    /// Whether the source can directly generate ASCII.
    pub ascii_capable: bool,
}

/// Access to Text Input Sources, which requires the main thread in UI processes.
pub struct KeyboardInputSources {
    main: MainThreadMarker,
}

impl KeyboardInputSources {
    /// Creates a main-thread system input source handle.
    pub fn new(main: MainThreadMarker) -> Self {
        Self { main }
    }

    /// The currently selected keyboard source, including input methods and modes.
    pub fn current(&self) -> Option<KeyboardInputSource> {
        // SAFETY: A non-null Copy result is retained for us.
        unsafe { copied_source(TISCopyCurrentKeyboardInputSource()) }
    }

    /// The most recently selected input source capable of ASCII.
    pub fn ascii(&self) -> Option<KeyboardInputSource> {
        // SAFETY: A non-null Copy result is retained for us.
        unsafe { copied_source(TISCopyCurrentASCIICapableKeyboardInputSource()) }
    }

    /// Lists the enabled, programmatically selectable keyboard input sources.
    pub fn enabled_keyboards(&self) -> Vec<KeyboardInputSource> {
        // SAFETY: The property keys and category value are immutable CFStrings
        // owned by Carbon. The returned array owns only TIS input source refs.
        unsafe {
            let keyboard = CFString::wrap_under_get_rule(kTISCategoryKeyboardInputSource);
            let filter = CFDictionary::from_CFType_pairs(&[
                (
                    CFString::wrap_under_get_rule(kTISPropertyInputSourceCategory),
                    keyboard.as_CFType(),
                ),
                (
                    CFString::wrap_under_get_rule(kTISPropertyInputSourceIsSelectCapable),
                    CFBoolean::true_value().as_CFType(),
                ),
            ]);
            let list = TISCreateInputSourceList(filter.as_concrete_TypeRef(), 0);
            if list.is_null() {
                return Vec::new();
            }
            let list: CFArray<CFType> = CFArray::wrap_under_create_rule(list);
            list.iter()
                .map(|source| KeyboardInputSource((*source).clone()))
                .collect()
        }
    }

    /// Reads the identifier, localized name and ASCII capability of a source.
    pub fn describe(&self, source: &KeyboardInputSource) -> Option<InputSourceInfo> {
        // SAFETY: The source stays retained throughout these property reads.
        // Carbon defines the returned types for these property keys.
        unsafe {
            let raw = source.0.as_CFTypeRef();
            let property = |key| {
                let value: CFStringRef = TISGetInputSourceProperty(raw, key).cast();
                (!value.is_null()).then(|| CFString::wrap_under_get_rule(value).to_string())
            };
            let id = property(kTISPropertyInputSourceID)?;
            let localized_name = property(kTISPropertyLocalizedName).unwrap_or_else(|| id.clone());
            let ascii: CFBooleanRef =
                TISGetInputSourceProperty(raw, kTISPropertyInputSourceIsASCIICapable).cast();
            let ascii_capable = !ascii.is_null() && CFBoolean::wrap_under_get_rule(ascii).into();
            Some(InputSourceInfo {
                id,
                localized_name,
                ascii_capable,
            })
        }
    }

    /// Selects an enabled keyboard input source.
    pub fn select(&self, source: &KeyboardInputSource) -> crate::Result<()> {
        // SAFETY: The source is a retained TIS input source on the main thread.
        let status = unsafe { TISSelectInputSource(source.0.as_CFTypeRef()) };
        if status == 0 {
            Ok(())
        } else {
            Err(crate::InputError::Os {
                operation: "select macOS keyboard input source",
                source: std::io::Error::other(format!("TIS returned {status}")),
            })
        }
    }

    /// Observes input-source changes on the main run loop until the handle is dropped.
    pub fn observe(&self, changed: fn()) -> Option<InputSourceObserver> {
        // SAFETY: The notification center and name are owned by the system.
        // The observer keeps the context allocation alive until deregistration.
        unsafe {
            let center = CFNotificationCenterGetDistributedCenter();
            if center.is_null() {
                return None;
            }
            let callback = Box::new(changed);
            CFNotificationCenterAddObserver(
                center,
                ptr::from_ref(callback.as_ref()).cast(),
                selected_source_changed,
                kTISNotifySelectedKeyboardInputSourceChanged,
                ptr::null(),
                // AppKit can suspend distributed notifications while the host is in the background.
                CFNotificationSuspensionBehaviorDeliverImmediately,
            );
            Some(InputSourceObserver {
                center,
                callback,
                _main: self.main,
            })
        }
    }
}

unsafe fn copied_source(source: CFTypeRef) -> Option<KeyboardInputSource> {
    // SAFETY: The caller owns any non-null TIS Copy result.
    (!source.is_null())
        .then(|| KeyboardInputSource(unsafe { CFType::wrap_under_create_rule(source) }))
}

/// A distributed notification registration for the selected input source.
pub struct InputSourceObserver {
    center: CFNotificationCenterRef,
    callback: Box<fn()>,
    _main: MainThreadMarker,
}

impl Drop for InputSourceObserver {
    fn drop(&mut self) {
        // SAFETY: Deregistration uses the same context and notification name as
        // registration and occurs on the main thread before the context is freed.
        unsafe {
            CFNotificationCenterRemoveObserver(
                self.center,
                ptr::from_ref(self.callback.as_ref()).cast(),
                kTISNotifySelectedKeyboardInputSourceChanged,
                ptr::null(),
            );
        }
    }
}

extern "C" fn selected_source_changed(
    _: CFNotificationCenterRef,
    context: *mut c_void,
    _: CFStringRef,
    _: *const c_void,
    _: CFDictionaryRef,
) {
    // SAFETY: The main run loop delivers distributed notifications to the
    // registered pointer, which holds one fn() until deregistration.
    let callback = unsafe { *context.cast::<fn()>() };
    callback();
}
