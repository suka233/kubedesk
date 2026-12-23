//! Low latency video codecs and BT.709 limited-range pixel conversion.
//!
//! Timestamps use microseconds throughout the API. Enable the default `libvpx`
//! feature for VP8/VP9, `platform` for operating-system codecs, and `dav1d`
//! for AV1 software decoding. Pixel conversion works without native features.

#[cfg(all(feature = "platform", target_os = "android"))]
mod android;
#[cfg(any(feature = "platform", test))]
mod annex_b;
mod convert;
#[cfg(kd_dav1d)]
mod dav1d;
mod decode_output;
mod frame;
#[cfg(any(feature = "platform", test))]
mod h264;
#[cfg(all(
    feature = "platform",
    any(target_os = "macos", target_os = "ios", target_os = "windows")
))]
mod native;
#[cfg(all(feature = "platform", any(target_os = "macos", target_os = "ios")))]
#[path = "apple.rs"]
mod platform;
#[cfg(all(feature = "platform", target_os = "windows"))]
#[path = "windows.rs"]
mod platform;
#[cfg(kd_vpx)]
mod vpx;
#[cfg(all(
    test,
    feature = "platform",
    any(target_os = "macos", target_os = "windows")
))]
mod window_decode_pattern;
#[cfg(all(test, feature = "platform", target_os = "macos"))]
#[path = "windows/decoder.rs"]
mod windows_decoder;
#[cfg(any(all(feature = "platform", target_os = "windows"), test))]
#[path = "windows/gpu_completion.rs"]
mod windows_gpu_completion;
#[cfg(any(all(feature = "platform", target_os = "windows"), test))]
#[path = "windows/output_textures.rs"]
mod windows_output_textures;

pub use convert::{i420_to_bgra, to_i420};
pub use decode_output::{
    DecodePath, DecodeTarget, DecodedSurface, DecoderOutput, NativeDecodedFrame,
};
pub use frame::{DecodedFrame, PixelFormat, Plane, RawFrame};
#[cfg(all(feature = "platform", target_os = "windows"))]
pub use platform::{D3dDecodedSurface, D3dOutputTextureCount, default_d3d11_adapter};

/// Largest tested hardware encode mode for an application stage, up to 4096×2304.
pub fn app_stage_limit(kind: CodecKind) -> Option<(u32, u32)> {
    #[cfg(all(feature = "platform", target_os = "macos"))]
    return platform::app_stage_limit(kind);
    #[cfg(not(all(feature = "platform", target_os = "macos")))]
    {
        let _ = kind;
        None
    }
}

/// A video bitstream format, independent of its software or hardware backend.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum CodecKind {
    /// VP8, supported by libvpx and Android MediaCodec.
    Vp8,
    /// VP9, supported by libvpx and Android MediaCodec.
    Vp9,
    /// AV1, with hardware encoding and hardware or dav1d decoding.
    Av1,
    /// H.264 through operating-system codecs.
    H264,
    /// H.265 through operating-system codecs.
    H265,
}

/// Codec, frame-layout, or conversion failure.
#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error("codec {0:?} is unavailable")]
    UnsupportedCodec(CodecKind),
    #[error("encoder does not support this native frame")]
    UnsupportedNativeFrame,
    #[error("native video decode failed: {0}")]
    NativeDecode(#[source] Box<Error>),
    /// The GPU missed one frame's completion deadline. Keep using the decoder.
    #[error("decoder GPU completion timed out for frame {pts}")]
    DecodeOutputTimedOut { pts: i64 },
    #[error("invalid encoder configuration: {0}")]
    InvalidConfig(&'static str),
    #[error("invalid frame: {0}")]
    InvalidFrame(&'static str),
    #[error("invalid packet: {0}")]
    InvalidPacket(&'static str),
    #[error("pixel conversion failed: {0}")]
    Conversion(#[from] yuv::YuvError),
    /// A codec worker did not reply before the operation's deadline.
    #[error("{operation} timed out")]
    WorkerTimedOut { operation: &'static str },
    #[error("{operation} failed: {message}")]
    Codec {
        operation: &'static str,
        message: String,
    },
}

/// Result returned by video codecs and pixel converters.
pub type Result<T> = std::result::Result<T, Error>;

/// Realtime encoder settings. Bitrates are in decimal kilobits per second.
#[derive(Clone, Debug)]
pub struct EncoderConfig {
    /// Visible width in pixels, from 1 through 16383.
    pub width: u32,
    /// Visible height in pixels, from 1 through 16383.
    pub height: u32,
    /// Integer frames per second, from 1 through 1000.
    pub framerate: u32,
    /// Target bitrate, from 1 through 2147483 kilobits per second.
    pub bitrate_kbps: u32,
    /// Maximum number of frames between keyframes; at least one.
    pub keyframe_interval: u32,
    /// libvpx minimum quantizer, from 0 (best quality) through 63.
    pub min_quantizer: u8,
    /// Favors legible text and bounds quantization on supported encoders.
    pub text_content: bool,
    /// libvpx realtime speed, from 7 through 9; higher is faster.
    pub cpu_used: u8,
    /// libvpx encoder workers, from 1 through 64. Platform codecs manage their own.
    pub threads: u32,
}

impl Default for EncoderConfig {
    fn default() -> Self {
        Self {
            width: 1280,
            height: 720,
            framerate: 30,
            bitrate_kbps: 2000,
            keyframe_interval: 300,
            min_quantizer: 4,
            text_content: false,
            cpu_used: 8,
            threads: default_threads(),
        }
    }
}

#[cfg(any(
    all(kd_vpx, not(target_os = "ios")),
    all(
        feature = "platform",
        any(
            target_os = "macos",
            target_os = "ios",
            target_os = "windows",
            target_os = "android"
        )
    )
))]
impl EncoderConfig {
    fn validate(&self) -> Result<()> {
        frame::validate_dimensions(self.width, self.height)
            .map_err(|_| Error::InvalidConfig("dimensions must be in 1..=16383"))?;
        if !(1..=1000).contains(&self.framerate) {
            return Err(Error::InvalidConfig("framerate must be in 1..=1000"));
        }
        if self.bitrate_kbps == 0 || self.bitrate_kbps > i32::MAX as u32 / 1000 {
            return Err(Error::InvalidConfig("bitrate must be in 1..=2147483 kbps"));
        }
        if self.keyframe_interval == 0 {
            return Err(Error::InvalidConfig("keyframe interval must be positive"));
        }
        if self.min_quantizer > 63 {
            return Err(Error::InvalidConfig("minimum quantizer must be in 0..=63"));
        }
        if !(7..=9).contains(&self.cpu_used) {
            return Err(Error::InvalidConfig("cpu_used must be in 7..=9"));
        }
        if !(1..=64).contains(&self.threads) {
            return Err(Error::InvalidConfig("threads must be in 1..=64"));
        }
        Ok(())
    }
}

fn default_threads() -> u32 {
    std::thread::available_parallelism().map_or(1, |count| count.get().min(8) as u32)
}

/// An owned compressed packet. `pts` is the source timestamp in microseconds.
#[derive(Clone, Debug)]
pub struct EncodedPacket {
    /// Complete compressed frame data, without a container header.
    pub data: Vec<u8>,
    /// Whether this packet starts an independently decodable reference chain.
    pub keyframe: bool,
    /// Presentation timestamp in microseconds.
    pub pts: i64,
}

/// Timings for a native encoder call that returned the input frame's packet.
#[derive(Clone, Copy, Debug, Default)]
pub struct EncodeStageTiming {
    /// Converts and packs the input into the native pixel format.
    pub color_conversion: std::time::Duration,
    /// Allocates and fills the native input buffer.
    pub input_sample: std::time::Duration,
    /// Submits the sample and obtains output from the native codec.
    pub codec_processing: std::time::Duration,
}

/// A borrowed platform surface for one call on the encoder worker.
#[cfg(all(feature = "platform", any(target_os = "macos", target_os = "windows")))]
pub enum NativeSurface<'frame> {
    /// The owning D3D11 device can be obtained from the texture.
    #[cfg(target_os = "windows")]
    D3d11(&'frame windows::Win32::Graphics::Direct3D11::ID3D11Texture2D),
    /// A Core Video pixel buffer borrowed from the capture frame; use read-only.
    #[cfg(target_os = "macos")]
    Macos(&'frame objc2_core_video::CVPixelBuffer),
}

/// Native counterpart to `RawFrame`, in physical pixels and microsecond timestamps.
#[cfg(all(feature = "platform", any(target_os = "macos", target_os = "windows")))]
pub struct NativeFrame<'frame> {
    pub surface: NativeSurface<'frame>,
    pub width: u32,
    pub height: u32,
    pub format: PixelFormat,
    pub pts: i64,
}

/// Stateful video encoder; each instance is used exclusively by one caller.
pub trait VideoEncoder: Send {
    /// Encode a frame with the configured dimensions, optionally forcing a keyframe.
    /// Input timestamps must strictly increase during the encoder's lifetime.
    fn encode(&mut self, frame: &RawFrame<'_>, force_keyframe: bool) -> Result<Vec<EncodedPacket>>;
    /// Encodes as in `encode`, collecting stages when the backend supports them
    /// and returns a packet with the input PTS in the same call.
    fn encode_timed(
        &mut self,
        frame: &RawFrame<'_>,
        force_keyframe: bool,
    ) -> Result<(Vec<EncodedPacket>, Option<EncodeStageTiming>)> {
        self.encode(frame, force_keyframe)
            .map(|packets| (packets, None))
    }
    /// Whether the current encoder accepts native capture surfaces.
    fn supports_native_frames(&self) -> bool {
        false
    }
    /// Encodes a borrowed native input. Rejection must not consume its timestamp.
    #[cfg(all(feature = "platform", any(target_os = "macos", target_os = "windows")))]
    fn encode_native(
        &mut self,
        _frame: &NativeFrame<'_>,
        _force_keyframe: bool,
    ) -> Result<(Vec<EncodedPacket>, Option<EncodeStageTiming>)> {
        Err(Error::UnsupportedNativeFrame)
    }
    /// Change the target bitrate without recreating the codec.
    fn set_bitrate(&mut self, bitrate_kbps: u32) -> Result<()>;
    /// Change the frame duration without changing the microsecond timestamp unit.
    fn set_framerate(&mut self, framerate: u32) -> Result<()>;
    /// On macOS, apply the game profile to subsequent frames at the current rate.
    #[cfg(target_os = "macos")]
    fn set_game_mode(&mut self, _enabled: bool) -> Result<()> {
        Ok(())
    }
    /// Force the next successfully submitted frame to be a keyframe.
    fn request_keyframe(&mut self);
}

/// Stateful decoder for packets containing at most one displayed frame.
pub trait VideoDecoder: Send {
    /// Submit a packet and return the newest available frame in tightly packed I420.
    /// `None` means that no new frame is ready yet.
    fn decode(&mut self, packet: &EncodedPacket) -> Result<Option<DecodedFrame>>;

    /// Submit an access unit with the option of returning a native surface.
    fn decode_for_presentation(&mut self, packet: &EncodedPacket) -> Result<Option<DecoderOutput>> {
        Ok(self.decode(packet)?.map(DecoderOutput::Cpu))
    }

    /// Whether the decoder can deliver a frame after `decode` returns.
    fn buffers_frames(&self) -> bool {
        false
    }

    /// Poll buffered work without submitting another packet.
    fn poll(&mut self) -> Result<Option<DecodedFrame>> {
        Ok(None)
    }

    /// Poll pending output with the option of returning a native surface.
    fn poll_for_presentation(&mut self) -> Result<Option<DecoderOutput>> {
        Ok(self.poll()?.map(DecoderOutput::Cpu))
    }

    /// Diagnostic for a decoder that switched from native to CPU output internally.
    fn native_output_fallback(&self) -> Option<std::sync::Arc<str>> {
        None
    }
}

/// One usable backend for a format. Multiple entries can share a format.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct CodecInfo {
    /// Compressed bitstream format.
    pub kind: CodecKind,
    /// True only when encoding or decoding is performed by hardware.
    pub hardware: bool,
}

/// Starts looking for hardware codecs without waiting, so that the first session finds the answer.
pub fn start_probes() {
    #[cfg(all(feature = "platform", target_os = "macos"))]
    platform::start_probes();
}

/// Whether [`available_encoders`] now returns its final answer.
/// On macOS a busy computer can leave the hardware encoders out at first.
pub fn encoders_probed() -> bool {
    #[cfg(all(feature = "platform", target_os = "macos"))]
    return platform::encoders_probed();
    #[cfg(not(all(feature = "platform", target_os = "macos")))]
    true
}

/// Whether [`available_decoders`] now returns its final answer.
pub fn decoders_probed() -> bool {
    #[cfg(all(feature = "platform", target_os = "macos"))]
    return platform::decoders_probed();
    #[cfg(not(all(feature = "platform", target_os = "macos")))]
    true
}

/// Probe encoders on this machine; unavailable native backends are omitted.
/// macOS keeps the VideoToolbox answer for the lifetime of the process.
pub fn available_encoders() -> Vec<CodecInfo> {
    #[allow(unused_mut)]
    let mut codecs = vpx_codecs(cfg!(all(kd_vpx, not(target_os = "ios"))));
    #[cfg(all(
        feature = "platform",
        any(target_os = "macos", target_os = "ios", target_os = "windows")
    ))]
    codecs.extend(platform::encoders());
    #[cfg(all(feature = "platform", target_os = "android"))]
    codecs.extend(android::encoders());
    codecs
}

/// Probe decoders, including dav1d only when linked and successfully opened.
/// macOS keeps the VideoToolbox answer for the lifetime of the process.
/// Windows keeps AV1 available through explicit backend selection.
pub fn available_decoders() -> Vec<CodecInfo> {
    #[allow(unused_mut)]
    let mut codecs = vpx_codecs(cfg!(kd_vpx));
    #[cfg(all(
        feature = "platform",
        any(target_os = "macos", target_os = "ios", target_os = "windows")
    ))]
    codecs.extend(platform::decoders());
    #[cfg(all(feature = "platform", target_os = "android"))]
    codecs.extend(android::decoders());
    #[cfg(kd_dav1d)]
    if !cfg!(target_os = "windows") {
        // Windows sessions must supply the visible size before offering AV1.
        let av1 = CodecInfo {
            kind: CodecKind::Av1,
            hardware: false,
        };
        if !codecs.contains(&av1) && dav1d::Decoder::new().is_ok() {
            codecs.push(av1);
        }
    }
    codecs
}

fn vpx_codecs(enabled: bool) -> Vec<CodecInfo> {
    if enabled {
        [CodecKind::Vp8, CodecKind::Vp9]
            .map(|kind| CodecInfo {
                kind,
                hardware: false,
            })
            .to_vec()
    } else {
        Vec::new()
    }
}

/// Pick a sending format supported by the receiver, or return `None`.
///
/// Preference: hardware AV1, hardware HEVC, hardware H.264, VP9, system
/// software H.264, VP8. AV1 software encoding is never selected. `hardware`
/// refers to the sender here; a receiver may use a software decoder.
pub fn preferred_codec(encoders: &[CodecInfo], decoders: &[CodecInfo]) -> Option<CodecKind> {
    encoders
        .iter()
        .filter(|encoder| decoders.iter().any(|decoder| decoder.kind == encoder.kind))
        .filter_map(|info| {
            let rank = match (info.kind, info.hardware) {
                (CodecKind::Av1, true) => 0,
                (CodecKind::H265, true) => 1,
                (CodecKind::H264, true) => 2,
                (CodecKind::Vp9, _) => 3,
                (CodecKind::H264, false) => 4,
                (CodecKind::Vp8, _) => 5,
                _ => return None,
            };
            Some((rank, info.kind))
        })
        .min_by_key(|&(rank, _)| rank)
        .map(|(_, kind)| kind)
}

/// Create an encoder for an available format.
pub fn create_encoder(kind: CodecKind, config: EncoderConfig) -> Result<Box<dyn VideoEncoder>> {
    #[cfg(all(feature = "platform", target_os = "windows"))]
    if matches!(kind, CodecKind::H264 | CodecKind::H265 | CodecKind::Av1) {
        return Ok(Box::new(platform::Encoder::preferred(kind, config)?));
    }
    #[cfg(all(feature = "platform", any(target_os = "macos", target_os = "ios")))]
    if matches!(kind, CodecKind::H264 | CodecKind::H265 | CodecKind::Av1) {
        let info = platform::encoders()
            .into_iter()
            .filter(|info| info.kind == kind)
            .max_by_key(|info| info.hardware)
            .ok_or(Error::UnsupportedCodec(kind))?;
        return create_encoder_with_info(info, config);
    }
    create_encoder_with_info(
        CodecInfo {
            kind,
            hardware: false,
        },
        config,
    )
}

/// Select an exact hardware/software backend, useful for explicit fallback.
pub fn create_encoder_with_info(
    info: CodecInfo,
    config: EncoderConfig,
) -> Result<Box<dyn VideoEncoder>> {
    let kind = info.kind;
    #[cfg(all(feature = "platform", target_os = "android"))]
    if kind == CodecKind::H264 && !info.hardware {
        return Ok(Box::new(android::Encoder::new(config)?));
    }
    #[cfg(all(kd_vpx, not(target_os = "ios")))]
    if !info.hardware && matches!(kind, CodecKind::Vp8 | CodecKind::Vp9) {
        config.validate()?;
        return Ok(Box::new(vpx::Encoder::new(kind, config)?));
    }
    #[cfg(all(
        feature = "platform",
        any(target_os = "macos", target_os = "ios", target_os = "windows")
    ))]
    if matches!(kind, CodecKind::H264 | CodecKind::H265 | CodecKind::Av1) {
        config.validate()?;
        return Ok(Box::new(platform::Encoder::new(info, config)?));
    }
    let _ = config;
    Err(Error::UnsupportedCodec(kind))
}

/// Create a decoder using up to eight available worker threads.
pub fn create_decoder(kind: CodecKind) -> Result<Box<dyn VideoDecoder>> {
    if matches!(kind, CodecKind::Vp8 | CodecKind::Vp9)
        || cfg!(all(feature = "platform", target_os = "android")) && kind == CodecKind::H264
    {
        return create_decoder_with_info(CodecInfo {
            kind,
            hardware: false,
        });
    }
    let info = available_decoders()
        .into_iter()
        .filter(|info| info.kind == kind)
        .max_by_key(|info| info.hardware)
        .ok_or(Error::UnsupportedCodec(kind))?;
    create_decoder_with_info(info)
}

/// Select a decoder with the requested codec and hardware classification.
/// Windows software AV1 prefers Media Foundation and can fall back to linked dav1d.
pub fn create_decoder_with_info(info: CodecInfo) -> Result<Box<dyn VideoDecoder>> {
    create_presentation_decoder(info, DecodeTarget::Cpu)
}

/// Select an exact decoder and allow native output compatible with the renderer.
pub fn create_presentation_decoder(
    info: CodecInfo,
    target: DecodeTarget,
) -> Result<Box<dyn VideoDecoder>> {
    create_presentation_decoder_inner(info, target, None)
}

/// Select a decoder for a stream with a fixed visible size from stream metadata.
/// Windows Media Foundation and dav1d can crop up to 16 trailing pixels per dimension.
pub fn create_presentation_decoder_with_size(
    info: CodecInfo,
    target: DecodeTarget,
    size: (u32, u32),
) -> Result<Box<dyn VideoDecoder>> {
    frame::validate_dimensions(size.0, size.1)?;
    create_presentation_decoder_inner(info, target, Some(size))
}

fn create_presentation_decoder_inner(
    info: CodecInfo,
    target: DecodeTarget,
    size: Option<(u32, u32)>,
) -> Result<Box<dyn VideoDecoder>> {
    let decoder = create_decoder_backend(info, target, size)?;
    #[cfg(feature = "platform")]
    if info.kind == CodecKind::H264 {
        return Ok(Box::new(h264::Decoder::new(decoder)));
    }
    Ok(decoder)
}

fn create_decoder_backend(
    info: CodecInfo,
    _target: DecodeTarget,
    _size: Option<(u32, u32)>,
) -> Result<Box<dyn VideoDecoder>> {
    let kind = info.kind;
    #[cfg(all(feature = "platform", target_os = "android"))]
    if !info.hardware {
        return Ok(Box::new(android::Decoder::new(kind)?));
    }
    #[cfg(kd_vpx)]
    if !info.hardware && matches!(kind, CodecKind::Vp8 | CodecKind::Vp9) {
        return Ok(Box::new(vpx::Decoder::new(kind, default_threads())?));
    }
    #[cfg(kd_dav1d)]
    if kind == CodecKind::Av1 && !info.hardware {
        #[cfg(all(feature = "platform", target_os = "windows"))]
        if let Ok(decoder) = platform::Decoder::for_presentation(info, _target, _size) {
            return Ok(Box::new(decoder));
        }
        let decoder = dav1d::Decoder::new()?;
        #[cfg(target_os = "windows")]
        let decoder = decoder.with_output_size(_size);
        return Ok(Box::new(decoder));
    }
    #[cfg(all(feature = "platform", target_os = "windows"))]
    if matches!(kind, CodecKind::H264 | CodecKind::H265 | CodecKind::Av1) {
        return Ok(Box::new(platform::Decoder::for_presentation(
            info, _target, _size,
        )?));
    }
    #[cfg(all(feature = "platform", any(target_os = "macos", target_os = "ios")))]
    if matches!(kind, CodecKind::H264 | CodecKind::H265 | CodecKind::Av1) {
        return Ok(Box::new(platform::Decoder::for_presentation(
            info, _target,
        )?));
    }
    Err(Error::UnsupportedCodec(kind))
}
