use std::{
    ffi::c_void,
    ptr::NonNull,
    sync::{Arc, Mutex},
};

use kd_sdk::unstable_internal::internal::{
    kd_codec::{CodecKind, EncodedPacket},
    kd_session::runtime::{SurfaceDecodeError, SurfaceDecoder, SurfaceDecoderFactory},
};

#[repr(C)]
#[derive(Clone, Copy)]
pub struct MobileDecoderCallbacks {
    abi_version: u32,
    struct_size: usize,
    open: Option<unsafe extern "C" fn(i64, u32, u32, u32) -> *mut c_void>,
    decode: Option<unsafe extern "C" fn(*mut c_void, *const u8, usize, i64, *mut i64) -> i32>,
    close: Option<unsafe extern "C" fn(*mut c_void)>,
}

static CALLBACKS: Mutex<Option<MobileDecoderCallbacks>> = Mutex::new(None);

/// Installs the mobile platform texture decoder.
///
/// # Safety
/// The table must be readable and its functions must remain loaded for the process.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn kd_flutter_set_mobile_decoder_callbacks(
    table: *const MobileDecoderCallbacks,
) -> bool {
    // SAFETY: callers lend at least the version and size, and a matching table
    // has the full layout.
    if table.is_null()
        || unsafe {
            std::ptr::addr_of!((*table).abi_version).read() != 1
                || std::ptr::addr_of!((*table).struct_size).read()
                    != size_of::<MobileDecoderCallbacks>()
        }
    {
        return false;
    }
    // SAFETY: version and size were validated.
    let table = unsafe { *table };
    if table.open.is_none() || table.decode.is_none() || table.close.is_none() {
        return false;
    }
    *CALLBACKS.lock().expect("mobile decoder callbacks poisoned") = Some(table);
    true
}

pub(crate) fn decoder_factory(id: i64) -> Option<SurfaceDecoderFactory> {
    let table = (*CALLBACKS.lock().expect("mobile decoder callbacks poisoned"))?;
    Some(Arc::new(move |codec, (width, height)| {
        let format = match codec {
            CodecKind::H264 => 1,
            CodecKind::Vp9 if cfg!(target_os = "android") => 3,
            CodecKind::Vp8 if cfg!(target_os = "android") => 4,
            _ => return None,
        };
        // SAFETY: registration validates the callback and the plugin checks the texture ID.
        let handle = NonNull::new(unsafe { table.open.unwrap()(id, format, width, height) })?;
        Some(Box::new(Decoder { table, handle }))
    }))
}

struct Decoder {
    table: MobileDecoderCallbacks,
    handle: NonNull<c_void>,
}

// SAFETY: the opaque handle is owned by a single codec worker and calls are exclusive.
unsafe impl Send for Decoder {}

impl Decoder {
    fn output(
        &mut self,
        packet: Option<&EncodedPacket>,
    ) -> Result<Option<i64>, SurfaceDecodeError> {
        let (bytes, length, pts) = packet.map_or((std::ptr::null(), 0, 0), |packet| {
            (packet.data.as_ptr(), packet.data.len(), packet.pts)
        });
        let mut presented_pts = 0;
        // SAFETY: the access unit and output storage remain live through the call.
        match unsafe {
            self.table.decode.unwrap()(self.handle.as_ptr(), bytes, length, pts, &mut presented_pts)
        } {
            0 => Ok(None),
            1 => Ok(Some(presented_pts)),
            -2 => Err(SurfaceDecodeError::Backlog),
            _ => Err(SurfaceDecodeError::Failed),
        }
    }
}

impl SurfaceDecoder for Decoder {
    fn decode(&mut self, packet: &EncodedPacket) -> Result<Option<i64>, SurfaceDecodeError> {
        self.output(Some(packet))
    }

    fn poll(&mut self) -> Result<Option<i64>, SurfaceDecodeError> {
        self.output(None)
    }
}

impl Drop for Decoder {
    fn drop(&mut self) {
        // SAFETY: no callbacks can run concurrently with the sole owner's destructor.
        unsafe { self.table.close.unwrap()(self.handle.as_ptr()) };
    }
}
