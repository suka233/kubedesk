use crate::{CodecInfo, CodecKind, DecodedFrame, EncodedPacket, Error, Result, VideoDecoder};
use std::{
    collections::VecDeque,
    ffi::{CStr, c_char, c_void},
    ptr::{NonNull, null},
    slice,
};
mod encoder;
pub(crate) use encoder::Encoder;

pub(crate) fn encoders() -> Vec<CodecInfo> {
    let config = crate::EncoderConfig {
        width: 320,
        height: 180,
        ..Default::default()
    };
    if Encoder::new(config).is_ok() {
        // Selection by MIME does not prove hardware acceleration; this can be a
        // system software codec on an emulator. No implementation is bundled.
        vec![CodecInfo {
            kind: CodecKind::H264,
            hardware: false,
        }]
    } else {
        Vec::new()
    }
}

type FrameCallback = unsafe extern "C" fn(
    *mut c_void,
    u32,
    u32,
    i64,
    *const u8,
    usize,
    *const u8,
    usize,
    *const u8,
    usize,
    usize,
);
unsafe extern "C" {
    fn kd_android_decoder_new(mime: *const c_char, name: *const c_char) -> *mut c_void;
    fn kd_android_decoder_free(decoder: *mut c_void);
    fn kd_android_decoder_queue(
        decoder: *mut c_void,
        data: *const u8,
        length: usize,
        pts: i64,
    ) -> i32;
    fn kd_android_decoder_drain(
        decoder: *mut c_void,
        wait_us: i64,
        context: *mut c_void,
        callback: FrameCallback,
    ) -> i32;
}

const MAX_INPUT_BYTES: usize = 16 * 1024 * 1024;

pub(crate) fn decoders() -> Vec<CodecInfo> {
    [CodecKind::H264, CodecKind::Vp9, CodecKind::Vp8]
        .into_iter()
        .filter(|&kind| Decoder::new(kind).is_ok())
        .map(|kind| CodecInfo {
            kind,
            // Selection by MIME can return a system software decoder.
            hardware: false,
        })
        .collect()
}
pub(crate) struct Decoder {
    handle: NonNull<c_void>,
    pending: VecDeque<EncodedPacket>,
    pending_bytes: usize,
}
// SAFETY: the MediaCodec instance is only accessed through exclusive &mut self.
unsafe impl Send for Decoder {}
impl Decoder {
    pub(crate) fn new(kind: CodecKind) -> Result<Self> {
        // Prefer the system's software VPx components to avoid another hardware
        // pipeline delay when VPx is selected as the realtime fallback.
        let (mime, software): (&CStr, &[&CStr]) = match kind {
            CodecKind::H264 => (c"video/avc", &[]),
            CodecKind::Vp9 => (
                c"video/x-vnd.on2.vp9",
                &[c"c2.android.vp9.decoder", c"OMX.google.vp9.decoder"],
            ),
            CodecKind::Vp8 => (
                c"video/x-vnd.on2.vp8",
                &[c"c2.android.vp8.decoder", c"OMX.google.vp8.decoder"],
            ),
            _ => return Err(Error::UnsupportedCodec(kind)),
        };
        let handle = software
            .iter()
            .map(|name| name.as_ptr())
            .chain(std::iter::once(null()))
            // SAFETY: MIME and any component name are static C strings.
            .find_map(|name| NonNull::new(unsafe { kd_android_decoder_new(mime.as_ptr(), name) }))
            .ok_or(Error::UnsupportedCodec(kind))?;
        Ok(Self {
            handle,
            pending: VecDeque::new(),
            pending_bytes: 0,
        })
    }

    fn queue(&self, packet: &EncodedPacket) -> Result<bool> {
        // SAFETY: the bridge copies the packet during the call.
        let status = unsafe {
            kd_android_decoder_queue(
                self.handle.as_ptr(),
                packet.data.as_ptr(),
                packet.data.len(),
                packet.pts,
            )
        };
        Ok(checked("MediaCodec input", status)? > 0)
    }

    fn queue_pending(&mut self) -> Result<()> {
        while let Some(packet) = self.pending.front() {
            if !self.queue(packet)? {
                break;
            }
            self.pending_bytes -= packet.data.len();
            self.pending.pop_front();
        }
        Ok(())
    }

    fn drain(&mut self, wait_us: i64) -> Result<Option<DecodedFrame>> {
        let mut output = None;
        // SAFETY: the output is live and uniquely borrowed through the synchronous callback.
        let status = unsafe {
            kd_android_decoder_drain(
                self.handle.as_ptr(),
                wait_us,
                (&mut output as *mut Option<DecodedFrame>).cast(),
                frame,
            )
        };
        checked("MediaCodec output", status)?;
        Ok(output)
    }
}

fn checked(operation: &'static str, status: i32) -> Result<i32> {
    if status < 0 {
        return Err(Error::Codec {
            operation,
            message: format!("status {status}"),
        });
    }
    Ok(status)
}

impl Drop for Decoder {
    fn drop(&mut self) {
        // SAFETY: this instance owns the decoder and no callback survives decode.
        unsafe {
            kd_android_decoder_free(self.handle.as_ptr());
        }
    }
}
unsafe extern "C" fn frame(
    context: *mut c_void,
    width: u32,
    height: u32,
    pts: i64,
    y: *const u8,
    ys: usize,
    u: *const u8,
    us: usize,
    v: *const u8,
    vs: usize,
    step: usize,
) {
    let mut planes = [Vec::new(), Vec::new(), Vec::new()];
    for (index, (data, stride)) in [(y, ys), (u, us), (v, vs)].into_iter().enumerate() {
        let (w, h, pixel) = if index == 0 {
            (width as usize, height as usize, 1)
        } else {
            (
                width.div_ceil(2) as usize,
                height.div_ceil(2) as usize,
                step,
            )
        };
        planes[index].reserve(w * h);
        for row in 0..h {
            // SAFETY: the C bridge validates plane extents and invokes synchronously.
            let bytes =
                unsafe { slice::from_raw_parts(data.add(row * stride), (w - 1) * pixel + 1) };
            if pixel == 1 {
                planes[index].extend_from_slice(bytes);
            } else {
                planes[index].extend(bytes.iter().step_by(pixel).copied());
            }
        }
    }
    // SAFETY: decode supplies a unique live Option<DecodedFrame> for this callback.
    unsafe {
        *context.cast::<Option<DecodedFrame>>() = Some(DecodedFrame {
            width,
            height,
            pts,
            planes,
            strides: [
                width as usize,
                width.div_ceil(2) as usize,
                width.div_ceil(2) as usize,
            ],
        });
    }
}
impl VideoDecoder for Decoder {
    fn decode(&mut self, packet: &EncodedPacket) -> Result<Option<DecodedFrame>> {
        if packet.data.is_empty() || packet.data.len() > MAX_INPUT_BYTES {
            return Err(Error::InvalidPacket("invalid MediaCodec input size"));
        }
        self.queue_pending()?;
        if !self.pending.is_empty() || !self.queue(packet)? {
            if self.pending_bytes + packet.data.len() > MAX_INPUT_BYTES {
                return Err(Error::Codec {
                    operation: "MediaCodec input",
                    message: "pending input exceeds the buffer budget".into(),
                });
            }
            self.pending_bytes += packet.data.len();
            self.pending.push_back(packet.clone());
        }
        self.drain(2_000)
    }

    fn buffers_frames(&self) -> bool {
        true
    }

    fn poll(&mut self) -> Result<Option<DecodedFrame>> {
        self.queue_pending()?;
        self.drain(0)
    }
}
