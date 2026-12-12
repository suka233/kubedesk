use super::{PixelLock, dictionary};
use crate::{DecodedFrame, Error, PixelFormat, Plane, RawFrame, Result, to_i420};
use objc2_core_foundation::{CFBoolean, CFDictionary, CFNumber, CFRetained, CFString, CFType};
use objc2_core_video::*;
use std::{ffi::c_void, ptr::NonNull, slice, sync::Mutex};

pub(super) fn pixel_attributes() -> CFRetained<CFDictionary<CFString, CFType>> {
    let format = CFNumber::new_i64(i64::from(kCVPixelFormatType_32BGRA));
    let surface = dictionary(&[]);
    // SAFETY: these constants are exported by Core Video.
    unsafe {
        dictionary(&[
            (kCVPixelBufferPixelFormatTypeKey, format.as_ref()),
            (kCVPixelBufferIOSurfacePropertiesKey, surface.as_ref()),
            (
                kCVPixelBufferMetalCompatibilityKey,
                CFBoolean::new(true).as_ref(),
            ),
        ])
    }
}

/// A retained, read-only VideoToolbox BGRA output buffer.
pub struct MacDecodedSurface {
    buffer: CFRetained<CVPixelBuffer>,
    readback: Mutex<()>,
}

// SAFETY: Core Video retain/release may cross threads. The decoder pool cannot
// recycle a retained buffer. CPU locks are serialized and all consumers read it.
unsafe impl Send for MacDecodedSurface {}
unsafe impl Sync for MacDecodedSurface {}

impl MacDecodedSurface {
    pub(super) fn retain(buffer: &CVPixelBuffer) -> Self {
        Self {
            // SAFETY: VideoToolbox's callback lends a live Core Video object.
            buffer: unsafe { CFRetained::retain(NonNull::from(buffer)) },
            readback: Mutex::new(()),
        }
    }

    /// Borrow the CVPixelBufferRef for the lifetime of this lease.
    pub fn as_ptr(&self) -> *const c_void {
        CFRetained::as_ptr(&self.buffer).as_ptr().cast()
    }

    fn with_bgra<T>(&self, pts: i64, read: impl FnOnce(RawFrame<'_>) -> Result<T>) -> Result<T> {
        let _read = self
            .readback
            .lock()
            .expect("pixel buffer readback poisoned");
        let buffer = &self.buffer;
        let _lock = PixelLock::new(buffer, true)?;
        let width = CVPixelBufferGetWidth(buffer) as u32;
        let height = CVPixelBufferGetHeight(buffer) as u32;
        let row_bytes = width as usize * 4;
        let stride = CVPixelBufferGetBytesPerRow(buffer);
        let base = CVPixelBufferGetBaseAddress(buffer).cast::<u8>();
        let length = (height as usize - 1)
            .checked_mul(stride)
            .and_then(|bytes| bytes.checked_add(row_bytes))
            .filter(|&bytes| bytes <= CVPixelBufferGetDataSize(buffer))
            .ok_or(Error::InvalidFrame("invalid decoded BGRA length"))?;
        if base.is_null() || stride < row_bytes {
            return Err(Error::InvalidFrame("invalid decoded BGRA stride"));
        }
        // SAFETY: Core Video reports this contiguous range and it is locked above.
        let plane = Plane {
            data: unsafe { slice::from_raw_parts(base, length) },
            stride,
        };
        read(RawFrame {
            width,
            height,
            pts,
            format: PixelFormat::Bgra,
            planes: [plane, Plane::default(), Plane::default()],
        })
    }

    pub(crate) fn read_i420(&self, pts: i64) -> Result<DecodedFrame> {
        self.with_bgra(pts, |frame| to_i420(&frame))
    }

    pub(crate) fn read_bgra(&self) -> Result<Vec<u8>> {
        self.with_bgra(0, |frame| {
            let row_bytes = frame.width as usize * 4;
            let mut pixels = Vec::with_capacity(row_bytes * frame.height as usize);
            for row in frame.planes[0].data.chunks(frame.planes[0].stride) {
                pixels.extend_from_slice(&row[..row_bytes]);
            }
            Ok(pixels)
        })
    }
}
