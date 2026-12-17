use std::{
    sync::{
        Arc, Weak,
        atomic::{AtomicBool, Ordering},
    },
    time::Instant,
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
    #[cfg(feature = "audio")]
    audio: Arc<super::super::features::SharedCastAudio>,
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
        let (started, ready) = watch::channel(false);
        let task = tokio::task::spawn_local(async move {
            let result = produce(
                capture,
                display,
                window,
                encoders,
                codec,
                (&sink, &requested, &started),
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
) -> Result<()> {
    let options = CaptureOptions {
        target_fps: FPS,
        ..Default::default()
    };
    let codec_kind = codec_kind(codec)?;
    let mut frames = match window {
        Some(window) => capture.start_window(window, options)?,
        None => capture.start(&display, options)?,
    };
    frames.set_demand(FrameDemand {
        target_fps: FPS,
        accepts_native: true,
    });
    let start = Instant::now();
    let mut dimensions = (0, 0);
    let mut encoder: Option<SessionCodec<(Box<dyn VideoEncoder>, bool)>> = None;
    let mut pts = 0_i64;
    while let Some(frame) = frames.recv().await {
        let size = (frame.width, frame.height);
        if size != dimensions {
            encoder.take();
            let config = EncoderConfig {
                width: size.0,
                height: size.1,
                bitrate_kbps: 8_000,
                framerate: FPS,
                text_content: true,
                ..Default::default()
            };
            let instance = encoders.create_async(codec_kind, config).await?;
            let accepts_native = instance.supports_native_frames();
            frames.set_demand(FrameDemand {
                target_fps: FPS,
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
        let force = keyframe.swap(false, Ordering::Relaxed);
        let (output, accepts_native) = encoder
            .as_mut()
            .expect("matching encoder geometry")
            .submit("encode cast video", move |(encoder, accepts_native)| {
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
        frames.set_demand(FrameDemand {
            target_fps: FPS,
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

    pub(in crate::runtime) async fn serve(&self, session: &SecureSession) -> Result<()> {
        let (mut sender, mut _receiver) = session.open_channel(ChannelKind::Video).await?;
        let mut packets = self.0.packets.subscribe();
        let mut producer = self.0.ready.clone();
        let mut need_keyframe = true;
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
                    self.request_keyframe();
                    continue;
                }
                Err(broadcast::error::RecvError::Closed) => return Err(Error::Closed),
            };
            let keyframe = packet.keyframe;
            let message = message(Payload::VideoFrame(packet));
            let sent = if self.0.task.is_none() {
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
