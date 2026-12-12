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

fn compression_property_value(
    session: &VTCompressionSession,
    key: &CFString,
) -> Result<CFRetained<CFType>> {
    let mut value = ptr::null_mut::<CFType>();
    // SAFETY: The session is a valid VTSession and Copy returns a retained CF value.
    unsafe {
        status(
            "read encoder property",
            VTSessionCopyProperty(
                &*(session as *const _ as *const VTSession),
                key,
                None,
                ptr::from_mut(&mut value).cast(),
            ),
        )?;
        owned(value, "read encoder property")
    }
}

fn using_hardware_encoder(session: &VTCompressionSession) -> Option<bool> {
    // Resolve at runtime because the readback key is available from iOS 17.4.
    let key = encoder_key(c"kVTCompressionPropertyKey_UsingHardwareAcceleratedVideoEncoder")?;
    compression_property_value(session, key)
        .ok()?
        .downcast::<CFBoolean>()
        .ok()
        .map(|value| value.as_bool())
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
    session: Option<CFRetained<VTCompressionSession>>,
    output: Box<EncodeOutput>,
    completed: mpsc::Receiver<Completion>,
    state: EncoderState,
    attempt: usize,
    #[cfg(target_os = "macos")]
    game_mode: bool,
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
            session: Some(unsafe { owned(session, "create encoder")? }),
            output,
            completed,
            state,
            attempt: 0,
            #[cfg(target_os = "macos")]
            game_mode,
            low_latency: low_latency.is_some(),
        };
        encoder.configure()?;
        let session = encoder.session.as_deref().expect("new compression session");
        tracing::info!(
            codec = ?kind,
            hardware = ?using_hardware_encoder(session),
            low_latency = encoder.low_latency,
            expected_fps = encoder.state.config.framerate,
            "VideoToolbox encoder session created"
        );
        Ok(encoder)
    }

    fn configure(&self) -> Result<()> {
        let session = self.session.as_deref().expect("new compression session");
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
            if self.low_latency {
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
        let packet = self.compress_or_recover(image, relative, force, native)?;
        let force = force || self.state.requested;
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

    fn replace_session(&mut self, mut replacement: Self) {
        // A new compression session starts a keyframe while keeping the caller's timeline.
        std::mem::swap(&mut self.state, &mut replacement.state);
        replacement.state.requested = true;
        *self = replacement;
    }

    #[cfg(target_os = "macos")]
    fn update_game_mode(
        &mut self,
        enabled: bool,
        try_open_low_latency: impl FnOnce(CodecKind, EncoderConfig) -> Option<Self>,
    ) -> Result<()> {
        if self.game_mode == enabled || self.state.config.text_content {
            return Ok(());
        }
        let kind = self.output.kind;
        if enabled
            && matches!(kind, CodecKind::H264 | CodecKind::H265)
            && let Some(encoder) = try_open_low_latency(kind, self.state.config.clone())
        {
            self.replace_session(encoder);
            return Ok(());
        }
        if self.low_latency || self.session.is_none() {
            let encoder = Self::open(kind, self.state.config.clone(), None, enabled)?;
            self.replace_session(encoder);
        } else {
            // Rate changes have already been applied to this standard hardware session.
            self.game_mode = enabled;
            self.state.requested = true;
            if enabled {
                tracing::debug!(codec = ?kind, expected_fps = self.state.config.framerate,
                    bitrate_kbps = self.state.config.bitrate_kbps,
                    "VideoToolbox keeping standard rate control for game mode");
            }
        }
        Ok(())
    }

    fn compress_or_recover(
        &mut self,
        image: &CVPixelBuffer,
        relative: i64,
        force: bool,
        native: bool,
    ) -> Result<Option<EncodedPacket>> {
        if self.session.is_some() {
            let result = self.compress(image, relative, force, native);
            let recover = match &result {
                // Some hardware accepts the low-latency specification but
                // cannot encode its first frame at the configured size and rate.
                Ok(Some(_)) => false,
                Ok(None) | Err(Error::UnsupportedNativeFrame) => {
                    self.low_latency && self.attempt == 1
                }
                Err(_) => true,
            };
            if !recover {
                return result;
            }
            #[cfg(target_os = "macos")]
            tracing::debug!(codec = ?self.output.kind, error = ?result.as_ref().err(),
                "rebuilding VideoToolbox encoder with standard rate control");
            self.invalidate_session();
        }

        self.state.requested = true;
        let result = Self::open(
            self.output.kind,
            self.state.config.clone(),
            None,
            #[cfg(target_os = "macos")]
            self.game_mode,
        )
        .and_then(|replacement| {
            self.replace_session(replacement);
            self.compress(image, relative, true, native)
        });
        match result {
            Err(error) if !matches!(error, Error::UnsupportedNativeFrame) => {
                self.invalidate_session();
                #[cfg(target_os = "macos")]
                {
                    // A frame error ends the host's display stream, so drop this
                    // frame and let the next input start a fresh session.
                    tracing::warn!(codec = ?self.output.kind, %error,
                        "VideoToolbox encoder recovery failed, dropping frame");
                    Ok(None)
                }
                #[cfg(target_os = "ios")]
                Err(error)
            }
            result => result,
        }
    }

    fn compress(
        &mut self,
        image: &CVPixelBuffer,
        relative: i64,
        force: bool,
        native: bool,
    ) -> Result<Option<EncodedPacket>> {
        let session = self.session.as_deref().expect("active compression session");
        // SAFETY: The microsecond timescale is positive.
        let pts = unsafe { CMTime::new(relative, 1_000_000) };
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
            session.encode_frame(
                image,
                pts,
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

        if !self.low_latency {
            // Standard rate control can hold frames even in realtime mode.
            // SAFETY: The input and callback context remain live while completing this PTS.
            status("complete encode", unsafe { session.complete_frames(pts) })?;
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
        Err(Error::WorkerTimedOut {
            operation: "VideoToolbox encode callback",
        })
    }

    fn invalidate_session(&mut self) {
        if let Some(session) = self.session.take() {
            // SAFETY: End callbacks while their context and any in-flight image
            // are still alive, before releasing the session and capture surface.
            unsafe { session.invalidate() }
        }
    }
}

fn encoder_key(symbol: &std::ffi::CStr) -> Option<&'static CFString> {
    // SAFETY: The symbol names used here are public VideoToolbox CFStringRef
    // globals. The linked framework remains loaded for the life of the process.
    unsafe {
        let key = libc::dlsym(libc::RTLD_DEFAULT, symbol.as_ptr())
            .cast::<*const CFString>()
            .as_ref()?;
        key.as_ref()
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
        if let Some(session) = &self.session {
            set_bitrate(session, bitrate_kbps)?;
        }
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
        if let Some(session) = &self.session {
            // SAFETY: The property takes a CFNumber of frames per second.
            compression_property(
                session,
                unsafe { kVTCompressionPropertyKey_ExpectedFrameRate },
                CFNumber::new_i32(framerate as i32).as_ref(),
            )?;
        }
        self.state.config = updated;
        Ok(())
    }

    #[cfg(target_os = "macos")]
    fn set_game_mode(&mut self, enabled: bool) -> Result<()> {
        self.update_game_mode(enabled, |kind, config| {
            let Some(key) =
                encoder_key(c"kVTVideoEncoderSpecification_EnableLowLatencyRateControl")
            else {
                tracing::debug!(codec = ?kind, "VideoToolbox low-latency rate control unavailable on this OS");
                return None;
            };
            match Self::open(kind, config, Some(key), true) {
                Ok(encoder) => Some(encoder),
                Err(error) => {
                    tracing::debug!(codec = ?kind, %error, "VideoToolbox low-latency rate control unavailable");
                    None
                }
            }
        })
    }

    fn request_keyframe(&mut self) {
        self.state.requested = true;
    }
}

impl Drop for Encoder {
    fn drop(&mut self) {
        self.invalidate_session();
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

#[cfg(all(test, target_os = "macos"))]
mod tests {
    use super::*;
    use crate::DecodedFrame;

    fn hardware_encoder(kind: CodecKind, frame: &DecodedFrame) -> Result<Option<Encoder>> {
        let Some(info) = crate::available_encoders()
            .into_iter()
            .find(|info| info.kind == kind && info.hardware)
        else {
            println!("SKIP {kind:?}: VideoToolbox encoder unavailable");
            return Ok(None);
        };
        Encoder::new(
            info,
            EncoderConfig {
                width: frame.width,
                height: frame.height,
                framerate: 60,
                ..EncoderConfig::default()
            },
        )
        .map(Some)
    }

    #[test]
    fn standard_rate_control_emits_each_frame() -> Result<()> {
        for kind in [CodecKind::H264, CodecKind::H265] {
            let mut frame = DecodedFrame::new(320, 180, 1_000_000)?;
            let Some(mut encoder) = hardware_encoder(kind, &frame)? else {
                continue;
            };
            assert!(!encoder.low_latency);
            frame.planes[1].fill(128);
            frame.planes[2].fill(128);
            for luma in 64..76 {
                frame.planes[0].fill(luma);
                let packets = encoder.encode(&frame.as_raw(), false)?;
                assert_eq!(packets.len(), 1, "{kind:?} at PTS {}", frame.pts);
                assert_eq!(packets[0].pts, frame.pts);
                frame.pts += 16_667;
            }
        }
        Ok(())
    }

    #[test]
    fn unavailable_low_latency_keeps_the_standard_hardware_session_and_game_rates() -> Result<()> {
        let mut frame = DecodedFrame::new(320, 180, 1_000_000)?;
        let Some(mut encoder) = hardware_encoder(CodecKind::H265, &frame)? else {
            return Ok(());
        };
        assert_eq!(encoder.encode(&frame.as_raw(), false)?.len(), 1);
        let standard = CFRetained::as_ptr(encoder.session.as_ref().unwrap());

        encoder.set_bitrate(30_000)?;
        encoder.set_framerate(120)?;
        encoder.update_game_mode(true, |kind, config| {
            assert_eq!(kind, CodecKind::H265);
            assert_eq!(config.framerate, 120);
            assert_eq!(config.bitrate_kbps, 30_000);
            None // Simulate failure to open a low-latency session.
        })?;

        assert!(encoder.game_mode);
        assert!(!encoder.low_latency);
        let session = encoder.session.as_ref().unwrap();
        assert_eq!(CFRetained::as_ptr(session), standard);
        assert_eq!(using_hardware_encoder(session), Some(true));
        let fps = CFNumber::new_i32(120);
        let bits = CFNumber::new_i64(30_000_000);
        let bytes = CFNumber::new_i64(3_750_000);
        let second = CFNumber::new_i32(1);
        let limits = CFArray::from_objects(&[&*bytes, &*second]);
        // SAFETY: These are public VideoToolbox property keys.
        for (key, expected) in unsafe {
            [
                (kVTCompressionPropertyKey_ExpectedFrameRate, fps.as_ref()),
                (kVTCompressionPropertyKey_AverageBitRate, bits.as_ref()),
                (kVTCompressionPropertyKey_DataRateLimits, limits.as_ref()),
            ]
        } {
            assert_eq!(&*compression_property_value(session, key)?, expected);
        }

        frame.pts += 8_333;
        let packets = encoder.encode(&frame.as_raw(), false)?;
        assert_eq!(packets.len(), 1);
        assert!(packets[0].keyframe);
        assert_eq!(packets[0].pts, frame.pts);
        Ok(())
    }

    #[test]
    fn callback_timeout_and_error_restart_at_keyframe() -> Result<()> {
        let mut frame = DecodedFrame::new(320, 180, 1_000_000)?;
        for plane in &mut frame.planes {
            plane.fill(128);
        }
        let Some(mut encoder) = hardware_encoder(CodecKind::H264, &frame)? else {
            return Ok(());
        };
        assert_eq!(encoder.encode(&frame.as_raw(), false)?.len(), 1);

        for failure in [
            None,
            Some(Error::Codec {
                operation: "encode callback",
                message: "injected failure".into(),
            }),
        ] {
            // Suppress the real completion and keep the channel connected so
            // a missing notification reaches the timeout rather than disconnecting.
            let (send, completed) = mpsc::channel();
            let timed_out = failure.is_none();
            send.send((encoder.attempt, Ok(None))).unwrap();
            if let Some(error) = failure {
                send.send((encoder.attempt + 1, Err(error))).unwrap();
            }
            encoder.completed = completed;
            frame.pts += 16_667;
            let started = Instant::now();
            let packets = encoder.encode(&frame.as_raw(), false)?;
            drop(send);
            if timed_out {
                assert!(started.elapsed() >= CALLBACK_TIMEOUT);
            }
            assert_eq!(encoder.attempt, 1, "replacement session");
            let [packet] = packets.as_slice() else {
                panic!("expected one packet from the replacement session");
            };
            assert!(packet.keyframe);
            assert_eq!(packet.pts, frame.pts);
        }
        assert!(matches!(
            encoder.encode(&frame.as_raw(), false),
            Err(Error::InvalidFrame(_))
        ));
        frame.pts += 16_667;
        let packets = encoder.encode(&frame.as_raw(), false)?;
        assert_eq!(packets.len(), 1);
        assert_eq!(packets[0].pts, frame.pts);
        Ok(())
    }
}
