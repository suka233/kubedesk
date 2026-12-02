use std::sync::{Mutex, OnceLock};

use crate::api::BridgeError;

/// Native plugin callbacks. Registration and removal run on the platform thread;
/// submission may run on a conversion worker. Submission copies before returning.
#[repr(C)]
#[derive(Clone, Copy)]
pub struct TextureCallbacks {
    pub abi_version: u32,
    pub struct_size: usize,
    pub register_texture: Option<unsafe extern "C" fn() -> i64>,
    pub submit_bgra: Option<unsafe extern "C" fn(i64, *const u8, usize, u32, u32, usize) -> bool>,
    pub unregister_texture: Option<unsafe extern "C" fn(i64)>,
}

static CALLBACKS: OnceLock<Mutex<Option<TextureCallbacks>>> = OnceLock::new();

fn callbacks() -> Result<TextureCallbacks, BridgeError> {
    CALLBACKS
        .get_or_init(|| Mutex::new(None))
        .lock()
        .expect("texture callbacks poisoned")
        .ok_or_else(|| {
            BridgeError::new(
                "unsupported",
                "The native texture plugin is not initialized",
            )
        })
}

pub(crate) fn register() -> Result<i64, BridgeError> {
    let callback = callbacks()?.register_texture.expect("validated callback");
    // SAFETY: installed by the engine plugin; this function runs on its platform thread.
    let id = unsafe { callback() };
    if id < 0 {
        return Err(BridgeError::new("network", "Texture registration failed"));
    }
    Ok(id)
}

pub(crate) fn submit(id: i64, pixels: &[u8], width: u32, height: u32) -> bool {
    let Ok(callbacks) = callbacks() else {
        return false;
    };
    // SAFETY: the slice remains alive for the synchronous copy, and the plugin
    // validates length/dimensions. Unregistration awaits the conversion worker.
    unsafe {
        callbacks.submit_bgra.expect("validated callback")(
            id,
            pixels.as_ptr(),
            pixels.len(),
            width,
            height,
            width as usize * 4,
        )
    }
}

pub(crate) fn unregister(id: i64) {
    if let Ok(callbacks) = callbacks() {
        // SAFETY: platform-thread actor owns the registration and calls once.
        unsafe { callbacks.unregister_texture.expect("validated callback")(id) };
    }
}

/// Installs one engine's texture callbacks and starts its platform-thread executor.
///
/// # Safety
/// The table must point to a readable TextureCallbacks with functions that remain
/// valid until shutdown. Call this, poll and shutdown on the same platform thread.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn kd_flutter_initialize(table: *const TextureCallbacks) -> bool {
    if table.is_null() {
        return false;
    }
    // SAFETY: required by the caller contract, checked for null above.
    let table = unsafe { *table };
    if table.abi_version != 1
        || table.struct_size != std::mem::size_of::<TextureCallbacks>()
        || table.register_texture.is_none()
        || table.submit_bgra.is_none()
        || table.unregister_texture.is_none()
    {
        return false;
    }
    if !crate::runtime::initialize() {
        return false;
    }
    *CALLBACKS
        .get_or_init(|| Mutex::new(None))
        .lock()
        .expect("texture callbacks poisoned") = Some(table);
    true
}

/// Gives ready SDK tasks a bounded turn on the owning platform thread.
#[unsafe(no_mangle)]
pub extern "C" fn kd_flutter_poll() {
    crate::runtime::poll();
}

/// Releases SDK tasks before the engine's texture registry is destroyed.
#[unsafe(no_mangle)]
pub extern "C" fn kd_flutter_shutdown() {
    crate::runtime::shutdown();
    *CALLBACKS
        .get_or_init(|| Mutex::new(None))
        .lock()
        .expect("texture callbacks poisoned") = None;
}
