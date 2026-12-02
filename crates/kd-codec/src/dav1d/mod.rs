//! Opaque bridge compiled against the installed dav1d headers.

use std::{ffi::c_void, ptr::NonNull, slice};

use crate::{DecodedFrame, EncodedPacket, Error, Result, VideoDecoder};

#[repr(C)]
struct Image {
    width: u32,
    height: u32,
    planes: [*const u8; 3],
    strides: [isize; 3],
    pts: i64,
}

unsafe extern "C" {
    #[cfg(all(feature = "platform", target_os = "macos"))]
    fn kd_dav1d_sequence(
        bytes: *const u8,
        len: usize,
        dimensions: *mut u32,
        config: *mut u8,
    ) -> i32;
    fn kd_dav1d_new(threads: u32, status: *mut i32) -> *mut c_void;
    fn kd_dav1d_free(handle: *mut c_void);
    fn kd_dav1d_decode(
        handle: *mut c_void,
        bytes: *const u8,
        len: usize,
        pts: i64,
        image: *mut Image,
    ) -> i32;
}

#[cfg(all(feature = "platform", target_os = "macos"))]
pub(crate) fn sequence(bytes: &[u8]) -> Result<(u32, u32, Vec<u8>)> {
    let mut dimensions = [0; 2];
    let mut config = vec![0; 4];
    // SAFETY: all buffers are live and writable, and dav1d validates the header.
    let status = unsafe {
        kd_dav1d_sequence(
            bytes.as_ptr(),
            bytes.len(),
            dimensions.as_mut_ptr(),
            config.as_mut_ptr(),
        )
    };
    if status < 0 {
        return Err(error(status));
    }
    crate::frame::validate_dimensions(dimensions[0], dimensions[1])?;
    let obu = crate::native::av1_sequence(bytes)?
        .ok_or(Error::InvalidPacket("AV1 sequence header required"))?;
    config.extend_from_slice(obu);
    Ok((dimensions[0], dimensions[1], config))
}

pub(crate) struct Decoder(NonNull<c_void>);

// SAFETY: the decoder owns all its state. Calls require exclusive access and
// dav1d's worker threads never borrow Rust data across a call.
unsafe impl Send for Decoder {}

fn error(status: i32) -> Error {
    Error::Codec {
        operation: "dav1d",
        message: format!(
            "native status {status} (8-bit I420, one display frame per packet required)"
        ),
    }
}

impl Decoder {
    pub(crate) fn new() -> Result<Self> {
        let mut status = 0;
        // SAFETY: status is writable; the bridge bounds the native settings.
        NonNull::new(unsafe { kd_dav1d_new(crate::default_threads(), &mut status) })
            .map(Self)
            .ok_or_else(|| error(status))
    }
}

impl VideoDecoder for Decoder {
    fn decode(&mut self, packet: &EncodedPacket) -> Result<Option<DecodedFrame>> {
        if packet.data.is_empty() {
            return Err(Error::InvalidPacket("empty compressed data"));
        }
        let mut image = Image {
            width: 0,
            height: 0,
            planes: [std::ptr::null(); 3],
            strides: [0; 3],
            pts: 0,
        };
        // SAFETY: the bridge copies the live input before submitting it, owns
        // the decoder, and writes the initialized output structure.
        let status = unsafe {
            kd_dav1d_decode(
                self.0.as_ptr(),
                packet.data.as_ptr(),
                packet.data.len(),
                packet.pts,
                &mut image,
            )
        };
        match status {
            0 => return Ok(None),
            1 => {}
            _ => return Err(error(status)),
        }
        let mut output = DecodedFrame::new(image.width, image.height, image.pts)?;
        for index in 0..3 {
            let width = output.strides[index];
            if image.planes[index].is_null() || image.strides[index] < width as isize {
                return Err(Error::InvalidFrame("dav1d returned an invalid plane"));
            }
            for (row, target) in output.planes[index].chunks_exact_mut(width).enumerate() {
                // SAFETY: dav1d owns this validated 8-bit I420 plane until the
                // next decode or drop; row widths and positive strides match it.
                target.copy_from_slice(unsafe {
                    slice::from_raw_parts(
                        image.planes[index].offset(row as isize * image.strides[index]),
                        width,
                    )
                });
            }
        }
        Ok(Some(output))
    }
}

impl Drop for Decoder {
    fn drop(&mut self) {
        // SAFETY: the unique handle was returned by new and is freed once.
        unsafe { kd_dav1d_free(self.0.as_ptr()) };
    }
}

#[cfg(all(test, feature = "platform", target_os = "macos"))]
mod tests {
    #[test]
    fn av1_configuration_from_validated_sequence() {
        let fixture = include_bytes!("../../tests/fixtures/screen-av1.ivf");
        let length = u32::from_le_bytes(fixture[32..36].try_into().expect("IVF length")) as usize;
        let (width, height, config) =
            super::sequence(&fixture[44..44 + length]).expect("AV1 header");
        assert_eq!((width, height), (64, 64));
        assert_eq!(&config[..4], &[0x81, 0, 0x0c, 0]);
        assert!(
            crate::native::av1_sequence(&config[4..])
                .expect("config OBUs")
                .is_some()
        );
    }
}
