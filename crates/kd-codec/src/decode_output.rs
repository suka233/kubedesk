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

/// Decoded video with either owned I420 pixels or an immutable native surface lease.
pub enum DecoderOutput {
    Cpu(DecodedFrame),
    Native(NativeDecodedFrame),
}

impl DecoderOutput {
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
            DecodedSurface::D3d11(ref surface) => {
                crate::i420_to_bgra(&surface.read_i420(self.pts)?.as_raw())
            }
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
