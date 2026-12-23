//! VideoToolbox hardware codecs and capability discovery.

#[path = "apple/encoder.rs"]
mod encoder;

pub(crate) use encoder::Encoder;

use std::{
    ffi::c_void,
    ptr::{self, NonNull},
    slice,
    sync::Mutex,
};
#[cfg(target_os = "macos")]
use std::{
    sync::{Condvar, OnceLock},
    thread,
    time::{Duration, Instant},
};

#[cfg(kd_dav1d)]
use objc2_core_foundation::CFData;
use objc2_core_foundation::{CFBoolean, CFDictionary, CFNumber, CFRetained, CFString, CFType};
use objc2_core_media::*;
use objc2_core_video::*;
use objc2_video_toolbox::*;

use crate::{
    CodecInfo, CodecKind, DecodeTarget, DecodedFrame, DecoderOutput, EncodedPacket, EncoderConfig,
    Error, PixelFormat, Plane, RawFrame, Result, VideoDecoder, native, to_i420,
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

#[cfg(target_os = "macos")]
static ENCODERS: Probe<Vec<CodecInfo>> = Probe::new("encoders");
#[cfg(target_os = "macos")]
static DECODERS: Probe<Vec<CodecInfo>> = Probe::new("decoders");

pub(crate) fn encoders() -> Vec<CodecInfo> {
    #[cfg(target_os = "macos")]
    {
        if is_virtual_machine() {
            return Vec::new();
        }
        ENCODERS.get(PROBE_TIMEOUT, probe_encoders)
    }
    #[cfg(target_os = "ios")]
    probe_encoders()
}

pub(crate) fn decoders() -> Vec<CodecInfo> {
    #[cfg(target_os = "macos")]
    {
        if is_virtual_machine() {
            return Vec::new();
        }
        DECODERS.get(PROBE_TIMEOUT, probe_decoders)
    }
    #[cfg(target_os = "ios")]
    probe_decoders()
}

/// Whether the encoder probe has an answer that will not change.
#[cfg(target_os = "macos")]
pub(crate) fn encoders_probed() -> bool {
    is_virtual_machine() || ENCODERS.result.get().is_some()
}

/// Whether the decoder probe has an answer that will not change.
#[cfg(target_os = "macos")]
pub(crate) fn decoders_probed() -> bool {
    is_virtual_machine() || DECODERS.result.get().is_some()
}

/// Starts both probes without waiting for them.
#[cfg(target_os = "macos")]
pub(crate) fn start_probes() {
    if is_virtual_machine() {
        tracing::info!("VideoToolbox is disabled in a virtual machine");
        return;
    }
    ENCODERS.start(probe_encoders);
    DECODERS.start(probe_decoders);
}

#[cfg(target_os = "macos")]
const PROBE_TIMEOUT: Duration = Duration::from_secs(5);

/// A capability query that runs once per process on its own thread.
///
/// A busy computer can delay the answer past what callers may wait for, counted
/// from the start of the query. They go on without it, and the late answer
/// still serves the next one.
#[cfg(target_os = "macos")]
struct Probe<T> {
    name: &'static str,
    started: Mutex<Option<Instant>>,
    finished: Condvar,
    result: OnceLock<T>,
}

#[cfg(target_os = "macos")]
impl<T: Clone + Default + Send + Sync + 'static> Probe<T> {
    const fn new(name: &'static str) -> Self {
        Self {
            name,
            started: Mutex::new(None),
            finished: Condvar::new(),
            result: OnceLock::new(),
        }
    }

    fn start(&'static self, probe: impl FnOnce() -> T + Send + 'static) {
        // Initializing either side can open a VideoToolbox session, so the
        // probes run one at a time.
        static SERIAL: Mutex<()> = Mutex::new(());
        let mut started = self.started.lock().expect("probe lock poisoned");
        if started.is_some() {
            return;
        }
        match thread::Builder::new()
            .name(format!("videotoolbox-{}-probe", self.name))
            .spawn(move || {
                let result = {
                    let _serial = SERIAL.lock().expect("VideoToolbox probe lock poisoned");
                    probe()
                };
                let _started = self.started.lock().expect("probe lock poisoned");
                let _ = self.result.set(result);
                self.finished.notify_all();
            }) {
            Ok(_) => *started = Some(Instant::now()),
            Err(error) => {
                tracing::warn!(probe = self.name, %error, "could not start VideoToolbox capability probe");
            }
        }
    }

    fn get(&'static self, timeout: Duration, probe: impl FnOnce() -> T + Send + 'static) -> T {
        if let Some(result) = self.result.get() {
            return result.clone();
        }
        self.start(probe);
        let started = self.started.lock().expect("probe lock poisoned");
        let left = started.map_or(Duration::ZERO, |at| timeout.saturating_sub(at.elapsed()));
        drop(
            self.finished
                .wait_timeout_while(started, left, |_| self.result.get().is_none())
                .expect("probe lock poisoned"),
        );
        self.result.get().cloned().unwrap_or_else(|| {
            tracing::warn!(
                probe = self.name,
                "VideoToolbox capability probe has not answered yet"
            );
            T::default()
        })
    }
}

#[cfg(all(test, target_os = "macos"))]
#[test]
fn a_late_probe_answer_serves_the_next_caller() {
    static PROBE: Probe<Vec<CodecInfo>> = Probe::new("test");
    let found = vec![CodecInfo {
        kind: CodecKind::H264,
        hardware: true,
    }];
    let (release, blocked) = std::sync::mpsc::channel::<()>();
    let answer = found.clone();
    let early = PROBE.get(Duration::from_millis(20), move || {
        blocked.recv().unwrap();
        answer
    });
    assert!(early.is_empty());

    release.send(()).unwrap();
    let again = || panic!("the probe must run only once");
    assert_eq!(PROBE.get(Duration::from_secs(60), again), found);
}

#[cfg(target_os = "macos")]
pub(crate) fn app_stage_limit(kind: CodecKind) -> Option<(u32, u32)> {
    static AVC: Probe<Option<(u32, u32)>> = Probe::new("avc-stage");
    static HEVC: Probe<Option<(u32, u32)>> = Probe::new("hevc-stage");
    static AV1: Probe<Option<(u32, u32)>> = Probe::new("av1-stage");
    let limit = match kind {
        CodecKind::H264 => &AVC,
        CodecKind::H265 => &HEVC,
        CodecKind::Av1 => &AV1,
        _ => return None,
    };
    limit.get(PROBE_TIMEOUT, move || {
        // Exercise the actual hardware session with the stage's encoder settings.
        [
            (4096, 2304),
            (3840, 2160),
            (2560, 1440),
            (1920, 1080),
            (1280, 720),
        ]
        .into_iter()
        .find(|&(width, height)| {
            Encoder::new(
                CodecInfo {
                    kind,
                    hardware: true,
                },
                EncoderConfig {
                    width,
                    height,
                    framerate: 60,
                    text_content: true,
                    ..Default::default()
                },
            )
            .is_ok()
        })
    })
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
    #[cfg(target_os = "macos")]
    native_fallback: Option<std::sync::Arc<str>>,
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
            #[cfg(target_os = "macos")]
            native_fallback: None,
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
                self.native_fallback = Some(error.to_string().into());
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
    #[cfg(target_os = "macos")]
    fn native_output_fallback(&self) -> Option<std::sync::Arc<str>> {
        self.native_fallback.clone()
    }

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
