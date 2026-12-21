//! Fixed 48 kHz stereo, 20 ms Opus audio with bounded native queues.

use crate::{Error, Result};
use cpal::traits::{DeviceTrait, HostTrait, StreamTrait};
use std::{
    collections::VecDeque,
    sync::{Arc, Mutex, mpsc},
    time::Duration,
};
use tokio::sync::mpsc as async_mpsc;

/// Interleaved samples in one 20 ms stereo frame.
pub const FRAME_SAMPLES: usize = 1920;
/// Bounded Opus packet size for stereo streams.
pub const MAX_PACKET: usize = 1275;

/// A running capture stream. Dropping it stops the native worker.
pub struct Capture {
    /// Complete frames; overflow drops new frames instead of growing latency.
    pub frames: async_mpsc::Receiver<Vec<f32>>,
    _worker: Option<Worker>,
}
impl Capture {
    /// Supplies an application-owned capture source, including deterministic test audio.
    pub fn from_receiver(frames: async_mpsc::Receiver<Vec<f32>>) -> Self {
        Self {
            frames,
            _worker: None,
        }
    }
}

/// A playback sink. Implementations keep at most a small amount of queued audio.
pub trait Playback: Send + Sync {
    /// Queues one stereo frame at the fixed wire rate.
    fn push(&self, samples: &[f32]) -> Result<()>;
}
/// Native audio factory, replaceable by applications and tests.
pub trait AudioBackend: Send + Sync {
    /// Captures system output, never the microphone.
    fn capture(&self) -> Result<Capture>;
    /// Opens the default output for decoded stereo playback.
    fn playback(&self) -> Result<Box<dyn Playback>>;
}
/// Default operating-system backend.
#[derive(Default)]
pub struct NativeAudio;

struct Worker {
    stop: mpsc::Sender<()>,
}
impl Drop for Worker {
    fn drop(&mut self) {
        let _ = self.stop.send(());
    }
}
fn worker<F, T>(start: F) -> Result<(Worker, T)>
where
    F: FnOnce() -> Result<(T, Box<dyn std::any::Any>)> + Send + 'static,
    T: Send + 'static,
{
    let (ready, result) = mpsc::sync_channel(1);
    let (stop, stopped) = mpsc::channel();
    std::thread::Builder::new()
        .name("audio-device".into())
        .spawn(move || match start() {
            Ok((value, resource)) => {
                if ready.send(Ok(value)).is_ok() {
                    let _ = stopped.recv();
                }
                drop(resource);
            }
            Err(error) => {
                let _ = ready.send(Err(error));
            }
        })?;
    let value = result
        .recv_timeout(Duration::from_secs(15))
        .map_err(|_| Error::Platform("audio device initialization timed out".into()))??;
    Ok((Worker { stop }, value))
}

/// Encodes one validated fixed-format frame without bundling a second codec implementation.
pub fn encoder() -> Result<opus::Encoder> {
    let mut encoder = opus::Encoder::new(48000, opus::Channels::Stereo, opus::Application::Audio)?;
    encoder.set_bitrate(opus::Bitrate::Bits(96000))?;
    Ok(encoder)
}
/// Creates a decoder for the fixed wire format.
pub fn decoder() -> Result<opus::Decoder> {
    Ok(opus::Decoder::new(48000, opus::Channels::Stereo)?)
}
/// Encodes exactly 20 ms of PCM.
pub fn encode(encoder: &mut opus::Encoder, samples: &[f32]) -> Result<Vec<u8>> {
    if samples.len() != FRAME_SAMPLES || samples.iter().any(|x| !x.is_finite()) {
        return Err(Error::Invalid("audio frame"));
    }
    Ok(encoder.encode_vec_float(samples, MAX_PACKET)?)
}
/// Decodes exactly 20 ms, rejecting packets with a different duration.
pub fn decode(decoder: &mut opus::Decoder, packet: &[u8]) -> Result<Vec<f32>> {
    if packet.is_empty() || packet.len() > MAX_PACKET {
        return Err(Error::Invalid("Opus packet size"));
    }
    let mut pcm = vec![0.0; FRAME_SAMPLES];
    if decoder.decode_float(packet, &mut pcm, false)? != FRAME_SAMPLES / 2 {
        return Err(Error::Invalid("Opus packet duration"));
    }
    Ok(pcm)
}

// Streaming conversion preserves the phase across callbacks and bounds memory.
#[cfg(any(windows, target_os = "linux", target_os = "macos", test))]
pub(crate) struct Framer {
    rate: u32,
    channels: usize,
    phase: u64,
    pending: Vec<f32>,
    send: async_mpsc::Sender<Vec<f32>>,
}
#[cfg(any(windows, target_os = "linux", target_os = "macos", test))]
impl Framer {
    pub(crate) fn new(rate: u32, channels: usize, send: async_mpsc::Sender<Vec<f32>>) -> Self {
        Self {
            rate,
            channels,
            phase: 0,
            pending: Vec::with_capacity(FRAME_SAMPLES),
            send,
        }
    }
    pub(crate) fn push(&mut self, pcm: &[f32]) {
        for frame in pcm.chunks_exact(self.channels) {
            self.phase += 48000;
            while self.phase >= u64::from(self.rate) {
                self.phase -= u64::from(self.rate);
                self.pending
                    .extend_from_slice(&[frame[0], frame[if self.channels > 1 { 1 } else { 0 }]]);
                if self.pending.len() == FRAME_SAMPLES {
                    let frame =
                        std::mem::replace(&mut self.pending, Vec::with_capacity(FRAME_SAMPLES));
                    let _ = self.send.try_send(frame);
                }
            }
        }
    }
}

impl AudioBackend for NativeAudio {
    fn capture(&self) -> Result<Capture> {
        let (send, frames) = async_mpsc::channel(3);
        let (worker, ()) = worker(move || {
            #[cfg(target_os = "macos")]
            {
                Ok(((), Box::new(macos::start(send)?) as Box<dyn std::any::Any>))
            }
            #[cfg(windows)]
            {
                let device = cpal::default_host()
                    .default_output_device()
                    .ok_or(Error::Unsupported("no WASAPI output device"))?;
                let config = device.default_output_config().map_err(platform)?;
                let mut framer =
                    Framer::new(config.sample_rate().0, config.channels() as usize, send);
                // CPAL uses AUDCLNT_STREAMFLAGS_LOOPBACK for input on a WASAPI output device.
                let stream = match config.sample_format() {
                    cpal::SampleFormat::F32 => device.build_input_stream(
                        &config.into(),
                        move |data: &[f32], _| framer.push(data),
                        log_error,
                        None,
                    ),
                    cpal::SampleFormat::I16 => device.build_input_stream(
                        &config.into(),
                        move |data: &[i16], _| {
                            framer
                                .push(&data.iter().map(|x| *x as f32 / 32768.0).collect::<Vec<_>>())
                        },
                        log_error,
                        None,
                    ),
                    _ => return Err(Error::Unsupported("WASAPI mix format")),
                }
                .map_err(platform)?;
                stream.play().map_err(platform)?;
                Ok(((), Box::new(stream) as Box<dyn std::any::Any>))
            }
            #[cfg(target_os = "linux")]
            {
                Ok(((), linux::start(send)?))
            }
            #[cfg(not(any(windows, target_os = "macos", target_os = "linux")))]
            {
                let _ = send;
                Err(Error::Unsupported("system audio capture"))
            }
        })?;
        Ok(Capture {
            frames,
            _worker: Some(worker),
        })
    }
    fn playback(&self) -> Result<Box<dyn Playback>> {
        #[cfg(target_os = "linux")]
        linux::ensure_playback_available()?;

        let queue = Arc::new(Mutex::new(VecDeque::<f32>::new()));
        let input = queue.clone();
        let (worker, ()) = worker(move || {
            let device = cpal::default_host()
                .default_output_device()
                .ok_or(Error::Unsupported("no output device"))?;
            let config = device.default_output_config().map_err(platform)?;
            let rate = config.sample_rate().0;
            let channels = config.channels() as usize;
            let mut phase = 0u64;
            let mut current = [0.0f32; 2];
            let mut fill = move |out: &mut [f32]| {
                let mut queue = input.lock().expect("audio queue poisoned");
                for frame in out.chunks_exact_mut(channels) {
                    phase += 48000;
                    while phase >= u64::from(rate) {
                        phase -= u64::from(rate);
                        current = [
                            queue.pop_front().unwrap_or(0.0),
                            queue.pop_front().unwrap_or(0.0),
                        ];
                    }
                    for (i, sample) in frame.iter_mut().enumerate() {
                        *sample = current[i.min(1)];
                    }
                }
            };
            let stream = match config.sample_format() {
                cpal::SampleFormat::F32 => device.build_output_stream(
                    &config.into(),
                    move |data: &mut [f32], _| fill(data),
                    log_error,
                    None,
                ),
                cpal::SampleFormat::I16 => device.build_output_stream(
                    &config.into(),
                    move |data: &mut [i16], _| {
                        let mut pcm = vec![0.0; data.len()];
                        fill(&mut pcm);
                        for (out, value) in data.iter_mut().zip(pcm) {
                            *out = (value.clamp(-1.0, 1.0) * 32767.0) as i16;
                        }
                    },
                    log_error,
                    None,
                ),
                _ => return Err(Error::Unsupported("output sample format")),
            }
            .map_err(platform)?;
            stream.play().map_err(platform)?;
            Ok(((), Box::new(stream) as Box<dyn std::any::Any>))
        })?;
        Ok(Box::new(Player {
            queue,
            _worker: worker,
        }))
    }
}
fn platform(error: impl std::fmt::Display) -> Error {
    Error::Platform(error.to_string())
}
fn log_error(error: cpal::StreamError) {
    tracing::warn!(%error, "audio device stopped");
}
struct Player {
    queue: Arc<Mutex<VecDeque<f32>>>,
    _worker: Worker,
}
impl Playback for Player {
    fn push(&self, samples: &[f32]) -> Result<()> {
        let mut queue = self.queue.lock().expect("audio queue poisoned");
        if queue.len() >= 3 * FRAME_SAMPLES {
            queue.clear();
        }
        queue.extend(samples.iter().copied());
        Ok(())
    }
}

#[cfg(target_os = "linux")]
#[path = "audio_linux.rs"]
mod linux;
#[cfg(target_os = "macos")]
#[path = "audio_macos.rs"]
mod macos;

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn opus_roundtrip_and_untrusted_packets() {
        let mut encoder = encoder().unwrap();
        let pcm: Vec<_> = (0..FRAME_SAMPLES)
            .map(|i| ((i / 2) as f32 * 0.0576).sin() * 0.3)
            .collect();
        let packet = encode(&mut encoder, &pcm).unwrap();
        let mut decoder = opus::Decoder::new(48000, opus::Channels::Stereo).unwrap();
        let decoded = decode(&mut decoder, &packet).unwrap();
        assert_eq!(decoded.len(), FRAME_SAMPLES);
        assert!(decoded.iter().any(|x| x.abs() > 0.1));
        assert!(decode(&mut decoder, &[]).is_err());
        assert!(decode(&mut decoder, &[0; MAX_PACKET + 1]).is_err());
        assert!(encode(&mut encoder, &[f32::NAN; FRAME_SAMPLES]).is_err());
    }
    #[test]
    fn resampling_and_overflow_are_bounded() {
        let (tx, mut rx) = async_mpsc::channel(2);
        let mut framer = Framer::new(44100, 1, tx);
        framer.push(&vec![0.25; 44100]);
        assert_eq!(rx.try_recv().unwrap(), vec![0.25; FRAME_SAMPLES]);
        assert!(rx.try_recv().is_ok());
        assert!(rx.try_recv().is_err());
        assert!(framer.pending.len() < FRAME_SAMPLES);
    }
}
