//! Mono microphone audio for a consented call. System audio uses its own backend.

use crate::{Error, Result};
use serde::{Deserialize, Serialize};
use tokio::sync::mpsc;

pub use opus::{Decoder, Encoder};

/// Audio samples per second on the wire.
pub const SAMPLE_RATE: u32 = 48_000;
/// Mono samples in one 20 ms frame.
pub const FRAME_SAMPLES: usize = 960;
/// Duration of one frame on the sender's media timeline.
pub const FRAME_US: u64 = 20_000;
/// Maximum size of a single Opus frame.
pub const MAX_PACKET: usize = 1275;

/// Whether a group voice frame contains enough energy to transmit.
pub fn audible(samples: &[f32]) -> bool {
    samples.iter().map(|sample| sample * sample).sum::<f32>()
        > 0.004_f32.powi(2) * samples.len() as f32
}

/// The local OS microphone authorization, queried without opening a device.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum MicrophonePermission {
    /// Capture is authorized.
    Granted,
    /// The system has not presented its permission request yet.
    NotDetermined,
    /// Microphone access is disabled for the application or system.
    Denied,
    /// The operating system will determine access when opening the device.
    Unknown,
    /// No microphone backend is available.
    Unsupported,
}

impl MicrophonePermission {
    /// Checks whether a consented call can attempt to open a microphone.
    pub fn check(self) -> Result<()> {
        match self {
            Self::Granted | Self::Unknown => Ok(()),
            Self::NotDetermined | Self::Denied => Err(Error::MicrophonePermission),
            Self::Unsupported => Err(Error::Unsupported("voice microphone")),
        }
    }
}

/// One capture frame. Its sequence advances even if the capture queue is full.
pub struct Frame {
    /// Zero-based frame index on this source's media timeline.
    pub sequence: u64,
    /// Exactly 960 finite, normalized mono samples.
    pub samples: Vec<f32>,
}

/// Playback for one call. Dropping this also releases any owned voice devices.
pub trait VoicePlayback: Send {
    /// Enqueues a decoded frame without waiting for the audio device.
    fn push(&mut self, samples: &[f32]) -> Result<()>;
}

/// Bidirectional PCM resources owned by one active call.
pub struct VoiceIo {
    /// Bounded device-independent source of 20 ms frames.
    pub capture: mpsc::Receiver<Frame>,
    /// Sink and lifetime of the audio device.
    pub playback: Box<dyn VoicePlayback>,
}

/// Injectable full-duplex audio, including a platform adapter or file source.
#[async_trait::async_trait]
pub trait VoiceBackend: Send + Sync {
    /// Checks the operating system's permission without starting a stream.
    async fn microphone_permission(&self) -> Result<MicrophonePermission>;
    /// Runs the platform's permission request in response to a local user action.
    async fn request_microphone(&self) -> Result<MicrophonePermission> {
        self.microphone_permission().await
    }
    /// Opens one call's capture and playback after both parties consent.
    async fn open(&self) -> Result<VoiceIo>;
}

/// The current process's desktop or Apple mobile voice devices.
pub struct NativeVoice;

#[async_trait::async_trait]
impl VoiceBackend for NativeVoice {
    async fn microphone_permission(&self) -> Result<MicrophonePermission> {
        #[cfg(any(windows, target_os = "macos", target_os = "ios"))]
        {
            tokio::task::spawn_blocking(platform::permission)
                .await
                .map_err(|error| Error::Platform(error.to_string()))
        }
        #[cfg(not(any(windows, target_os = "macos", target_os = "ios")))]
        Ok(MicrophonePermission::Unsupported)
    }

    #[cfg(any(target_os = "macos", target_os = "ios"))]
    async fn request_microphone(&self) -> Result<MicrophonePermission> {
        platform::request().await
    }

    async fn open(&self) -> Result<VoiceIo> {
        #[cfg(any(windows, target_os = "macos", target_os = "ios"))]
        {
            tokio::task::spawn_blocking(platform::open)
                .await
                .map_err(|error| Error::Platform(error.to_string()))?
        }
        #[cfg(not(any(windows, target_os = "macos", target_os = "ios")))]
        Err(Error::Unsupported("native voice devices"))
    }
}

/// A microphone encoder configured independently of remote system audio.
pub fn encoder() -> Result<opus::Encoder> {
    let mut encoder =
        opus::Encoder::new(SAMPLE_RATE, opus::Channels::Mono, opus::Application::Voip)?;
    encoder.set_bitrate(opus::Bitrate::Bits(32_000))?;
    Ok(encoder)
}

/// A mono voice decoder with packet loss concealment.
pub fn decoder() -> Result<opus::Decoder> {
    Ok(opus::Decoder::new(SAMPLE_RATE, opus::Channels::Mono)?)
}

/// Encodes a complete voice frame.
pub fn encode(encoder: &mut opus::Encoder, samples: &[f32]) -> Result<Vec<u8>> {
    if samples.len() != FRAME_SAMPLES || samples.iter().any(|sample| !sample.is_finite()) {
        return Err(Error::Invalid("voice frame"));
    }
    Ok(encoder.encode_vec_float(samples, MAX_PACKET)?)
}

/// Decodes a complete voice packet or asks Opus to conceal one missing frame.
pub fn decode(decoder: &mut opus::Decoder, packet: Option<&[u8]>) -> Result<[f32; FRAME_SAMPLES]> {
    if let Some(packet) = packet
        && (packet.is_empty()
            || packet.len() > MAX_PACKET
            || opus::packet::get_nb_channels(packet)? != opus::Channels::Mono
            || opus::packet::get_nb_samples(packet, SAMPLE_RATE)? != FRAME_SAMPLES)
    {
        return Err(Error::Invalid("voice packet"));
    }
    let mut pcm = [0.0; FRAME_SAMPLES];
    if decoder.decode_float(packet.unwrap_or_default(), &mut pcm, false)? != FRAME_SAMPLES {
        return Err(Error::Invalid("voice packet duration"));
    }
    Ok(pcm)
}

#[cfg(any(windows, target_os = "macos", target_os = "ios"))]
mod device;
#[cfg(any(target_os = "macos", target_os = "ios"))]
#[path = "voice/apple.rs"]
mod platform;

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn mono_20_ms_opus_can_conceal_a_missing_packet() {
        let samples: Vec<_> = (0..FRAME_SAMPLES)
            .map(|i| (i as f32 * 0.0576).sin() * 0.3)
            .collect();
        let mut encoder = encoder().unwrap();
        let mut decoder = decoder().unwrap();
        let packet = encode(&mut encoder, &samples).unwrap();
        let decoded = decode(&mut decoder, Some(&packet)).unwrap();
        assert!(decoded.iter().any(|sample| sample.abs() > 0.1));
        let concealment = decode(&mut decoder, None).unwrap();
        assert!(concealment.iter().all(|sample| sample.is_finite()));
        assert!(concealment.iter().any(|sample| sample.abs() > 0.01));
        let short = encoder
            .encode_vec_float(&samples[..FRAME_SAMPLES / 2], MAX_PACKET)
            .unwrap();
        assert!(decode(&mut decoder, Some(&short)).is_err());
        assert!(decode(&mut decoder, Some(&[])).is_err());
    }
}
#[cfg(windows)]
#[path = "voice/windows.rs"]
mod platform;
