use std::{
    sync::{
        Arc, Mutex, Weak,
        atomic::{AtomicBool, AtomicU32, Ordering},
    },
    time::{Duration, Instant},
};

use kd_capture::{CaptureOptions, Capturer, FrameDemand, WindowTarget};
use kd_codec::{EncoderConfig, VideoEncoder};
use kd_proto::v1::{Codec, VideoFrame, session_message::Payload};
use tokio::{
    sync::{broadcast, watch},
    task::AbortHandle,
};

use super::super::{
    EncoderFactory, SecureSession, codec_kind,
    codec_worker::{SessionCodec, codec_timeout},
    encode_capture_frame, message,
};
use crate::{Error, Result, core::ChannelKind};

const FPS: u32 = if cfg!(target_os = "android") { 15 } else { 30 };

struct Shared {
    packets: broadcast::Sender<VideoFrame>,
    keyframe: Arc<AtomicBool>,
    task: Option<AbortHandle>,
    ready: watch::Receiver<bool>,
    rates: Arc<CastRates>,
    #[cfg(feature = "audio")]
    audio: Arc<super::super::features::SharedCastAudio>,
}

#[derive(Default)]
struct CastRates(Mutex<Vec<Weak<AtomicU32>>>);

impl CastRates {
    fn target(&self) -> Option<u32> {
        let mut requests = self.0.lock().expect("cast rates poisoned");
        let mut target = None;
        requests.retain(|request| {
            if let Some(request) = request.upgrade() {
                let fps = request.load(Ordering::Relaxed);
                if fps != 0 {
                    target = Some(target.map_or(fps, |current: u32| current.min(fps)));
                }
                true
            } else {
                false
            }
        });
        target
    }
}

#[cfg(test)]
#[test]
fn cast_rate_is_limited_by_the_slowest_active_mobile_viewer() {
    let fast = Arc::new(AtomicU32::new(120));
    let slow = Arc::new(AtomicU32::new(60));
    let unused = Arc::new(AtomicU32::new(0));
    let rates = CastRates(Mutex::new(
        [&fast, &slow, &unused].map(Arc::downgrade).to_vec(),
    ));
    assert_eq!(rates.target(), Some(60));
    slow.store(34, Ordering::Relaxed);
    assert_eq!(rates.target(), Some(34));
    drop(slow);
    assert_eq!(rates.target(), Some(120));
    drop(fast);
    assert_eq!(rates.target(), None);
}

impl Drop for Shared {
    fn drop(&mut self) {
        if let Some(task) = &self.task {
            task.abort();
        }
    }
}

/// A producer shared by the cast sessions showing one source.
#[derive(Clone)]
pub struct CastVideo(Arc<Shared>);

/// Cached reference that lets capture and encoding stop when the last cast closes.
#[derive(Default)]
pub struct CastVideoSource(Weak<Shared>);

impl CastVideoSource {
    /// Returns the existing live producer, if any.
    pub fn video(&self) -> Option<CastVideo> {
        self.0
            .upgrade()
            .filter(|video| video.task.as_ref().is_some_and(|task| !task.is_finished()))
            .map(CastVideo)
    }

    /// Opens a single capture and starts producing packets for independent receivers.
    pub fn start(
        &mut self,
        capture: Box<dyn Capturer>,
        display: String,
        window: Option<WindowTarget>,
        encoders: Box<dyn EncoderFactory>,
        codec: Codec,
    ) -> CastVideo {
        let (packets, _) = broadcast::channel(8);
        let keyframe = Arc::new(AtomicBool::new(true));
        let sink = packets.clone();
        let requested = keyframe.clone();
        let rates = Arc::new(CastRates::default());
        let requested_rates = rates.clone();
        let (started, ready) = watch::channel(false);
        let task = tokio::task::spawn_local(async move {
            let result = produce(
                capture,
                display,
                window,
                encoders,
                codec,
                (&sink, &requested, &started),
                &requested_rates,
            )
            .await;
            if let Err(error) = result {
                tracing::debug!(%error, "cast media producer stopped");
            }
        });
        let video = Arc::new(Shared {
            packets,
            keyframe,
            task: Some(task.abort_handle()),
            ready,
            rates,
            #[cfg(feature = "audio")]
            audio: Arc::default(),
        });
        self.0 = Arc::downgrade(&video);
        CastVideo(video)
    }
}

async fn produce(
    mut capture: Box<dyn Capturer>,
    display: String,
    window: Option<WindowTarget>,
    encoders: Box<dyn EncoderFactory>,
    codec: Codec,
    (packets, keyframe, ready): (
        &broadcast::Sender<VideoFrame>,
        &AtomicBool,
        &watch::Sender<bool>,
    ),
    rates: &CastRates,
) -> Result<()> {
    let codec_kind = codec_kind(codec)?;
    let start_capture = |capture: &mut dyn Capturer, target_fps| {
        let options = CaptureOptions {
            target_fps,
            ..Default::default()
        };
        match window {
            Some(window) => capture.start_window(window, options),
            None => capture.start(&display, options),
        }
    };
    let mut frames = start_capture(&mut *capture, FPS)?;
    frames.set_demand(FrameDemand {
        target_fps: FPS,
        accepts_native: true,
    });
    let start = Instant::now();
    let mut dimensions = (0, 0);
    let mut encoder: Option<SessionCodec<(Box<dyn VideoEncoder>, bool)>> = None;
    let mut pts = 0_i64;
    let mut last_frame = None;
    let mut high_rate_capture = false;
    let mut encoder_fps = FPS;
    let mut accepts_native = true;
    while let Some(frame) = frames.recv().await {
        let requested = rates.target();
        if requested.is_some() != high_rate_capture {
            high_rate_capture = requested.is_some();
            // The native capture configuration establishes the upper limit.
            // Demand below it controls pacing without reopening on feedback.
            drop(encoder.take());
            let ceiling = if high_rate_capture { 120 } else { FPS };
            frames = match start_capture(&mut *capture, ceiling) {
                Ok(frames) => frames,
                Err(error) if high_rate_capture => {
                    tracing::debug!(%error, "cast capture using its default frame rate");
                    start_capture(&mut *capture, FPS)?
                }
                Err(error) => return Err(error.into()),
            };
            accepts_native = true;
            frames.set_demand(FrameDemand {
                target_fps: requested.unwrap_or(FPS),
                accepts_native: true,
            });
            dimensions = (0, 0);
            last_frame = None;
            continue;
        }
        let fps = requested.unwrap_or(FPS);
        let timestamp = frame.timestamp;
        if requested.is_some()
            && last_frame.is_some_and(|last| {
                timestamp.saturating_duration_since(last) + Duration::from_micros(500)
                    < Duration::from_secs(1) / fps
            })
        {
            frames.set_demand(FrameDemand {
                target_fps: fps,
                accepts_native,
            });
            continue;
        }
        let size = (frame.width, frame.height);
        let configured_fps = if high_rate_capture
            && cfg!(windows)
            && super::super::media::hardware_encoder_codec(codec)
        {
            120
        } else {
            fps
        };
        if size != dimensions {
            encoder.take();
            let config = EncoderConfig {
                width: size.0,
                height: size.1,
                bitrate_kbps: 8_000,
                framerate: configured_fps,
                text_content: true,
                ..Default::default()
            };
            let instance = encoders.create_async(codec_kind, config).await?;
            #[cfg(target_os = "macos")]
            let mut instance = instance;
            #[cfg(target_os = "macos")]
            if high_rate_capture && let Err(error) = instance.set_game_mode(true) {
                tracing::debug!(%error, "cast encoder kept its default rate control");
            }
            accepts_native = instance.supports_native_frames();
            encoder_fps = configured_fps;
            frames.set_demand(FrameDemand {
                target_fps: fps,
                accepts_native,
            });
            let (worker, ()) = SessionCodec::start(
                "start cast video encoder",
                codec_timeout(codec_kind),
                move || Ok(((instance, accepts_native), ())),
            )
            .await?;
            encoder = Some(worker);
            dimensions = size;
            keyframe.store(true, Ordering::Relaxed);
        }
        pts = (frame.timestamp.saturating_duration_since(start).as_micros() as i64).max(pts + 1);
        last_frame = Some(timestamp);
        let force = keyframe.swap(false, Ordering::Relaxed);
        let new_rate = (encoder_fps != configured_fps).then_some(configured_fps);
        encoder_fps = configured_fps;
        let (output, native) = encoder
            .as_mut()
            .expect("matching encoder geometry")
            .submit("encode cast video", move |(encoder, accepts_native)| {
                if let Some(fps) = new_rate
                    && let Err(error) = encoder.set_framerate(fps)
                {
                    tracing::debug!(%error, fps, "cast encoder could not change its frame rate");
                }
                if force {
                    encoder.request_keyframe();
                }
                let (packets, _) = encode_capture_frame(
                    &mut **encoder,
                    &frame,
                    pts,
                    force,
                    false,
                    accepts_native,
                )?;
                Ok::<_, Error>((packets, *accepts_native))
            })
            .await??;
        accepts_native = native;
        frames.set_demand(FrameDemand {
            target_fps: fps,
            accepts_native,
        });
        for packet in output {
            if packet.keyframe {
                ready.send_if_modified(|ready| {
                    let changed = !*ready;
                    *ready = true;
                    changed
                });
            }
            let _ = packets.send(VideoFrame {
                display_id: 1,
                codec: codec as i32,
                keyframe: packet.keyframe,
                pts_us: packet.pts.max(0) as u64,
                width: size.0,
                height: size.1,
                data: packet.data,
                ..Default::default()
            });
        }
    }
    Ok(())
}

/// Input for a cast whose capture and encoder run outside the session.
pub struct CastVideoInput {
    packets: broadcast::Sender<VideoFrame>,
    keyframe: Arc<AtomicBool>,
    ready: watch::Sender<bool>,
}

impl CastVideoInput {
    /// Consumes a keyframe request from the network writer or a new viewer.
    pub fn take_keyframe_request(&self) -> bool {
        self.keyframe.swap(false, Ordering::Relaxed)
    }

    /// Replaces the pending access unit without waiting on network I/O.
    pub fn send(&self, frame: VideoFrame) {
        if frame.keyframe {
            self.ready.send_if_modified(|ready| {
                let changed = !*ready;
                *ready = true;
                changed
            });
        }
        let _ = self.packets.send(frame);
    }
}

impl CastVideo {
    /// Creates a single-slot encoded feed for an application-owned capture.
    pub fn encoded() -> (Self, CastVideoInput) {
        let (packets, _) = broadcast::channel(1);
        let keyframe = Arc::new(AtomicBool::new(true));
        let (started, ready) = watch::channel(false);
        let input = CastVideoInput {
            packets: packets.clone(),
            keyframe: keyframe.clone(),
            ready: started,
        };
        let video = Self(Arc::new(Shared {
            packets,
            keyframe,
            task: None,
            ready,
            rates: Arc::default(),
            #[cfg(feature = "audio")]
            audio: Arc::default(),
        }));
        (video, input)
    }

    /// Waits for an encoded keyframe or fails when the producer cannot start.
    pub async fn wait_ready(&self) -> Result<()> {
        let mut ready = self.0.ready.clone();
        tokio::time::timeout(
            std::time::Duration::from_secs(15),
            ready.wait_for(|ready| *ready),
        )
        .await
        .map_err(|_| Error::Timeout)?
        .map_err(|_| Error::Closed)?;
        Ok(())
    }

    #[cfg(feature = "audio")]
    pub(in crate::runtime) fn audio(&self) -> Arc<super::super::features::SharedCastAudio> {
        self.0.audio.clone()
    }

    pub(in crate::runtime) fn request_keyframe(&self) {
        self.0.keyframe.store(true, Ordering::Relaxed);
    }

    pub(in crate::runtime) fn rate_request(&self) -> Arc<AtomicU32> {
        let request = Arc::new(AtomicU32::new(0));
        self.0
            .rates
            .0
            .lock()
            .expect("cast rates poisoned")
            .push(Arc::downgrade(&request));
        request
    }

    pub(in crate::runtime) async fn serve(&self, session: &SecureSession) -> Result<()> {
        let (mut sender, mut _receiver) = session.open_channel(ChannelKind::Video).await?;
        let mut packets = self.0.packets.subscribe();
        let mut producer = self.0.ready.clone();
        let mut need_keyframe = true;
        let low_latency = session.ready().is_some_and(|ready| {
            ready.negotiated.game_mode
                && matches!(
                    ready.peer_platform,
                    kd_proto::v1::Platform::Android | kd_proto::v1::Platform::Ios
                )
        });
        self.request_keyframe();
        loop {
            let packet = tokio::select! {
                packet = packets.recv() => packet,
                result = producer.changed() => {
                    result.map_err(|_| Error::Closed)?;
                    continue;
                }
            };
            let packet = match packet {
                Ok(packet) if need_keyframe && !packet.keyframe => continue,
                Ok(packet) => packet,
                Err(broadcast::error::RecvError::Lagged(_)) => {
                    need_keyframe = true;
                    if low_latency {
                        packets = packets.resubscribe();
                    }
                    self.request_keyframe();
                    continue;
                }
                Err(broadcast::error::RecvError::Closed) => return Err(Error::Closed),
            };
            let keyframe = packet.keyframe;
            let message = message(Payload::VideoFrame(packet));
            let sent = if self.0.task.is_none() || low_latency {
                // Leave the latest-frame slot available while one access unit
                // is in flight. Lag recovery requests an independent frame.
                sender.send_wait(message).await
            } else {
                sender.try_send(message)
            };
            match sent {
                Ok(()) => need_keyframe = false,
                Err(Error::QueueFull) => {
                    if !need_keyframe || keyframe {
                        self.request_keyframe();
                    }
                    need_keyframe = true;
                }
                Err(Error::Closed | Error::ChannelReplaced)
                    if session.end() == super::super::SessionEnd::Open =>
                {
                    (sender, _receiver) = session.open_channel(ChannelKind::Video).await?;
                    need_keyframe = true;
                    self.request_keyframe();
                }
                Err(error) => return Err(error),
            }
        }
    }
}
