use crate::{DecodedFrame, Result};

/// Local renderer capabilities. The default decoder API continues to deliver CPU pixels.
#[derive(Clone, Copy, Debug, Default, Eq, PartialEq)]
pub enum DecodeTarget {
    /// Tightly packed I420 in system memory.
    #[default]
    Cpu,
    /// IOSurface-backed BGRA for macOS texture consumers.
    Macos,
    /// DXGI adapter LUID used by the texture registry.
    D3d11(u64),
}

/// Storage actually produced by the decoder for a frame.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum DecodePath {
    Cpu,
    IoSurface,
    D3d11,
}

impl DecodePath {
    /// Name used in video timing diagnostics.
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Cpu => "cpu",
            Self::IoSurface => "iosurface",
            Self::D3d11 => "d3d11",
        }
    }
}

/// Decoded video with either owned I420 pixels or an immutable native surface lease.
pub enum DecoderOutput {
    Cpu(DecodedFrame),
    Native(NativeDecodedFrame),
}

impl DecoderOutput {
    /// Identify the output storage without reading pixel data.
    pub fn path(&self) -> DecodePath {
        match self {
            Self::Cpu(_) => DecodePath::Cpu,
            Self::Native(frame) => match frame.surface {
                #[cfg(all(feature = "platform", target_os = "macos"))]
                DecodedSurface::Macos(_) => DecodePath::IoSurface,
                #[cfg(all(feature = "platform", target_os = "windows"))]
                DecodedSurface::D3d11(_) => DecodePath::D3d11,
            },
        }
    }

    /// Visible width, height and presentation timestamp in microseconds.
    pub fn geometry(&self) -> (u32, u32, i64) {
        match self {
            Self::Cpu(frame) => (frame.width, frame.height, frame.pts),
            Self::Native(frame) => (frame.width, frame.height, frame.pts),
        }
    }

    #[cfg(feature = "platform")]
    pub(crate) fn into_cpu(self) -> Result<DecodedFrame> {
        match self {
            Self::Cpu(frame) => Ok(frame),
            Self::Native(frame) => frame.read_i420(),
        }
    }
}

/// An owned decoder output that can be presented directly or read on demand.
pub struct NativeDecodedFrame {
    /// Visible width in pixels.
    pub width: u32,
    /// Visible height in pixels.
    pub height: u32,
    /// Presentation timestamp in microseconds.
    pub pts: i64,
    /// Immutable native storage kept alive by this frame.
    pub surface: DecodedSurface,
}

/// Platform storage retained for the lifetime of the decoded frame.
pub enum DecodedSurface {
    #[cfg(all(feature = "platform", target_os = "macos"))]
    Macos(crate::platform::MacDecodedSurface),
    #[cfg(all(feature = "platform", target_os = "windows"))]
    D3d11(crate::platform::D3dDecodedSurface),
}

impl NativeDecodedFrame {
    /// Read back tightly packed I420 for CPU consumers of the video stream.
    pub fn read_i420(&self) -> Result<DecodedFrame> {
        match self.surface {
            #[cfg(all(feature = "platform", target_os = "macos"))]
            DecodedSurface::Macos(ref surface) => surface.read_i420(self.pts),
            #[cfg(all(feature = "platform", target_os = "windows"))]
            DecodedSurface::D3d11(ref surface) => surface.read_i420(self.pts),
        }
    }

    /// Read back tightly packed BGRA for CPU texture submission.
    pub fn read_bgra(&self) -> Result<Vec<u8>> {
        match self.surface {
            #[cfg(all(feature = "platform", target_os = "macos"))]
            DecodedSurface::Macos(ref surface) => surface.read_bgra(),
            #[cfg(all(feature = "platform", target_os = "windows"))]
            DecodedSurface::D3d11(ref surface) => surface.read_bgra(),
        }
    }
}

#[cfg(feature = "platform")]
pub(crate) fn decode_cpu(
    decoder: &mut impl crate::VideoDecoder,
    packet: &crate::EncodedPacket,
) -> Result<Option<DecodedFrame>> {
    decoder
        .decode_for_presentation(packet)?
        .map(DecoderOutput::into_cpu)
        .transpose()
}

#[cfg(any(
    all(target_os = "windows", any(feature = "platform", kd_dav1d)),
    all(test, feature = "platform", target_os = "macos")
))]
pub(crate) fn crop_decoder_padding(
    decoded: (u32, u32),
    expected: Option<(u32, u32)>,
) -> (u32, u32) {
    const MAX_PADDING: u32 = 16;
    expected
        .filter(|&(width, height)| {
            matches!(decoded.0.checked_sub(width), Some(0..=MAX_PADDING))
                && matches!(decoded.1.checked_sub(height), Some(0..=MAX_PADDING))
        })
        .unwrap_or(decoded)
}
