use std::{ffi::c_void, ptr::NonNull};

use crate::{
    CodecKind, EncodedPacket, EncoderConfig, Error, RawFrame, Result, VideoEncoder, to_i420,
};

type PacketCallback = unsafe extern "C" fn(*mut c_void, *const u8, usize, bool, i64);
unsafe extern "C" {
    fn kd_android_encoder_new(
        width: i32,
        height: i32,
        fps: i32,
        bitrate: i32,
        interval: i32,
    ) -> *mut c_void;
    fn kd_android_encoder_free(encoder: *mut c_void);
    fn kd_android_encoder_bitrate(encoder: *mut c_void, bitrate: i32) -> i32;
    fn kd_android_encoder_encode(
        encoder: *mut c_void,
        bytes: *const u8,
        length: usize,
        pts: i64,
        force: bool,
        context: *mut c_void,
        callback: PacketCallback,
    ) -> i32;
}

pub(crate) struct Encoder {
    native: NonNull<c_void>,
    config: EncoderConfig,
    last_pts: Option<i64>,
    requested: bool,
}
// SAFETY: every MediaCodec operation requires exclusive access to this instance.
unsafe impl Send for Encoder {}

impl Encoder {
    pub(crate) fn new(config: EncoderConfig) -> Result<Self> {
        config.validate()?;
        if !config.width.is_multiple_of(2) || !config.height.is_multiple_of(2) {
            return Err(Error::InvalidConfig("MediaCodec requires even dimensions"));
        }
        // SAFETY: all scalar ranges have been validated; ownership transfers here.
        let native = NonNull::new(unsafe {
            kd_android_encoder_new(
                config.width as i32,
                config.height as i32,
                config.framerate as i32,
                (config.bitrate_kbps * 1000) as i32,
                config
                    .keyframe_interval
                    .div_ceil(config.framerate)
                    .min(i32::MAX as u32) as i32,
            )
        })
        .ok_or(Error::UnsupportedCodec(CodecKind::H264))?;
        Ok(Self {
            native,
            config,
            last_pts: None,
            requested: true,
        })
    }
}
impl Drop for Encoder {
    fn drop(&mut self) {
        // SAFETY: no callback survives encode and this instance uniquely owns the codec.
        unsafe {
            kd_android_encoder_free(self.native.as_ptr());
        }
    }
}

unsafe extern "C" fn packet(
    context: *mut c_void,
    bytes: *const u8,
    length: usize,
    keyframe: bool,
    pts: i64,
) {
    // SAFETY: the bridge invokes synchronously with a valid packet and output vector.
    unsafe {
        (*context.cast::<Vec<EncodedPacket>>()).push(EncodedPacket {
            data: std::slice::from_raw_parts(bytes, length).to_vec(),
            keyframe,
            pts,
        });
    }
}

impl VideoEncoder for Encoder {
    fn encode(&mut self, frame: &RawFrame<'_>, force: bool) -> Result<Vec<EncodedPacket>> {
        if (frame.width, frame.height) != (self.config.width, self.config.height) {
            return Err(Error::InvalidFrame("encoder dimensions changed"));
        }
        if self.last_pts.is_some_and(|last| frame.pts <= last) || frame.pts < 0 {
            return Err(Error::InvalidFrame(
                "timestamps must increase and be nonnegative",
            ));
        }
        let converted = to_i420(frame)?;
        let bytes: Vec<_> = converted.planes.into_iter().flatten().collect();
        let mut packets = Vec::new();
        // SAFETY: input and output buffers live until the synchronous bridge returns.
        let status = unsafe {
            kd_android_encoder_encode(
                self.native.as_ptr(),
                bytes.as_ptr(),
                bytes.len(),
                frame.pts,
                force || self.requested,
                (&mut packets as *mut Vec<EncodedPacket>).cast(),
                packet,
            )
        };
        if status < 0 {
            return Err(Error::Codec {
                operation: "MediaCodec encode",
                message: format!("status {status}"),
            });
        }
        if status == 0 {
            self.last_pts = Some(frame.pts);
            self.requested = false;
        } else {
            self.requested |= force;
        }
        Ok(packets)
    }
    fn set_bitrate(&mut self, bitrate: u32) -> Result<()> {
        if bitrate == 0 || bitrate > i32::MAX as u32 / 1000 {
            return Err(Error::InvalidConfig("invalid bitrate"));
        }
        // SAFETY: the codec is exclusively borrowed and the bitrate fits i32.
        if unsafe { kd_android_encoder_bitrate(self.native.as_ptr(), (bitrate * 1000) as i32) } < 0
        {
            return Err(Error::Codec {
                operation: "MediaCodec bitrate",
                message: "parameter rejected".into(),
            });
        }
        self.config.bitrate_kbps = bitrate;
        Ok(())
    }
    fn set_framerate(&mut self, framerate: u32) -> Result<()> {
        if !(1..=1000).contains(&framerate) {
            return Err(Error::InvalidConfig("invalid framerate"));
        }
        // Capture timestamps determine the actual cadence; MediaCodec's configured
        // frame-rate is only a rate-control hint and is fixed for this session.
        self.config.framerate = framerate;
        Ok(())
    }
    fn request_keyframe(&mut self) {
        self.requested = true;
    }
}
