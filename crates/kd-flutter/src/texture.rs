use std::{
    ffi::c_void,
    sync::{Mutex, OnceLock},
};

#[cfg(target_os = "windows")]
use kd_sdk::unstable_internal::internal::kd_codec::D3dDecodedSurface;
use kd_sdk::unstable_internal::internal::kd_codec::DecodeTarget;
#[cfg(any(target_os = "macos", target_os = "windows"))]
use kd_sdk::unstable_internal::internal::kd_codec::{DecodedSurface, NativeDecodedFrame};

use crate::api::BridgeError;

#[cfg(any(target_os = "android", target_os = "ios"))]
#[path = "mobile_texture.rs"]
pub(crate) mod mobile;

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

/// Optional native surface callbacks installed by the desktop texture registry.
#[repr(C)]
#[derive(Clone, Copy)]
pub struct TextureSurfaceCallbacks {
    pub abi_version: u32,
    pub struct_size: usize,
    pub register_video: Option<unsafe extern "C" fn() -> i64>,
    pub backend: Option<unsafe extern "C" fn(i64, *mut u64) -> u32>,
    pub submit_bgra: Option<
        unsafe extern "C" fn(i64, *const u8, usize, u32, u32, usize, SubmissionGuard) -> bool,
    >,
    pub submit_macos: Option<unsafe extern "C" fn(i64, *const c_void, SubmissionGuard) -> bool>,
    #[cfg(not(target_os = "windows"))]
    pub submit_dxgi: Option<
        unsafe extern "C" fn(i64, *const c_void, usize, u64, u32, u32, SubmissionGuard) -> bool,
    >,
    #[cfg(target_os = "windows")]
    pub submit_dxgi:
        Option<unsafe extern "C" fn(i64, u64, u32, u32, SubmissionGuard, DxgiLease) -> bool>,
    #[cfg(target_os = "windows")]
    pub resources: Option<unsafe extern "C" fn(i64) -> TextureResources>,
    #[cfg(target_os = "windows")]
    pub discard_dxgi: Option<unsafe extern "C" fn(i64, Option<DxgiLeasePredicate>)>,
}

#[cfg(target_os = "windows")]
/// Tests a queued DXGI lease while the native texture registry still owns it.
pub type DxgiLeasePredicate = unsafe extern "C" fn(*const c_void) -> bool;

/// Owned decoder output passed to the Windows texture registry.
#[cfg(target_os = "windows")]
#[repr(C)]
pub struct DxgiLease {
    context: *const c_void,
    open: unsafe extern "C" fn(*const c_void, *mut c_void) -> *mut c_void,
    release: unsafe extern "C" fn(*const c_void, bool),
}

#[cfg(all(test, target_os = "windows"))]
impl DxgiLease {
    // SAFETY: the recipient must return the owned lease once.
    pub(crate) unsafe fn finish(self, reusable: bool) {
        unsafe { (self.release)(self.context, reusable) };
    }
}

/// Windows texture ownership and raster activity for one registration.
#[cfg(target_os = "windows")]
#[repr(C)]
#[derive(Clone, Copy, Default)]
pub struct TextureResources {
    pub frames: usize,
    pub consumed: u64,
    pub shared_surfaces_created: u64,
}

/// A synchronous freshness check that the plugin calls when publishing a frame.
#[repr(C)]
#[derive(Clone, Copy)]
pub struct SubmissionGuard {
    is_current: unsafe extern "C" fn(*const c_void) -> bool,
    context: *const c_void,
}

impl SubmissionGuard {
    fn with<F: Fn() -> bool, T>(current: &F, submit: impl FnOnce(Self) -> T) -> T {
        unsafe extern "C" fn is_current<F: Fn() -> bool>(context: *const c_void) -> bool {
            // SAFETY: the synchronous callback runs while the closure is borrowed.
            unsafe { (*context.cast::<F>())() }
        }
        submit(Self {
            is_current: is_current::<F>,
            context: std::ptr::from_ref(current).cast(),
        })
    }
}

static SURFACES: Mutex<Option<TextureSurfaceCallbacks>> = Mutex::new(None);
pub(crate) const SURFACE_ABI_VERSION: u32 = if cfg!(target_os = "windows") { 4 } else { 1 };

fn surface_callbacks() -> Option<TextureSurfaceCallbacks> {
    *SURFACES.lock().expect("surface callbacks poisoned")
}

/// Installs optional native callbacks after the base texture ABI initializes.
///
/// # Safety
/// `table` must be readable and its callbacks must remain valid until shutdown.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn kd_flutter_set_texture_surface_callbacks(
    table: *const TextureSurfaceCallbacks,
) -> bool {
    if table.is_null() {
        return false;
    }
    // SAFETY: both ABI versions start with the version and size fields. Check
    // those before reading the full table, which is larger on Windows.
    if unsafe {
        std::ptr::addr_of!((*table).abi_version).read() != SURFACE_ABI_VERSION
            || std::ptr::addr_of!((*table).struct_size).read()
                != size_of::<TextureSurfaceCallbacks>()
    } {
        return false;
    }
    // SAFETY: the caller lends an initialized table of the validated size.
    let table = unsafe { *table };
    if table.backend.is_none() {
        return false;
    }
    *SURFACES.lock().expect("surface callbacks poisoned") = Some(table);
    true
}

pub(crate) fn target(id: i64) -> DecodeTarget {
    surface_callbacks().map_or(DecodeTarget::Cpu, |callbacks| callbacks.target(id))
}

#[cfg(target_os = "windows")]
pub(crate) fn resources(id: i64) -> TextureResources {
    surface_callbacks()
        .and_then(|callbacks| callbacks.resources)
        // SAFETY: the callback looks up the registration by ID.
        .map_or_else(TextureResources::default, |read| unsafe { read(id) })
}

/// Discards queued native sources while preserving the last rasterized picture.
#[cfg(target_os = "windows")]
pub(crate) fn discard_dxgi(id: i64, retired_only: bool) {
    unsafe extern "C" fn retired(context: *const c_void) -> bool {
        // SAFETY: the texture registry holds the submitted lease during the call.
        unsafe { &*context.cast::<D3dDecodedSurface>() }.decoder_retired()
    }
    if let Some(discard) = surface_callbacks().and_then(|callbacks| callbacks.discard_dxgi) {
        let predicate = retired_only.then_some(retired as DxgiLeasePredicate);
        // SAFETY: the callback holds its registration and borrows the predicate.
        unsafe { discard(id, predicate) };
    }
}

impl TextureSurfaceCallbacks {
    fn target(&self, id: i64) -> DecodeTarget {
        let mut adapter = 0;
        // SAFETY: adapter storage lives for the callback invocation.
        let backend =
            unsafe { self.backend.expect("validated surface callback")(id, &mut adapter) };
        match backend {
            1 if self.submit_macos.is_some() => DecodeTarget::Macos,
            2 if self.submit_dxgi.is_some() => DecodeTarget::D3d11(adapter),
            _ => DecodeTarget::Cpu,
        }
    }
}

#[cfg(any(target_os = "macos", target_os = "windows"))]
pub(crate) fn submit_native(
    id: i64,
    frame: &NativeDecodedFrame,
    current: impl Fn() -> bool,
) -> Result<bool, String> {
    surface_callbacks()
        .ok_or("the native surface ABI is unavailable")?
        .submit_native(id, frame, current)
}

#[cfg(any(target_os = "macos", target_os = "windows"))]
impl TextureSurfaceCallbacks {
    fn submit_native(
        &self,
        id: i64,
        frame: &NativeDecodedFrame,
        current: impl Fn() -> bool,
    ) -> Result<bool, String> {
        if !current() {
            return Ok(false);
        }
        let submitted = match &frame.surface {
            #[cfg(target_os = "macos")]
            DecodedSurface::Macos(surface) => {
                if self.target(id) != DecodeTarget::Macos {
                    return Err("the texture registry is using CPU surfaces".into());
                }
                let submit = self
                    .submit_macos
                    .ok_or("the CVPixelBuffer callback is unavailable")?;
                SubmissionGuard::with(&current, |guard| {
                    // SAFETY: the frame owns the CVPixelBuffer for the synchronous call.
                    unsafe { submit(id, surface.as_ptr(), guard) }
                })
            }
            #[cfg(target_os = "windows")]
            DecodedSurface::D3d11(surface) => {
                let submit = self.submit_dxgi.ok_or("the DXGI callback is unavailable")?;
                let expected = self.target(id);
                if !matches!(expected, DecodeTarget::D3d11(_)) {
                    return Err("the texture registry is using CPU surfaces".into());
                }
                let shared = surface.shared_bgra().map_err(ToString::to_string)?;
                if expected != DecodeTarget::D3d11(shared.adapter()) {
                    return Err("decoder and Flutter use different DXGI adapters".into());
                }
                if !current() {
                    return Ok(false);
                }
                unsafe extern "C" fn open_dxgi(
                    context: *const c_void,
                    device: *mut c_void,
                ) -> *mut c_void {
                    // SAFETY: the caller holds the lease and the upload device.
                    let surface = unsafe { &*context.cast::<D3dDecodedSurface>() };
                    match unsafe { surface.open_shared_bgra(device) } {
                        Ok(texture) => texture,
                        Err(error) => {
                            tracing::warn!(%error, "could not import a decoder texture");
                            std::ptr::null_mut()
                        }
                    }
                }
                unsafe extern "C" fn release_dxgi(context: *const c_void, reusable: bool) {
                    // SAFETY: a submission transfers exactly one lease to the callback.
                    let surface =
                        unsafe { Box::from_raw(context.cast_mut().cast::<D3dDecodedSurface>()) };
                    if !reusable {
                        surface.retire();
                    }
                }
                SubmissionGuard::with(&current, |guard| {
                    let lease = DxgiLease {
                        context: Box::into_raw(Box::new(surface.clone())).cast(),
                        open: open_dxgi,
                        release: release_dxgi,
                    };
                    // SAFETY: the lease owns the source texture until the plugin releases it.
                    unsafe {
                        submit(
                            id,
                            shared.adapter(),
                            frame.width,
                            frame.height,
                            guard,
                            lease,
                        )
                    }
                })
            }
        };
        if submitted || !current() {
            Ok(submitted)
        } else {
            Err("the texture registry rejected the native frame".into())
        }
    }
}

#[cfg(all(target_os = "macos", not(test)))]
type PlatformCall = Box<dyn FnOnce() + Send>;

#[cfg(all(target_os = "macos", not(test)))]
static PLATFORM_CALLS: Mutex<Option<Vec<PlatformCall>>> = Mutex::new(None);

#[cfg(all(target_os = "macos", not(test)))]
fn call_on_platform(work: impl FnOnce() + Send + 'static) {
    if let Some(queue) = &mut *PLATFORM_CALLS
        .lock()
        .expect("texture platform queue poisoned")
    {
        queue.push(Box::new(work));
    }
}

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

pub(crate) async fn register() -> Result<i64, BridgeError> {
    register_texture(false).await
}

pub(crate) async fn register_video() -> Result<i64, BridgeError> {
    register_texture(true).await
}

async fn register_texture(video: bool) -> Result<i64, BridgeError> {
    #[cfg(all(target_os = "macos", not(test)))]
    {
        let (done, registered) = tokio::sync::oneshot::channel();
        call_on_platform(move || {
            if !done.is_closed() {
                let _ = done.send(register_on_platform(video).map(PendingTexture));
            }
        });
        let texture = registered.await.map_err(|_| {
            BridgeError::new("network", "The platform texture registry did not respond")
        })??;
        let id = texture.0;
        // Once accepted, the viewer owns this registration and releases it on close.
        std::mem::forget(texture);
        Ok(id)
    }
    #[cfg(any(not(target_os = "macos"), test))]
    register_on_platform(video)
}

#[cfg(all(target_os = "macos", not(test)))]
struct PendingTexture(i64);

#[cfg(all(target_os = "macos", not(test)))]
impl Drop for PendingTexture {
    fn drop(&mut self) {
        unregister(self.0);
    }
}

fn register_on_platform(video: bool) -> Result<i64, BridgeError> {
    let base = callbacks()?.register_texture.expect("validated callback");
    let callback = if video {
        surface_callbacks()
            .and_then(|table| table.register_video)
            .unwrap_or(base)
    } else {
        base
    };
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

pub(crate) fn submit_current(
    id: i64,
    pixels: &[u8],
    width: u32,
    height: u32,
    current: impl Fn() -> bool,
) -> bool {
    if !current() {
        return false;
    }
    if let Some(submit) = surface_callbacks().and_then(|table| table.submit_bgra) {
        return SubmissionGuard::with(&current, |guard| {
            // SAFETY: pixels and the guard closure live through the synchronous copy.
            unsafe {
                submit(
                    id,
                    pixels.as_ptr(),
                    pixels.len(),
                    width,
                    height,
                    width as usize * 4,
                    guard,
                )
            }
        });
    }
    submit(id, pixels, width, height)
}

pub(crate) fn unregister(id: i64) {
    #[cfg(all(target_os = "macos", not(test)))]
    call_on_platform(move || unregister_on_platform(id));
    #[cfg(any(not(target_os = "macos"), test))]
    unregister_on_platform(id);
}

fn unregister_on_platform(id: i64) {
    if let Ok(callbacks) = callbacks() {
        // SAFETY: platform-thread actor owns the registration and calls once.
        unsafe { callbacks.unregister_texture.expect("validated callback")(id) };
    }
}

/// Installs one engine's texture callbacks and starts its session executor.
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
    #[cfg(all(target_os = "macos", not(test)))]
    PLATFORM_CALLS
        .lock()
        .expect("texture platform queue poisoned")
        .get_or_insert_with(Vec::new);
    true
}

/// Runs queued texture callbacks and gives any platform-thread SDK tasks a turn.
#[unsafe(no_mangle)]
pub extern "C" fn kd_flutter_poll() {
    #[cfg(all(target_os = "macos", not(test)))]
    {
        let pending = PLATFORM_CALLS
            .lock()
            .expect("texture platform queue poisoned")
            .as_mut()
            .map(std::mem::take);
        for work in pending.into_iter().flatten() {
            work();
        }
    }
    crate::runtime::poll();
}

/// Stops the SDK executor and detaches the engine's texture callbacks.
#[unsafe(no_mangle)]
pub extern "C" fn kd_flutter_shutdown() {
    crate::runtime::shutdown();
    *SURFACES.lock().expect("surface callbacks poisoned") = None;
    #[cfg(all(target_os = "macos", not(test)))]
    PLATFORM_CALLS
        .lock()
        .expect("texture platform queue poisoned")
        .take();
    *CALLBACKS
        .get_or_init(|| Mutex::new(None))
        .lock()
        .expect("texture callbacks poisoned") = None;
}

#[cfg(all(test, target_os = "macos"))]
mod tests {
    use std::sync::atomic::{AtomicPtr, Ordering};

    use super::*;
    use kd_sdk::unstable_internal::internal::kd_codec::{
        CodecInfo, CodecKind, DecoderOutput, EncodedPacket, available_decoders,
        create_presentation_decoder,
    };

    static LAST_BUFFER: AtomicPtr<c_void> = AtomicPtr::new(std::ptr::null_mut());

    unsafe extern "C" fn backend(_: i64, _: *mut u64) -> u32 {
        1
    }

    unsafe extern "C" fn cpu_backend(_: i64, _: *mut u64) -> u32 {
        0
    }

    unsafe extern "C" fn submit(id: i64, buffer: *const c_void, guard: SubmissionGuard) -> bool {
        if !unsafe { (guard.is_current)(guard.context) } {
            return false;
        }
        LAST_BUFFER.store(buffer.cast_mut(), Ordering::Relaxed);
        id == 1
    }

    #[test]
    fn macos_texture_callback_receives_the_original_buffer_and_can_request_cpu() {
        let info = CodecInfo {
            kind: CodecKind::H264,
            hardware: true,
        };
        if !available_decoders().contains(&info) {
            eprintln!("VideoToolbox hardware decoding unavailable");
            return;
        }
        let fixture = include_bytes!("../../kd-codec/tests/fixtures/screen-h264.bin");
        let len = u32::from_le_bytes(fixture[9..13].try_into().unwrap()) as usize;
        let packet = EncodedPacket {
            data: fixture[13..13 + len].to_vec(),
            pts: i64::from_le_bytes(fixture[1..9].try_into().unwrap()),
            keyframe: fixture[0] != 0,
        };
        let mut decoder = create_presentation_decoder(info, DecodeTarget::Macos).unwrap();
        let DecoderOutput::Native(frame) =
            decoder.decode_for_presentation(&packet).unwrap().unwrap()
        else {
            panic!("expected native macOS output");
        };
        let DecodedSurface::Macos(surface) = &frame.surface;
        let table = TextureSurfaceCallbacks {
            abi_version: 1,
            struct_size: size_of::<TextureSurfaceCallbacks>(),
            register_video: None,
            backend: Some(backend),
            submit_bgra: None,
            submit_macos: Some(submit),
            submit_dxgi: None,
        };
        assert_eq!(table.target(1), DecodeTarget::Macos);
        assert!(!table.submit_native(1, &frame, || false).unwrap());
        assert!(LAST_BUFFER.load(Ordering::Relaxed).is_null());
        assert!(table.submit_native(1, &frame, || true).unwrap());
        assert_eq!(
            LAST_BUFFER.load(Ordering::Relaxed).cast_const(),
            surface.as_ptr()
        );
        assert!(table.submit_native(2, &frame, || true).is_err());
        let pixel_table = TextureSurfaceCallbacks {
            backend: Some(cpu_backend),
            ..table
        };
        assert_eq!(
            pixel_table.submit_native(1, &frame, || true).unwrap_err(),
            "the texture registry is using CPU surfaces",
        );
        assert_eq!(
            frame.read_bgra().unwrap().len(),
            frame.width as usize * frame.height as usize * 4
        );
    }
}
