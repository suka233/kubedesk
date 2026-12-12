use std::{
    ffi::c_void,
    ptr::{self, NonNull},
    slice,
    sync::mpsc,
    time::{Duration, Instant},
};

use objc2_core_foundation::{
    CFArray, CFBoolean, CFData, CFDictionary, CFNumber, CFRetained, CFString, CFType,
};
use objc2_core_media::*;
use objc2_core_video::*;
use objc2_video_toolbox::*;

use crate::{
    CodecInfo, CodecKind, EncodeStageTiming, EncodedPacket, EncoderConfig, Error, PixelFormat,
    Plane, RawFrame, Result, VideoEncoder,
    native::{self, EncoderState},
};

use super::{PixelLock, codec_type, dictionary, missing, owned, status, timestamp};

fn compression_property(
    session: &VTCompressionSession,
    key: &CFString,
    value: &CFType,
) -> Result<()> {
    // SAFETY: compression sessions are valid VTSession objects and each caller
    // supplies the documented CF value type for the property.
    unsafe {
        status(
            "set encoder property",
            VTSessionSetProperty(
                &*(session as *const _ as *const VTSession),
                key,
                Some(value),
            ),
        )
    }
}

fn set_bitrate(session: &VTCompressionSession, bitrate: u32) -> Result<()> {
    let bits = CFNumber::new_i64(i64::from(bitrate) * 1000);
    let bytes = CFNumber::new_i64(i64::from(bitrate) * 1000 / 8);
    let seconds = CFNumber::new_i32(1);
    let limits = CFArray::from_objects(&[&*bytes, &*seconds]);
    // SAFETY: average rate is a CFNumber in bits/s and limits alternate bytes
    // and seconds, as required by VideoToolbox's rate-control properties.
    unsafe {
        compression_property(
            session,
            kVTCompressionPropertyKey_AverageBitRate,
            bits.as_ref(),
        )?;
        compression_property(
            session,
            kVTCompressionPropertyKey_DataRateLimits,
            limits.as_ref(),
        )
    }
}

const CALLBACK_TIMEOUT: Duration = Duration::from_secs(2);
type Completion = (usize, Result<Option<EncodedPacket>>);

struct EncodeOutput {
    kind: CodecKind,
    send: mpsc::Sender<Completion>,
}

pub(crate) struct Encoder {
    session: CFRetained<VTCompressionSession>,
    #[cfg_attr(target_os = "ios", allow(dead_code))]
    output: Box<EncodeOutput>,
    completed: mpsc::Receiver<Completion>,
    state: EncoderState,
    attempt: usize,
    #[cfg(target_os = "macos")]
    game_mode: bool,
    #[cfg(target_os = "macos")]
    low_latency: bool,
}

// SAFETY: The session has no thread affinity, submissions require &mut self,
// and the callback only accesses its stable context and the output channel.
unsafe impl Send for Encoder {}

impl Encoder {
    pub(crate) fn new(info: CodecInfo, config: EncoderConfig) -> Result<Self> {
        #[cfg(target_os = "macos")]
        if super::is_virtual_machine() {
            return Err(Error::UnsupportedCodec(info.kind));
        }
        if !info.hardware || codec_type(info.kind) == 0 {
            return Err(Error::UnsupportedCodec(info.kind));
        }
        Self::open(
            info.kind,
            config,
            None,
            #[cfg(target_os = "macos")]
            false,
        )
    }

    fn open(
        kind: CodecKind,
        config: EncoderConfig,
        low_latency: Option<&CFString>,
        #[cfg(target_os = "macos")] game_mode: bool,
    ) -> Result<Self> {
        let state = EncoderState::new(config)?;
        let (send, completed) = mpsc::channel();
        let mut output = Box::new(EncodeOutput { kind, send });
        let mut session = ptr::null_mut();
        let yes = CFBoolean::new(true);
        // SAFETY: Dictionary types match the specification and the callback's refcon
        // points into a stable Box that lives through session invalidation.
        unsafe {
            let hardware = (
                kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder,
                yes.as_ref(),
            );
            let specification = if let Some(key) = low_latency {
                dictionary(&[hardware, (key, yes.as_ref())])
            } else {
                dictionary(&[hardware])
            };
            status(
                "create hardware encoder",
                VTCompressionSession::create(
                    None,
                    state.config.width as i32,
                    state.config.height as i32,
                    codec_type(kind),
                    Some(specification.as_opaque()),
                    None,
                    None,
                    Some(encoded),
                    ptr::from_mut(output.as_mut()).cast(),
                    NonNull::from(&mut session),
                ),
            )?;
        }
        // SAFETY: Create returned a +1 compression session on success.
        let encoder = Self {
            session: unsafe { owned(session, "create encoder")? },
            output,
            completed,
            state,
            attempt: 0,
            #[cfg(target_os = "macos")]
            game_mode,
            #[cfg(target_os = "macos")]
            low_latency: low_latency.is_some(),
        };
        encoder.configure()?;
        Ok(encoder)
    }

    fn configure(&self) -> Result<()> {
        let session = &self.session;
        let config = &self.state.config;
        // SAFETY: The values have the documented property types.
        unsafe {
            compression_property(
                session,
                kVTCompressionPropertyKey_RealTime,
                CFBoolean::new(true).as_ref(),
            )?;
            compression_property(
                session,
                kVTCompressionPropertyKey_AllowFrameReordering,
                CFBoolean::new(false).as_ref(),
            )?;
            #[cfg(target_os = "macos")]
            if config.text_content {
                for (key, value) in [
                    (kVTCompressionPropertyKey_MaxFrameDelayCount, 0),
                    (kVTCompressionPropertyKey_MaxAllowedFrameQP, 30),
                ] {
                    if let Err(error) =
                        compression_property(session, key, CFNumber::new_i32(value).as_ref())
                    {
                        tracing::debug!(%error, ?key, "window encoder option unavailable");
                    }
                }
            }
            #[cfg(target_os = "macos")]
            if self.game_mode {
                if let Some(key) =
                    encoder_key(c"kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality")
                {
                    if let Err(error) =
                        compression_property(session, key, CFBoolean::new(true).as_ref())
                    {
                        tracing::debug!(%error, codec = ?self.output.kind, "VideoToolbox speed priority unavailable");
                    }
                } else {
                    tracing::debug!("VideoToolbox speed priority unavailable on this OS");
                }
            }
            compression_property(
                session,
                kVTCompressionPropertyKey_MaxKeyFrameInterval,
                CFNumber::new_i64(i64::from(config.keyframe_interval)).as_ref(),
            )?;
            compression_property(
                session,
                kVTCompressionPropertyKey_ExpectedFrameRate,
                CFNumber::new_i32(config.framerate as i32).as_ref(),
            )?;
            set_bitrate(session, config.bitrate_kbps)?;
            compression_property(
                session,
                kVTCompressionPropertyKey_ColorPrimaries,
                kCVImageBufferColorPrimaries_ITU_R_709_2.as_ref(),
            )?;
            compression_property(
                session,
                kVTCompressionPropertyKey_TransferFunction,
                kCVImageBufferTransferFunction_ITU_R_709_2.as_ref(),
            )?;
            compression_property(
                session,
                kVTCompressionPropertyKey_YCbCrMatrix,
                kCVImageBufferYCbCrMatrix_ITU_R_709_2.as_ref(),
            )?;
            status(
                "prepare hardware encoder",
                session.prepare_to_encode_frames(),
            )
        }
    }

    fn encode_frame(
        &mut self,
        frame: &RawFrame<'_>,
        force_keyframe: bool,
        measured: bool,
    ) -> Result<(Vec<EncodedPacket>, Option<EncodeStageTiming>)> {
        let timing = self.state.prepare(frame, force_keyframe)?;
        let width = frame.width as usize;
        let height = frame.height as usize;
        let converting = (measured && frame.format != PixelFormat::Nv12).then(Instant::now);
        let converted;
        let source = if frame.format == PixelFormat::Nv12 {
            [frame.planes[0], frame.planes[1]]
        } else {
            converted = native::nv12(frame)?;
            let (luma, chroma) = converted.split_at(width * height);
            [
                Plane {
                    data: luma,
                    stride: width,
                },
                Plane {
                    data: chroma,
                    stride: width,
                },
            ]
        };
        let color_conversion = converting.map_or(Duration::ZERO, |start| start.elapsed());
        let preparing = measured.then(Instant::now);
        let image = copy_input(width, height, source)?;
        let input_sample = preparing.map_or(Duration::ZERO, |start| start.elapsed());
        self.encode_image(
            &image,
            frame.pts,
            timing,
            false,
            measured.then_some(EncodeStageTiming {
                color_conversion,
                input_sample,
                codec_processing: Duration::ZERO,
            }),
        )
    }

    fn encode_image(
        &mut self,
        image: &CVPixelBuffer,
        pts: i64,
        (relative, force): (i64, bool),
        native: bool,
        mut stages: Option<EncodeStageTiming>,
    ) -> Result<(Vec<EncodedPacket>, Option<EncodeStageTiming>)> {
        let processing = stages.is_some().then(Instant::now);
        let outcome = self.compress(image, relative, force, native);
        #[cfg(target_os = "macos")]
        let outcome = if self.low_latency && self.attempt == 1 && !matches!(&outcome, Ok(Some(_))) {
            // Some hardware accepts the specification but fails on the first frame at
            // higher resolutions and rates. Retry with the standard realtime encoder.
            tracing::debug!(codec = ?self.output.kind, error = ?outcome.as_ref().err(),
                "VideoToolbox low-latency encoder could not start, trying standard rate control");
            let mut fallback = Self::open(self.output.kind, self.state.config.clone(), None, true)?;
            let outcome = fallback.compress(image, relative, force, native);
            self.replace_session(fallback);
            outcome
        } else {
            outcome
        };
        let packet = outcome?;
        self.state.submitted(pts, force);
        if packet.is_none() && force {
            self.state.requested = true;
        }
        let Some(mut packet) = packet else {
            return Ok((Vec::new(), None));
        };
        packet.pts = packet
            .pts
            .checked_add(self.state.first_pts.expect("submitted timestamp"))
            .ok_or(Error::InvalidPacket("encoded timestamp overflow"))?;
        if let (Some(stages), Some(start)) = (&mut stages, processing) {
            stages.codec_processing = start.elapsed();
        }
        let stages = (packet.pts == pts).then_some(stages).flatten();
        Ok((vec![packet], stages))
    }

    #[cfg(target_os = "macos")]
    fn replace_session(&mut self, mut replacement: Self) {
        // A new compression session starts a keyframe while keeping the caller's timeline.
        std::mem::swap(&mut self.state, &mut replacement.state);
        replacement.state.requested = true;
        *self = replacement;
    }

    fn compress(
        &mut self,
        image: &CVPixelBuffer,
        relative: i64,
        force: bool,
        native: bool,
    ) -> Result<Option<EncodedPacket>> {
        self.attempt = self.attempt.wrapping_add(1);
        let mut flags = VTEncodeInfoFlags(0);
        // SAFETY: The image is held until completion, and the attempt is an opaque
        // integer refcon that is only echoed by VideoToolbox.
        let code = unsafe {
            let properties = force.then(|| {
                dictionary(&[(
                    kVTEncodeFrameOptionKey_ForceKeyFrame,
                    CFBoolean::new(true).as_ref(),
                )])
            });
            self.session.encode_frame(
                image,
                CMTime::new(relative, 1_000_000),
                CMTime::new(1, self.state.config.framerate as i32),
                properties.as_ref().map(|value| value.as_opaque()),
                ptr::without_provenance_mut(self.attempt),
                &mut flags,
            )
        };
        if native
            && (code == kVTPixelTransferNotSupportedErr || code == kVTPixelTransferNotPermittedErr)
        {
            return Err(Error::UnsupportedNativeFrame);
        }
        status("encode", code)?;
        if flags.contains(VTEncodeInfoFlags::FrameDropped) {
            return Ok(None);
        }

        let deadline = Instant::now() + CALLBACK_TIMEOUT;
        while let Ok((attempt, result)) = self
            .completed
            .recv_timeout(deadline.saturating_duration_since(Instant::now()))
        {
            // A synchronous rejection/drop may still have an older notification.
            if attempt == self.attempt {
                return result;
            }
        }
        // SAFETY: Stop the session before returning a borrowed capture surface
        // to its producer when VideoToolbox did not finish it in time.
        unsafe { self.session.invalidate() };
        Err(Error::WorkerTimedOut {
            operation: "VideoToolbox encode callback",
        })
    }
}

#[cfg(target_os = "macos")]
fn encoder_key(symbol: &std::ffi::CStr) -> Option<&'static CFString> {
    // SAFETY: The symbol names used here are public VideoToolbox CFStringRef
    // globals. The linked framework remains loaded for the life of the process.
    unsafe {
        libc::dlsym(libc::RTLD_DEFAULT, symbol.as_ptr())
            .cast::<&CFString>()
            .as_ref()
            .copied()
    }
}

fn copy_input(
    width: usize,
    height: usize,
    source: [Plane<'_>; 2],
) -> Result<CFRetained<CVPixelBuffer>> {
    let mut image = ptr::null_mut();
    // SAFETY: The caller validates geometry and planes. Core Video writes a retained buffer.
    unsafe {
        status(
            "create input pixels",
            CVPixelBufferCreate(
                None,
                width,
                height,
                kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                None,
                NonNull::from(&mut image),
            ),
        )?;
    }
    // SAFETY: Create returned a +1 pixel buffer.
    let image = unsafe { owned(image, "create input pixels")? };
    let locked = PixelLock::new(&image, false)?;
    for (plane, source) in source.into_iter().enumerate() {
        let rows = if plane == 0 { height } else { height / 2 };
        let stride = CVPixelBufferGetBytesPerRowOfPlane(&image, plane);
        let base = CVPixelBufferGetBaseAddressOfPlane(&image, plane).cast::<u8>();
        if base.is_null() || stride < width {
            return Err(Error::InvalidFrame("invalid input pixel plane"));
        }
        for row in 0..rows {
            // SAFETY: The locked destination and validated source have the stated layouts.
            unsafe {
                ptr::copy_nonoverlapping(
                    source.data.as_ptr().add(row * source.stride),
                    base.add(row * stride),
                    width,
                );
            }
        }
    }
    drop(locked);
    Ok(image)
}

impl VideoEncoder for Encoder {
    fn encode(&mut self, frame: &RawFrame<'_>, force_keyframe: bool) -> Result<Vec<EncodedPacket>> {
        self.encode_frame(frame, force_keyframe, false)
            .map(|(packets, _)| packets)
    }

    fn encode_timed(
        &mut self,
        frame: &RawFrame<'_>,
        force_keyframe: bool,
    ) -> Result<(Vec<EncodedPacket>, Option<EncodeStageTiming>)> {
        self.encode_frame(frame, force_keyframe, true)
    }

    #[cfg(target_os = "macos")]
    fn supports_native_frames(&self) -> bool {
        true
    }

    #[cfg(target_os = "macos")]
    fn encode_native(
        &mut self,
        frame: &crate::NativeFrame<'_>,
        force_keyframe: bool,
    ) -> Result<(Vec<EncodedPacket>, Option<EncodeStageTiming>)> {
        let crate::NativeSurface::Macos(image) = frame.surface;
        if frame.format != PixelFormat::Nv12
            || CVPixelBufferGetPixelFormatType(image)
                != kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            || CVPixelBufferGetWidth(image) != frame.width as usize
            || CVPixelBufferGetHeight(image) != frame.height as usize
        {
            return Err(Error::UnsupportedNativeFrame);
        }
        let timing =
            self.state
                .prepare_input((frame.width, frame.height), frame.pts, force_keyframe)?;
        self.encode_image(
            image,
            frame.pts,
            timing,
            true,
            Some(EncodeStageTiming::default()),
        )
    }

    fn set_bitrate(&mut self, bitrate_kbps: u32) -> Result<()> {
        if self.state.config.bitrate_kbps == bitrate_kbps {
            return Ok(());
        }
        let updated = EncoderConfig {
            bitrate_kbps,
            ..self.state.config.clone()
        };
        updated.validate()?;
        set_bitrate(&self.session, bitrate_kbps)?;
        self.state.config = updated;
        Ok(())
    }

    fn set_framerate(&mut self, framerate: u32) -> Result<()> {
        if self.state.config.framerate == framerate {
            return Ok(());
        }
        let updated = EncoderConfig {
            framerate,
            ..self.state.config.clone()
        };
        updated.validate()?;
        // SAFETY: The property takes a CFNumber of frames per second.
        compression_property(
            &self.session,
            unsafe { kVTCompressionPropertyKey_ExpectedFrameRate },
            CFNumber::new_i32(framerate as i32).as_ref(),
        )?;
        self.state.config = updated;
        Ok(())
    }

    #[cfg(target_os = "macos")]
    fn set_game_mode(&mut self, enabled: bool) -> Result<()> {
        if self.game_mode == enabled || self.state.config.text_content {
            return Ok(());
        }
        let kind = self.output.kind;
        let config = self.state.config.clone();
        if enabled && matches!(kind, CodecKind::H264 | CodecKind::H265) {
            if let Some(key) =
                encoder_key(c"kVTVideoEncoderSpecification_EnableLowLatencyRateControl")
            {
                match Self::open(kind, config.clone(), Some(key), true) {
                    Ok(encoder) => {
                        tracing::debug!(codec = ?kind, "enabled VideoToolbox low-latency rate control");
                        self.replace_session(encoder);
                        return Ok(());
                    }
                    Err(error) => {
                        tracing::debug!(codec = ?kind, %error, "VideoToolbox low-latency rate control unavailable")
                    }
                }
            } else {
                tracing::debug!(codec = ?kind, "VideoToolbox low-latency rate control unavailable on this OS");
            }
        }
        let encoder = Self::open(kind, config, None, enabled)?;
        self.replace_session(encoder);
        Ok(())
    }

    fn request_keyframe(&mut self) {
        self.state.requested = true;
    }
}

impl Drop for Encoder {
    fn drop(&mut self) {
        // SAFETY: Invalidation ends callbacks while their context is still alive.
        unsafe { self.session.invalidate() }
    }
}

unsafe extern "C-unwind" fn encoded(
    context: *mut c_void,
    attempt: *mut c_void,
    code: i32,
    flags: VTEncodeInfoFlags,
    sample: *mut CMSampleBuffer,
) {
    // SAFETY: The context belongs to the live encoder and a non-null sample
    // belongs to VideoToolbox for the duration of this call.
    let output = unsafe { &*context.cast::<EncodeOutput>() };
    let result = status("encode callback", code).and_then(|()| {
        if flags.contains(VTEncodeInfoFlags::FrameDropped) && sample.is_null() {
            return Ok(None);
        }
        let sample = unsafe { sample.as_ref() }.ok_or_else(|| missing("encode callback"))?;
        sample_packet(sample, output.kind).map(Some)
    });
    let _ = output.send.send((attempt.addr(), result));
}

fn sample_packet(sample: &CMSampleBuffer, kind: CodecKind) -> Result<EncodedPacket> {
    // SAFETY: sample is retained by VideoToolbox for the callback. Its native
    // metadata and data buffers remain valid throughout these bounded copies.
    unsafe {
        let buffer = sample
            .data_buffer()
            .ok_or_else(|| missing("encoded data"))?;
        let mut bytes = vec![0; buffer.data_length()];
        status(
            "copy encoded data",
            buffer.copy_data_bytes(
                0,
                bytes.len(),
                NonNull::new(bytes.as_mut_ptr().cast()).ok_or_else(|| missing("encoded data"))?,
            ),
        )?;
        let format = sample
            .format_description()
            .ok_or_else(|| missing("encoded format"))?;
        let mut data = Vec::new();
        let mut keyframe = false;
        if kind == CodecKind::Av1 {
            keyframe = true;
            if let Some(attachments) = sample.sample_attachments_array(false)
                && attachments.count() > 0
            {
                let dict = &*attachments
                    .value_at_index(0)
                    .cast::<CFDictionary<CFString, CFType>>();
                keyframe = dict
                    .get(kCMSampleAttachmentKey_NotSync)
                    .and_then(|v| v.downcast::<CFBoolean>().ok())
                    .is_none_or(|v| !v.as_bool());
            }
            if keyframe && native::av1_sequence(&bytes)?.is_none() {
                let atoms = format
                    .extension(kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms)
                    .and_then(|value| value.downcast::<CFDictionary>().ok())
                    .ok_or_else(|| missing("AV1 sample description"))?;
                // The system documents sample-description atoms as string keys
                // and property-list values; retaining/casting preserves ownership.
                let atoms = CFRetained::cast_unchecked::<CFDictionary<CFString, CFType>>(atoms);
                let config = atoms
                    .get(&CFString::from_static_str("av1C"))
                    .and_then(|value| value.downcast::<CFData>().ok())
                    .ok_or_else(|| missing("AV1 configuration"))?
                    .to_vec();
                let obus = config
                    .get(4..)
                    .ok_or(Error::InvalidPacket("truncated AV1 configuration"))?;
                data.extend_from_slice(
                    native::av1_sequence(obus)?
                        .ok_or(Error::InvalidPacket("AV1 sequence header required"))?,
                );
            }
            data.extend_from_slice(&bytes);
        } else {
            let mut offset = 0;
            let mut nalu_length = 4;
            let mut parameter_count = 0;
            let get_parameter = if kind == CodecKind::H264 {
                CMVideoFormatDescriptionGetH264ParameterSetAtIndex
            } else {
                CMVideoFormatDescriptionGetHEVCParameterSetAtIndex
            };
            status(
                "read parameter sets",
                get_parameter(
                    &format,
                    0,
                    ptr::null_mut(),
                    ptr::null_mut(),
                    &mut parameter_count,
                    &mut nalu_length,
                ),
            )?;
            if !(1..=4).contains(&nalu_length) {
                return Err(Error::InvalidPacket("invalid NAL length size"));
            }
            while offset < bytes.len() {
                let length_bytes = bytes
                    .get(offset..offset + nalu_length as usize)
                    .ok_or(Error::InvalidPacket("truncated NAL length"))?;
                let length = length_bytes
                    .iter()
                    .fold(0usize, |length, &byte| (length << 8) | usize::from(byte));
                offset += nalu_length as usize;
                let nal = bytes
                    .get(
                        offset
                            ..offset
                                .checked_add(length)
                                .ok_or(Error::InvalidPacket("NAL length overflow"))?,
                    )
                    .filter(|nal| !nal.is_empty())
                    .ok_or(Error::InvalidPacket("truncated NAL unit"))?;
                let typ = native::nal_type(kind, nal);
                keyframe |= if kind == CodecKind::H264 {
                    typ == 5
                } else {
                    (16..=21).contains(&typ)
                };
                data.extend_from_slice(&[0, 0, 0, 1]);
                data.extend_from_slice(nal);
                offset += length;
            }
            if keyframe {
                let mut parameters = Vec::new();
                for index in 0..parameter_count {
                    let mut pointer = ptr::null();
                    let mut length = 0;
                    status(
                        "read parameter set",
                        get_parameter(
                            &format,
                            index,
                            &mut pointer,
                            &mut length,
                            ptr::null_mut(),
                            ptr::null_mut(),
                        ),
                    )?;
                    if pointer.is_null() {
                        return Err(missing("parameter set"));
                    }
                    parameters.extend_from_slice(&[0, 0, 0, 1]);
                    parameters.extend_from_slice(slice::from_raw_parts(pointer, length));
                }
                parameters.extend_from_slice(&data);
                data = parameters;
            }
        }
        let time = sample.presentation_time_stamp();
        let pts = timestamp(time)?;
        Ok(EncodedPacket {
            data,
            keyframe,
            pts,
        })
    }
}
