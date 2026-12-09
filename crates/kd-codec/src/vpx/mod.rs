//! The native boundary uses opaque handles; libvpx layouts stay in C headers.

use std::{
    ffi::{c_char, c_void},
    ptr::{NonNull, null},
    slice,
};

use crate::{CodecKind, DecodedFrame, EncodedPacket, Error, Result, VideoDecoder};
#[cfg(not(target_os = "ios"))]
use crate::{EncoderConfig, PixelFormat, RawFrame, VideoEncoder, to_i420};

#[cfg(not(target_os = "ios"))]
#[repr(C)]
struct Config {
    width: u32,
    height: u32,
    framerate: u32,
    bitrate_kbps: u32,
    keyframe_interval: u32,
    min_quantizer: u32,
    max_quantizer: u32,
    threads: u32,
    cpu_used: i32,
}

#[cfg(not(target_os = "ios"))]
#[repr(C)]
struct Packet {
    data: *const u8,
    len: usize,
    pts: i64,
    keyframe: i32,
}

#[repr(C)]
struct Image {
    width: u32,
    height: u32,
    planes: [*const u8; 3],
    strides: [i32; 3],
}

#[cfg(not(target_os = "ios"))]
unsafe extern "C" {
    fn kd_vpx_encoder_new(
        kind: i32,
        config: *const Config,
        error: *mut c_char,
        error_len: usize,
    ) -> *mut c_void;
    fn kd_vpx_encoder_free(encoder: *mut c_void);
    fn kd_vpx_encoder_encode(
        encoder: *mut c_void,
        planes: *const *const u8,
        strides: *const i32,
        pts: i64,
        keyframe: i32,
        error: *mut c_char,
        error_len: usize,
    ) -> i32;
    fn kd_vpx_encoder_packet(
        encoder: *mut c_void,
        iter: *mut *const c_void,
        packet: *mut Packet,
    ) -> i32;
    fn kd_vpx_encoder_reconfigure(
        encoder: *mut c_void,
        bitrate: u32,
        framerate: u32,
        error: *mut c_char,
        error_len: usize,
    ) -> i32;
}

unsafe extern "C" {
    fn kd_vpx_decoder_new(
        kind: i32,
        threads: u32,
        error: *mut c_char,
        error_len: usize,
    ) -> *mut c_void;
    fn kd_vpx_decoder_free(decoder: *mut c_void);
    fn kd_vpx_decoder_decode(
        decoder: *mut c_void,
        data: *const u8,
        len: u32,
        image: *mut Image,
        error: *mut c_char,
        error_len: usize,
    ) -> i32;
}

fn kind_id(kind: CodecKind) -> i32 {
    match kind {
        CodecKind::Vp8 => 8,
        CodecKind::Vp9 => 9,
        _ => unreachable!("factory only passes supported codecs"),
    }
}

fn codec_error(operation: &'static str, buffer: &[u8]) -> Error {
    let end = buffer
        .iter()
        .position(|&value| value == 0)
        .unwrap_or(buffer.len());
    Error::Codec {
        operation,
        message: String::from_utf8_lossy(&buffer[..end]).into_owned(),
    }
}

#[cfg(not(target_os = "ios"))]
pub(crate) struct Encoder {
    handle: NonNull<c_void>,
    config: EncoderConfig,
    keyframe_requested: bool,
    first_pts: Option<i64>,
    last_pts: Option<i64>,
}

// SAFETY: the handle owns its native state and worker threads. Access requires
// &mut self; moving it between threads never introduces concurrent calls.
#[cfg(not(target_os = "ios"))]
unsafe impl Send for Encoder {}

#[cfg(not(target_os = "ios"))]
impl Encoder {
    pub(crate) fn new(kind: CodecKind, config: EncoderConfig) -> Result<Self> {
        let native = Config {
            width: config.width,
            height: config.height,
            framerate: config.framerate,
            bitrate_kbps: config.bitrate_kbps,
            keyframe_interval: config.keyframe_interval,
            min_quantizer: u32::from(config.min_quantizer),
            max_quantizer: u32::from(if config.text_content {
                40.max(config.min_quantizer)
            } else {
                63
            }),
            threads: config.threads,
            cpu_used: i32::from(config.cpu_used),
        };
        let mut error = [0u8; 512];
        // SAFETY: native matches bridge.h, all fields have been validated, and
        // both pointers remain live for the duration of this synchronous call.
        let handle = unsafe {
            kd_vpx_encoder_new(
                kind_id(kind),
                &native,
                error.as_mut_ptr().cast(),
                error.len(),
            )
        };
        Ok(Self {
            handle: NonNull::new(handle).ok_or_else(|| codec_error("create encoder", &error))?,
            config,
            keyframe_requested: false,
            first_pts: None,
            last_pts: None,
        })
    }

    fn reconfigure(&mut self, updated: EncoderConfig) -> Result<()> {
        updated.validate()?;
        let mut error = [0u8; 512];
        // SAFETY: this is an exclusively owned, live encoder and writable error buffer.
        let status = unsafe {
            kd_vpx_encoder_reconfigure(
                self.handle.as_ptr(),
                updated.bitrate_kbps,
                updated.framerate,
                error.as_mut_ptr().cast(),
                error.len(),
            )
        };
        if status != 0 {
            return Err(codec_error("reconfigure encoder", &error));
        }
        self.config = updated;
        Ok(())
    }
}

#[cfg(not(target_os = "ios"))]
impl VideoEncoder for Encoder {
    fn encode(&mut self, frame: &RawFrame<'_>, force_keyframe: bool) -> Result<Vec<EncodedPacket>> {
        frame.validate()?;
        if frame.width != self.config.width || frame.height != self.config.height {
            return Err(Error::InvalidFrame(
                "dimensions differ from encoder configuration",
            ));
        }
        if self.last_pts.is_some_and(|last| frame.pts <= last) {
            return Err(Error::InvalidFrame("timestamps must strictly increase"));
        }
        let relative = frame.pts.checked_sub(self.first_pts.unwrap_or(frame.pts));
        // libvpx scales microseconds to its ten-million-tick internal clock.
        // Check the subtraction too, since a signed timestamp can start below zero.
        if relative.is_none_or(|value| value > i64::MAX / 10 - 1_000_000) {
            return Err(Error::InvalidFrame(
                "timestamp span exceeds the codec clock",
            ));
        }
        let converted;
        let raw = if frame.format == PixelFormat::I420 {
            *frame
        } else {
            converted = to_i420(frame)?;
            converted.as_raw()
        };
        let planes = raw.planes.map(|plane| plane.data.as_ptr());
        let strides = raw.planes.map(|plane| plane.stride as i32);
        let mut error = [0u8; 512];
        // SAFETY: validated planes have enough rows and positive i32 strides.
        // The bridge copies them into its aligned image before encoding; no
        // borrowed Rust pointers survive this call. The handle is exclusive.
        let status = unsafe {
            kd_vpx_encoder_encode(
                self.handle.as_ptr(),
                planes.as_ptr(),
                strides.as_ptr(),
                raw.pts,
                i32::from(force_keyframe || self.keyframe_requested),
                error.as_mut_ptr().cast(),
                error.len(),
            )
        };
        if status != 0 {
            return Err(codec_error("encode", &error));
        }
        self.keyframe_requested = false;
        self.first_pts.get_or_insert(frame.pts);
        self.last_pts = Some(frame.pts);

        let mut packets = Vec::new();
        let mut iter = null();
        let mut packet = Packet {
            data: null(),
            len: 0,
            pts: 0,
            keyframe: 0,
        };
        // SAFETY: iter and packet are initialized writable storage. The iterator
        // belongs to this encoder and is exhausted before the next encode call.
        while unsafe { kd_vpx_encoder_packet(self.handle.as_ptr(), &mut iter, &mut packet) } != 0 {
            // SAFETY: the bridge returns a libvpx packet whose data is live
            // until the next encode or destroy. Copy before either can occur.
            let data = unsafe { slice::from_raw_parts(packet.data, packet.len) }.to_vec();
            packets.push(EncodedPacket {
                data,
                keyframe: packet.keyframe != 0,
                pts: packet.pts,
            });
        }
        Ok(packets)
    }

    fn set_bitrate(&mut self, bitrate_kbps: u32) -> Result<()> {
        self.reconfigure(EncoderConfig {
            bitrate_kbps,
            ..self.config.clone()
        })
    }

    fn set_framerate(&mut self, framerate: u32) -> Result<()> {
        self.reconfigure(EncoderConfig {
            framerate,
            ..self.config.clone()
        })
    }

    fn request_keyframe(&mut self) {
        self.keyframe_requested = true;
    }
}

#[cfg(not(target_os = "ios"))]
impl Drop for Encoder {
    fn drop(&mut self) {
        // SAFETY: this unique handle came from encoder_new and is freed once.
        unsafe { kd_vpx_encoder_free(self.handle.as_ptr()) };
    }
}

pub(crate) struct Decoder {
    handle: NonNull<c_void>,
}

// SAFETY: the decoder owns its native state; all calls require exclusive access.
unsafe impl Send for Decoder {}

impl Decoder {
    pub(crate) fn new(kind: CodecKind, threads: u32) -> Result<Self> {
        let mut error = [0u8; 512];
        // SAFETY: factory passes a supported kind and bounded thread count;
        // the error buffer remains writable throughout this synchronous call.
        let handle = unsafe {
            kd_vpx_decoder_new(
                kind_id(kind),
                threads,
                error.as_mut_ptr().cast(),
                error.len(),
            )
        };
        Ok(Self {
            handle: NonNull::new(handle).ok_or_else(|| codec_error("create decoder", &error))?,
        })
    }
}

impl VideoDecoder for Decoder {
    fn decode(&mut self, packet: &EncodedPacket) -> Result<Option<DecodedFrame>> {
        if packet.data.is_empty() {
            return Err(Error::InvalidPacket("empty compressed data"));
        }
        let len = u32::try_from(packet.data.len())
            .map_err(|_| Error::InvalidPacket("packet exceeds u32 length"))?;
        let mut error = [0u8; 512];
        let mut image = Image {
            width: 0,
            height: 0,
            planes: [null(); 3],
            strides: [0; 3],
        };
        // SAFETY: the compressed slice is live for the call, len is checked,
        // and both output buffers are writable. libvpx validates the bitstream.
        let status = unsafe {
            kd_vpx_decoder_decode(
                self.handle.as_ptr(),
                packet.data.as_ptr(),
                len,
                &mut image,
                error.as_mut_ptr().cast(),
                error.len(),
            )
        };
        match status {
            0 => return Ok(None),
            1 => {}
            _ => return Err(codec_error("decode", &error)),
        }
        let mut output = DecodedFrame::new(image.width, image.height, packet.pts)?;
        for index in 0..3 {
            let row_bytes = output.strides[index];
            let rows = output.planes[index].len() / row_bytes;
            if image.planes[index].is_null() || image.strides[index] < row_bytes as i32 {
                return Err(Error::InvalidFrame("decoder returned an invalid plane"));
            }
            for row in 0..rows {
                // SAFETY: the native decoder owns each I420 plane with the
                // reported dimensions and positive stride. It stays alive and
                // untouched until every displayed row has been copied.
                let source = unsafe {
                    slice::from_raw_parts(
                        image.planes[index].add(row * image.strides[index] as usize),
                        row_bytes,
                    )
                };
                output.planes[index][row * row_bytes..][..row_bytes].copy_from_slice(source);
            }
        }
        Ok(Some(output))
    }
}

impl Drop for Decoder {
    fn drop(&mut self) {
        // SAFETY: this unique handle came from decoder_new and is freed once.
        unsafe { kd_vpx_decoder_free(self.handle.as_ptr()) };
    }
}
