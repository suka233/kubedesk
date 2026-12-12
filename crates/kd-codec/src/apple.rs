//! VideoToolbox owns the codec implementations; only frame/packet copies live here.

use std::{
    ffi::c_void,
    ptr::{self, NonNull},
    slice,
    sync::Mutex,
    time::{Duration, Instant},
};
#[cfg(target_os = "macos")]
use std::{
    sync::{OnceLock, mpsc},
    thread,
};

use objc2_core_foundation::{
    CFArray, CFBoolean, CFData, CFDictionary, CFNumber, CFRetained, CFString, CFType,
};
use objc2_core_media::*;
use objc2_core_video::*;
use objc2_video_toolbox::*;

use crate::{
    CodecInfo, CodecKind, DecodeTarget, DecodedFrame, DecoderOutput, EncodeStageTiming,
    EncodedPacket, EncoderConfig, Error, PixelFormat, Plane, RawFrame, Result, VideoDecoder,
    VideoEncoder,
    native::{self, EncoderState},
    to_i420,
};

#[cfg(target_os = "macos")]
#[path = "apple_decode_surface.rs"]
mod decode_surface;
#[cfg(target_os = "macos")]
pub use decode_surface::MacDecodedSurface;

fn timestamp(time: CMTime) -> Result<i64> {
    if time.timescale <= 0 || !time.flags.contains(CMTimeFlags::Valid) {
        return Err(Error::InvalidPacket("invalid native timestamp"));
    }
    i64::try_from(i128::from(time.value) * 1_000_000 / i128::from(time.timescale))
        .map_err(|_| Error::InvalidPacket("native timestamp exceeds microsecond range"))
}

fn codec_type(kind: CodecKind) -> u32 {
    match kind {
        CodecKind::H264 => kCMVideoCodecType_H264,
        CodecKind::H265 => kCMVideoCodecType_HEVC,
        CodecKind::Av1 => kCMVideoCodecType_AV1,
        _ => 0,
    }
}

fn status(operation: &'static str, code: i32) -> Result<()> {
    if code == 0 {
        Ok(())
    } else {
        Err(Error::Codec {
            operation,
            message: format!("VideoToolbox status {code}"),
        })
    }
}

fn missing(operation: &'static str) -> Error {
    Error::Codec {
        operation,
        message: "missing native output".into(),
    }
}

// SAFETY at call sites: each pointer is a retained +1 Core Foundation result.
unsafe fn owned<T: objc2_core_foundation::Type>(
    pointer: *mut T,
    operation: &'static str,
) -> Result<CFRetained<T>> {
    // SAFETY: ownership and type are supplied by the corresponding Create call.
    Ok(unsafe { CFRetained::from_raw(NonNull::new(pointer).ok_or_else(|| missing(operation))?) })
}

fn dictionary(entries: &[(&CFString, &CFType)]) -> CFRetained<CFDictionary<CFString, CFType>> {
    let keys: Vec<_> = entries.iter().map(|&(key, _)| key).collect();
    let values: Vec<_> = entries.iter().map(|&(_, value)| value).collect();
    CFDictionary::from_slices(&keys, &values)
}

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

#[cfg(target_os = "macos")]
fn is_virtual_machine() -> bool {
    static IS_VIRTUAL_MACHINE: OnceLock<bool> = OnceLock::new();
    *IS_VIRTUAL_MACHINE.get_or_init(|| {
        let mut value: libc::c_int = 0;
        let value_size = std::mem::size_of_val(&value);
        let mut size = value_size;
        // SAFETY: the key is NUL-terminated, the output buffer is sized for
        // c_int, and the null input pointer makes this a read-only query.
        let result = unsafe {
            libc::sysctlbyname(
                c"kern.hv_vmm_present".as_ptr(),
                ptr::from_mut(&mut value).cast(),
                &mut size,
                ptr::null_mut(),
                0,
            )
        };
        result == 0 && size == value_size && value == 1
    })
}

pub(crate) fn encoders() -> Vec<CodecInfo> {
    #[cfg(target_os = "macos")]
    {
        static ENCODERS: OnceLock<Vec<CodecInfo>> = OnceLock::new();
        ENCODERS
            .get_or_init(|| {
                if is_virtual_machine() {
                    tracing::info!("VideoToolbox encoders are disabled in a virtual machine");
                    return Vec::new();
                }
                probe_on_worker("encoders", PROBE_TIMEOUT, probe_encoders)
            })
            .clone()
    }
    #[cfg(target_os = "ios")]
    probe_encoders()
}

pub(crate) fn decoders() -> Vec<CodecInfo> {
    #[cfg(target_os = "macos")]
    {
        static DECODERS: OnceLock<Vec<CodecInfo>> = OnceLock::new();
        DECODERS
            .get_or_init(|| {
                if is_virtual_machine() {
                    tracing::info!("VideoToolbox decoders are disabled in a virtual machine");
                    return Vec::new();
                }
                probe_on_worker("decoders", PROBE_TIMEOUT, probe_decoders)
            })
            .clone()
    }
    #[cfg(target_os = "ios")]
    probe_decoders()
}

#[cfg(target_os = "macos")]
const PROBE_TIMEOUT: Duration = Duration::from_secs(5);

#[cfg(target_os = "macos")]
fn probe_on_worker(
    direction: &'static str,
    timeout: Duration,
    probe: impl FnOnce() -> Vec<CodecInfo> + Send + 'static,
) -> Vec<CodecInfo> {
    // Initializing either side can open a VideoToolbox session. Keep these
    // probes serialized and leave any stalled native call on its own thread.
    static PROBE: Mutex<()> = Mutex::new(());
    let (send, result) = mpsc::channel();
    if let Err(error) = thread::Builder::new()
        .name(format!("videotoolbox-{direction}-probe"))
        .spawn(move || {
            let _probe = PROBE.lock().expect("VideoToolbox probe lock poisoned");
            let _ = send.send(probe());
        })
    {
        tracing::warn!(direction, %error, "could not start VideoToolbox capability probe");
        return Vec::new();
    }
    match result.recv_timeout(timeout) {
        Ok(codecs) => codecs,
        Err(error) => {
            tracing::warn!(direction, %error, "VideoToolbox capability probe failed");
            Vec::new()
        }
    }
}

#[cfg(all(test, target_os = "macos"))]
#[test]
fn stalled_probe_returns_before_the_worker() {
    let (release, blocked) = mpsc::channel();
    let (finished, completion) = mpsc::channel();
    let codecs = probe_on_worker("test", Duration::from_millis(20), move || {
        blocked.recv().unwrap();
        finished.send(()).unwrap();
        vec![CodecInfo {
            kind: CodecKind::H264,
            hardware: true,
        }]
    });
    assert!(codecs.is_empty());
    release.send(()).unwrap();
    completion.recv_timeout(PROBE_TIMEOUT).unwrap();
}

fn probe_encoders() -> Vec<CodecInfo> {
    [CodecKind::H264, CodecKind::H265, CodecKind::Av1]
        .into_iter()
        .filter_map(|kind| {
            let info = CodecInfo {
                kind,
                hardware: true,
            };
            Encoder::new(info, EncoderConfig::default())
                .ok()
                .map(|_| info)
        })
        .collect()
}

fn probe_decoders() -> Vec<CodecInfo> {
    [CodecKind::H264, CodecKind::H265, CodecKind::Av1]
        .into_iter()
        .filter_map(|kind| {
            let info = decoder_info(kind)?;
            #[cfg(kd_dav1d)]
            if kind == CodecKind::Av1 {
                // The codec query can succeed even when VideoToolbox cannot open
                // a session. Probe with a 64x64 Main profile, 8-bit 4:2:0 header.
                let sequence = vec![
                    0x0a, 0x0d, 0x00, 0x00, 0x00, 0x02, 0xaf, 0xff, 0x89, 0x5f, 0x22, 0x02, 0x02,
                    0x02, 0x08,
                ];
                Decoder::for_presentation(info, DecodeTarget::Cpu)
                    .ok()?
                    .configure(vec![sequence])
                    .ok()?;
            }
            Some(info)
        })
        .collect()
}

fn decoder_info(kind: CodecKind) -> Option<CodecInfo> {
    let codec = codec_type(kind);
    // AV1 format descriptions use dav1d's validated sequence header parser.
    if codec == 0 || kind == CodecKind::Av1 && !cfg!(kd_dav1d) {
        return None;
    }
    // SAFETY: queries an operating-system codec identifier, without a session.
    let hardware = unsafe { VTIsHardwareDecodeSupported(codec) };
    (hardware || cfg!(target_os = "ios") && kind == CodecKind::H264)
        .then_some(CodecInfo { kind, hardware })
}

struct EncodeOutput {
    kind: CodecKind,
    packets: Mutex<Vec<Result<EncodedPacket>>>,
}

pub(crate) struct Encoder {
    session: CFRetained<VTCompressionSession>,
    output: Box<EncodeOutput>,
    state: EncoderState,
}

// SAFETY: sessions have no thread affinity. Calls require &mut self; callbacks
// communicate only through the mutex and are completed before returning.
unsafe impl Send for Encoder {}

impl Encoder {
    pub(crate) fn new(info: CodecInfo, config: EncoderConfig) -> Result<Self> {
        #[cfg(target_os = "macos")]
        if is_virtual_machine() {
            return Err(Error::UnsupportedCodec(info.kind));
        }
        if !info.hardware || codec_type(info.kind) == 0 {
            return Err(Error::UnsupportedCodec(info.kind));
        }
        let state = EncoderState::new(config)?;
        let mut output = Box::new(EncodeOutput {
            kind: info.kind,
            packets: Mutex::new(Vec::new()),
        });
        let mut session = ptr::null_mut();
        // SAFETY: dictionaries use documented CF types, refcon points into a
        // stable Box kept alive through session invalidation, and output is writable.
        unsafe {
            let specification = dictionary(&[(
                kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder,
                CFBoolean::new(true).as_ref(),
            )]);
            status(
                "create hardware encoder",
                VTCompressionSession::create(
                    None,
                    state.config.width as i32,
                    state.config.height as i32,
                    codec_type(info.kind),
                    Some(specification.as_opaque()),
                    None,
                    None,
                    Some(encoded),
                    (&mut *output as *mut EncodeOutput).cast(),
                    NonNull::from(&mut session),
                ),
            )?;
        }
        // SAFETY: Create returned a +1 compression session on success.
        let encoder = Self {
            session: unsafe { owned(session, "create encoder")? },
            output,
            state,
        };
        // On any configuration failure Drop invalidates the newly created session.
        // SAFETY: constants belong to VideoToolbox, values have documented types.
        unsafe {
            let yes = CFBoolean::new(true);
            let no = CFBoolean::new(false);
            compression_property(
                &encoder.session,
                kVTCompressionPropertyKey_RealTime,
                yes.as_ref(),
            )?;
            compression_property(
                &encoder.session,
                kVTCompressionPropertyKey_AllowFrameReordering,
                no.as_ref(),
            )?;
            #[cfg(target_os = "macos")]
            if encoder.state.config.text_content {
                for (key, value) in [
                    (kVTCompressionPropertyKey_MaxFrameDelayCount, 0),
                    (kVTCompressionPropertyKey_MaxAllowedFrameQP, 30),
                ] {
                    if let Err(error) = compression_property(
                        &encoder.session,
                        key,
                        CFNumber::new_i32(value).as_ref(),
                    ) {
                        tracing::debug!(%error, ?key, "window encoder option unavailable");
                    }
                }
            }
            compression_property(
                &encoder.session,
                kVTCompressionPropertyKey_MaxKeyFrameInterval,
                CFNumber::new_i64(i64::from(encoder.state.config.keyframe_interval)).as_ref(),
            )?;
            compression_property(
                &encoder.session,
                kVTCompressionPropertyKey_ExpectedFrameRate,
                CFNumber::new_i32(encoder.state.config.framerate as i32).as_ref(),
            )?;
            set_bitrate(&encoder.session, encoder.state.config.bitrate_kbps)?;
            compression_property(
                &encoder.session,
                kVTCompressionPropertyKey_ColorPrimaries,
                kCVImageBufferColorPrimaries_ITU_R_709_2.as_ref(),
            )?;
            compression_property(
                &encoder.session,
                kVTCompressionPropertyKey_TransferFunction,
                kCVImageBufferTransferFunction_ITU_R_709_2.as_ref(),
            )?;
            compression_property(
                &encoder.session,
                kVTCompressionPropertyKey_YCbCrMatrix,
                kCVImageBufferYCbCrMatrix_ITU_R_709_2.as_ref(),
            )?;
            status(
                "prepare hardware encoder",
                encoder.session.prepare_to_encode_frames(),
            )?;
        }
        Ok(encoder)
    }

    fn encode_frame(
        &mut self,
        frame: &RawFrame<'_>,
        force_keyframe: bool,
        measured: bool,
    ) -> Result<(Vec<EncodedPacket>, Option<EncodeStageTiming>)> {
        let (relative, force) = self.state.prepare(frame, force_keyframe)?;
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
        let mut image = ptr::null_mut();
        // SAFETY: the output pointer is writable; dimensions and NV12 data were
        // validated. Pixel storage is allocated by CoreVideo and copied under a lock.
        unsafe {
            status(
                "create input pixels",
                CVPixelBufferCreate(
                    None,
                    frame.width as usize,
                    frame.height as usize,
                    kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                    None,
                    NonNull::from(&mut image),
                ),
            )?;
        }
        // SAFETY: successful Create returns a +1 pixel buffer.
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
                // SAFETY: this locked, owned NV12 buffer has the validated rows
                // and stride; the source plane has the validated rows and stride.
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
        let input_sample = preparing.map_or(Duration::ZERO, |start| start.elapsed());
        let processing;
        // SAFETY: the session retains pixels as necessary, dictionary is copied
        // during submission, and callbacks write only into the stable mutex.
        unsafe {
            let properties = dictionary(&[(
                kVTEncodeFrameOptionKey_ForceKeyFrame,
                CFBoolean::new(force).as_ref(),
            )]);
            processing = measured.then(Instant::now);
            status(
                "encode",
                self.session.encode_frame(
                    &image,
                    CMTime::new(relative, 1_000_000),
                    CMTime::new(1, self.state.config.framerate as i32),
                    Some(properties.as_opaque()),
                    ptr::null_mut(),
                    ptr::null_mut(),
                ),
            )?;
            self.state.submitted(frame.pts, force);
            status(
                "complete encode",
                self.session.complete_frames(kCMTimeInvalid),
            )?;
        }
        let codec_processing = processing.map_or(Duration::ZERO, |start| start.elapsed());
        let mut packets = self
            .output
            .packets
            .lock()
            .unwrap_or_else(|error| error.into_inner());
        let mut output: Vec<EncodedPacket> = packets.drain(..).collect::<Result<_>>()?;
        if output.is_empty() && force {
            self.state.requested = true;
        }
        for packet in &mut output {
            packet.pts = packet
                .pts
                .checked_add(self.state.first_pts.expect("submitted timestamp"))
                .ok_or(Error::InvalidPacket("encoded timestamp overflow"))?;
        }
        let timing = (measured && output.iter().any(|packet| packet.pts == frame.pts)).then_some(
            EncodeStageTiming {
                color_conversion,
                input_sample,
                codec_processing,
            },
        );
        Ok((output, timing))
    }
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

    fn set_bitrate(&mut self, bitrate_kbps: u32) -> Result<()> {
        if self.state.config.bitrate_kbps == bitrate_kbps {
            return Ok(());
        }
        let updated = EncoderConfig {
            bitrate_kbps,
            ..self.state.config.clone()
        };
        updated.validate()?;
        // SAFETY: the property takes a CFNumber of bits per second.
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
        // SAFETY: the property takes a CFNumber of frames per second.
        compression_property(
            &self.session,
            unsafe { kVTCompressionPropertyKey_ExpectedFrameRate },
            CFNumber::new_i32(framerate as i32).as_ref(),
        )?;
        self.state.config = updated;
        Ok(())
    }

    fn request_keyframe(&mut self) {
        self.state.requested = true;
    }
}

impl Drop for Encoder {
    fn drop(&mut self) {
        // SAFETY: invalidation ends callbacks while their Box is still alive.
        unsafe {
            self.session.invalidate();
        }
    }
}

unsafe extern "C-unwind" fn encoded(
    context: *mut c_void,
    _: *mut c_void,
    code: i32,
    flags: VTEncodeInfoFlags,
    sample: *mut CMSampleBuffer,
) {
    // SAFETY: refcon belongs to the live encoder; VideoToolbox owns the sample
    // for this callback, and the packet is copied before returning.
    let output = unsafe { &*context.cast::<EncodeOutput>() };
    if code == 0 && sample.is_null() && flags.contains(VTEncodeInfoFlags::FrameDropped) {
        return;
    }
    let result = status("encode callback", code).and_then(|()| {
        // SAFETY: a non-null callback sample is valid during this invocation.
        let sample = unsafe { sample.as_ref() }.ok_or_else(|| missing("encode callback"))?;
        sample_packet(sample, output.kind)
    });
    output
        .packets
        .lock()
        .unwrap_or_else(|error| error.into_inner())
        .push(result);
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

struct PixelLock<'a> {
    image: &'a CVPixelBuffer,
    flags: CVPixelBufferLockFlags,
}

impl<'a> PixelLock<'a> {
    fn new(image: &'a CVPixelBuffer, read_only: bool) -> Result<Self> {
        let flags = if read_only {
            CVPixelBufferLockFlags::ReadOnly
        } else {
            CVPixelBufferLockFlags(0)
        };
        // SAFETY: image is live; the matching unlock occurs through Drop.
        unsafe {
            status("lock pixels", CVPixelBufferLockBaseAddress(image, flags))?;
        }
        Ok(Self { image, flags })
    }
}

impl Drop for PixelLock<'_> {
    fn drop(&mut self) {
        // SAFETY: this guard holds the matching live lock and its exact flags.
        unsafe {
            CVPixelBufferUnlockBaseAddress(self.image, self.flags);
        }
    }
}

#[derive(Default)]
struct DecodeOutput {
    frame: Option<Result<DecoderOutput>>,
    multiple: bool,
}

pub(crate) struct Decoder {
    kind: CodecKind,
    hardware: bool,
    native_output: bool,
    session: Option<CFRetained<VTDecompressionSession>>,
    format: Option<CFRetained<CMFormatDescription>>,
    parameters: Vec<Vec<u8>>,
    output: Box<Mutex<DecodeOutput>>,
}

// SAFETY: exclusive caller access and the callback mutex protect all state.
unsafe impl Send for Decoder {}

impl Decoder {
    pub(crate) fn for_presentation(info: CodecInfo, target: DecodeTarget) -> Result<Self> {
        #[cfg(target_os = "macos")]
        if is_virtual_machine() {
            return Err(Error::UnsupportedCodec(info.kind));
        }
        if decoder_info(info.kind) != Some(info) {
            return Err(Error::UnsupportedCodec(info.kind));
        }
        Ok(Self {
            kind: info.kind,
            hardware: info.hardware,
            native_output: cfg!(target_os = "macos")
                && info.hardware
                && target == DecodeTarget::Macos,
            session: None,
            format: None,
            parameters: Vec::new(),
            output: Box::default(),
        })
    }

    fn configure(&mut self, parameters: Vec<Vec<u8>>) -> Result<()> {
        if self.session.is_some() && parameters == self.parameters {
            return Ok(());
        }
        let mut format = ptr::null();
        // SAFETY: parameter buffers are bounded network slices copied into owned
        // storage. CoreMedia parses and copies them before this method returns.
        unsafe {
            if self.kind == CodecKind::Av1 {
                #[cfg(kd_dav1d)]
                {
                    let (width, height, config) = crate::dav1d::sequence(&parameters[0])?;
                    let data = CFData::from_bytes(&config);
                    let atoms = dictionary(&[(&CFString::from_static_str("av1C"), data.as_ref())]);
                    let extensions = dictionary(&[(
                        kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms,
                        atoms.as_ref(),
                    )]);
                    status(
                        "AV1 format",
                        CMVideoFormatDescriptionCreate(
                            None,
                            codec_type(self.kind),
                            width as i32,
                            height as i32,
                            Some(extensions.as_opaque()),
                            NonNull::from(&mut format),
                        ),
                    )?;
                }
                #[cfg(not(kd_dav1d))]
                return Err(Error::UnsupportedCodec(self.kind));
            } else {
                let mut pointers: Vec<_> = parameters
                    .iter()
                    .map(|p| NonNull::new(p.as_ptr().cast_mut()).expect("nonempty parameter"))
                    .collect();
                let mut lengths: Vec<_> = parameters.iter().map(Vec::len).collect();
                let pointers = NonNull::new(pointers.as_mut_ptr())
                    .ok_or(Error::InvalidPacket("missing parameter sets"))?;
                let lengths = NonNull::new(lengths.as_mut_ptr()).expect("parameter lengths");
                let code = if self.kind == CodecKind::H264 {
                    CMVideoFormatDescriptionCreateFromH264ParameterSets(
                        None,
                        parameters.len(),
                        pointers,
                        lengths,
                        4,
                        NonNull::from(&mut format),
                    )
                } else {
                    CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                        None,
                        parameters.len(),
                        pointers,
                        lengths,
                        4,
                        None,
                        NonNull::from(&mut format),
                    )
                };
                status("parse parameter sets", code)?;
            }
        }
        // SAFETY: successful CoreMedia Create returned a +1 format description.
        let format = unsafe { owned(format.cast_mut(), "decode format")? };
        let dimensions = unsafe { CMVideoFormatDescriptionGetDimensions(&format) };
        crate::frame::validate_dimensions(dimensions.width as u32, dimensions.height as u32)?;
        let session = match self.start_session(&format) {
            #[cfg(target_os = "macos")]
            Err(error) if self.native_output => {
                tracing::info!(target: "kd_codec", codec = ?self.kind, path = "cpu", %error,
                    "VideoToolbox native output unavailable");
                self.native_output = false;
                self.start_session(&format)?
            }
            result => result?,
        };
        if let Some(previous) = self.session.replace(session) {
            // SAFETY: previous is live and callbacks still have their refcon.
            unsafe { previous.invalidate() };
        }
        self.format = Some(format);
        self.parameters = parameters;
        Ok(())
    }

    fn start_session(
        &mut self,
        format: &CMFormatDescription,
    ) -> Result<CFRetained<VTDecompressionSession>> {
        let mut session = ptr::null_mut();
        // SAFETY: dictionaries contain the expected boolean and number types.
        // The callback record is copied; its refcon points to a stable live Box.
        unsafe {
            let specification = dictionary(&[(
                kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder,
                CFBoolean::new(self.hardware).as_ref(),
            )]);
            let pixel_format =
                CFNumber::new_i64(i64::from(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange));
            let attributes =
                dictionary(&[(kCVPixelBufferPixelFormatTypeKey, pixel_format.as_ref())]);
            #[cfg(target_os = "macos")]
            let attributes = if self.native_output {
                decode_surface::pixel_attributes()
            } else {
                attributes
            };
            let callback = VTDecompressionOutputCallbackRecord {
                decompressionOutputCallback: Some(decoded),
                decompressionOutputRefCon: (&mut *self.output as *mut Mutex<DecodeOutput>).cast(),
            };
            status(
                "create hardware decoder",
                VTDecompressionSession::create(
                    None,
                    format,
                    Some(specification.as_opaque()),
                    Some(attributes.as_opaque()),
                    &callback,
                    NonNull::from(&mut session),
                ),
            )?;
        }
        // SAFETY: Create returned a +1 decompression session.
        unsafe { owned(session, "create decoder") }
    }
}

impl VideoDecoder for Decoder {
    fn decode(&mut self, packet: &EncodedPacket) -> Result<Option<DecodedFrame>> {
        crate::decode_output::decode_cpu(self, packet)
    }

    fn decode_for_presentation(&mut self, packet: &EncodedPacket) -> Result<Option<DecoderOutput>> {
        if packet.data.is_empty() {
            return Err(Error::InvalidPacket("empty compressed data"));
        }
        let bytes = if self.kind == CodecKind::Av1 {
            if self.session.is_none() || packet.keyframe {
                self.configure(vec![packet.data.clone()])?;
            }
            packet.data.clone()
        } else {
            let units = native::annex_b(&packet.data)?;
            let parameters: Vec<_> = units
                .iter()
                .filter(|nal| {
                    let typ = native::nal_type(self.kind, nal);
                    if self.kind == CodecKind::H264 {
                        [7, 8, 13].contains(&typ)
                    } else {
                        [32, 33, 34].contains(&typ)
                    }
                })
                .map(|nal| nal.to_vec())
                .collect();
            if !parameters.is_empty() {
                self.configure(parameters)?;
            }
            let mut bytes = Vec::with_capacity(packet.data.len());
            for nal in units {
                let length = u32::try_from(nal.len())
                    .map_err(|_| Error::InvalidPacket("NAL exceeds u32"))?;
                bytes.extend_from_slice(&length.to_be_bytes());
                bytes.extend_from_slice(nal);
            }
            bytes
        };
        let session = self.session.as_ref().ok_or(Error::InvalidPacket(
            "keyframe with parameter sets required",
        ))?;
        let mut buffer = ptr::null_mut();
        let mut sample = ptr::null_mut();
        // SAFETY: CoreMedia allocates and owns this block; input is copied into
        // it before constructing a retained sample with one timing and size entry.
        unsafe {
            status(
                "create compressed buffer",
                CMBlockBuffer::create_with_memory_block(
                    None,
                    ptr::null_mut(),
                    bytes.len(),
                    None,
                    ptr::null(),
                    0,
                    bytes.len(),
                    0,
                    NonNull::from(&mut buffer),
                ),
            )?;
        }
        // SAFETY: the Create call returned a +1 block buffer.
        let buffer = unsafe { owned(buffer, "compressed buffer")? };
        // SAFETY: slices/timing live through Create and are copied.
        unsafe {
            status(
                "copy compressed bytes",
                CMBlockBuffer::replace_data_bytes(
                    NonNull::new(bytes.as_ptr().cast_mut().cast()).expect("nonempty packet"),
                    &buffer,
                    0,
                    bytes.len(),
                ),
            )?;
            let timing = CMSampleTimingInfo {
                duration: kCMTimeInvalid,
                presentationTimeStamp: CMTime::new(packet.pts, 1_000_000),
                decodeTimeStamp: kCMTimeInvalid,
            };
            status(
                "create decode sample",
                CMSampleBuffer::create_ready(
                    None,
                    Some(&buffer),
                    self.format.as_deref(),
                    1,
                    1,
                    &timing,
                    1,
                    &bytes.len(),
                    NonNull::from(&mut sample),
                ),
            )?;
        }
        // SAFETY: Create returned a +1 sample buffer.
        let sample = unsafe { owned(sample, "decode sample")? };
        // SAFETY: session and sample are valid and callbacks use a stable Box.
        // With both async and temporal flags clear, the callback completes before return.
        let decode_status = unsafe {
            session.decode_frame(
                &sample,
                VTDecodeFrameFlags(0),
                ptr::null_mut(),
                ptr::null_mut(),
            )
        };
        let output = std::mem::take(&mut *self.output.lock().expect("decode output poisoned"));
        if output.multiple {
            return Err(Error::InvalidPacket(
                "multiple display frames in one packet",
            ));
        }
        status("decode", decode_status)
            .and_then(|()| output.frame.transpose())
            .map_err(|error| {
                if self.native_output {
                    Error::NativeDecode(Box::new(error))
                } else {
                    error
                }
            })
    }
}

impl Drop for Decoder {
    fn drop(&mut self) {
        if let Some(session) = &self.session {
            // SAFETY: end all callbacks before freeing their refcon.
            unsafe {
                session.invalidate();
            }
        }
    }
}

unsafe extern "C-unwind" fn decoded(
    context: *mut c_void,
    _: *mut c_void,
    code: i32,
    flags: VTDecodeInfoFlags,
    image: *mut CVImageBuffer,
    time: CMTime,
    _: CMTime,
) {
    // SAFETY: the refcon lives until decoder invalidation; the callback image
    // belongs to VideoToolbox for the duration of the callback.
    let output = unsafe { &*context.cast::<Mutex<DecodeOutput>>() };
    if code == 0 && image.is_null() && flags.contains(VTDecodeInfoFlags::FrameDropped) {
        return;
    }
    let result = status("decode callback", code).and_then(|()| {
        // SAFETY: non-null image supplied by VideoToolbox is a CVPixelBuffer.
        let image = unsafe { image.as_ref() }.ok_or_else(|| missing("decoded pixels"))?;
        let pts = timestamp(time)?;
        #[cfg(target_os = "macos")]
        if CVPixelBufferGetPixelFormatType(image) == kCVPixelFormatType_32BGRA {
            let width = CVPixelBufferGetWidth(image) as u32;
            let height = CVPixelBufferGetHeight(image) as u32;
            crate::frame::validate_dimensions(width, height)?;
            return Ok(DecoderOutput::Native(crate::NativeDecodedFrame {
                width,
                height,
                pts,
                surface: crate::DecodedSurface::Macos(MacDecodedSurface::retain(image)),
            }));
        }
        pixel_frame(image, pts).map(DecoderOutput::Cpu)
    });
    let mut output = output.lock().expect("decode output poisoned");
    output.multiple |= output.frame.replace(result).is_some();
}

fn pixel_frame(image: &CVPixelBuffer, pts: i64) -> Result<DecodedFrame> {
    let _lock = PixelLock::new(image, true)?;
    if CVPixelBufferGetPixelFormatType(image) != kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        || CVPixelBufferGetPlaneCount(image) != 2
    {
        return Err(Error::InvalidFrame(
            "decoder did not return video-range NV12",
        ));
    }
    let width = CVPixelBufferGetWidth(image) as u32;
    let height = CVPixelBufferGetHeight(image) as u32;
    crate::frame::validate_dimensions(width, height)?;
    let mut planes = [Plane::default(); 3];
    for (index, plane) in planes[..2].iter_mut().enumerate() {
        let rows = if index == 0 {
            height as usize
        } else {
            height.div_ceil(2) as usize
        };
        let row_bytes = if index == 0 {
            width as usize
        } else {
            width.div_ceil(2) as usize * 2
        };
        let stride = CVPixelBufferGetBytesPerRowOfPlane(image, index);
        let base = CVPixelBufferGetBaseAddressOfPlane(image, index).cast::<u8>();
        if base.is_null()
            || stride < row_bytes
            || CVPixelBufferGetHeightOfPlane(image, index) < rows
        {
            return Err(Error::InvalidFrame("invalid decoded pixel plane"));
        }
        // SAFETY: locked NV12 planes have the checked row count and positive
        // stride. The slice is borrowed only until this function's I420 copy.
        *plane = Plane {
            data: unsafe { slice::from_raw_parts(base, (rows - 1) * stride + row_bytes) },
            stride,
        };
    }
    to_i420(&RawFrame {
        width,
        height,
        format: PixelFormat::Nv12,
        planes,
        pts,
    })
}
