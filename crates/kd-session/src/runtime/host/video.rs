use std::time::{Duration, Instant};

use futures::future::BoxFuture;
use kd_capture::Frame;
use kd_codec::{EncodedPacket, VideoEncoder};
use kd_proto::v1::{VideoEncodeStages, VideoFrameTiming};

use super::super::{
    capture_frame, codec_worker::SessionCodec, diagnostics::Timing, secure::PopupVideoTiming,
    video_timing::clock_us,
};
use super::CONGESTION_INTERVAL;
use crate::{Error, Result};

type Reply<T> = BoxFuture<'static, kd_codec::Result<T>>;

enum EncoderWork {
    Frame {
        started: Instant,
        reply: Reply<(Duration, Result<EncodedFrame>)>,
    },
    Rate(Reply<kd_codec::Result<()>>),
}

pub(super) enum VideoEvent {
    AppViewCaptureDelayed,
    Captured(Option<(Frame, bool)>),
    Encoded(Result<EncodedFrame>),
    Rate(kd_codec::Result<()>),
}

pub(super) struct EncodedFrame {
    pub(super) generation: u64,
    pub(super) pts: i64,
    #[cfg(feature = "recording")]
    pub(super) timestamp: Instant,
    pub(super) packets: Vec<EncodedPacket>,
    pub(super) popup: Option<PopupVideoTiming>,
    pub(super) timing: Option<VideoFrameTiming>,
    pub(super) completed: Instant,
}

pub(super) struct CaptureEncoder {
    codec: SessionCodec<Box<dyn VideoEncoder>>,
    pending: Option<EncoderWork>,
    next_rate: Option<(u32, u32)>,
    rate: (u32, u32),
    load: EncodeLoad,
}

impl CaptureEncoder {
    pub(super) fn new(codec: SessionCodec<Box<dyn VideoEncoder>>, rate: (u32, u32)) -> Self {
        Self {
            codec,
            pending: None,
            next_rate: None,
            rate,
            load: EncodeLoad::default(),
        }
    }

    pub(super) fn set_rate(&mut self, bitrate_kbps: u32, fps: u32) {
        let rate = (bitrate_kbps, fps);
        self.next_rate = (rate != self.rate).then_some(rate);
    }

    pub(super) fn encode(
        &mut self,
        frame: Frame,
        pts: i64,
        force: bool,
        generation: u64,
        boost: bool,
        (popup_sample, measurement): (Option<Instant>, Option<(Instant, VideoFrameTiming)>),
    ) {
        debug_assert!(self.pending.is_none());
        let queued = Instant::now();
        let bitrate = self.rate.0;
        let reply = self.codec.submit("encode video", move |encoder| {
            let started = Instant::now();
            let result = (|| -> Result<_> {
                let raw = capture_frame(&frame, pts)?;
                if force {
                    encoder.request_keyframe();
                }
                let boosted = boost.then(|| bitrate.saturating_mul(3).clamp(8_000, 100_000));
                if let Some(boosted) = boosted {
                    encoder.set_bitrate(boosted)?;
                }
                let result = if measurement.is_some() {
                    encoder.encode_timed(&raw, force)
                } else {
                    encoder.encode(&raw, force).map(|packets| (packets, None))
                };
                if boosted.is_some() {
                    encoder.set_bitrate(bitrate)?;
                }
                result.map_err(Error::from)
            })();
            let completed = Instant::now();
            let encoded = result.map(|(packets, stages)| EncodedFrame {
                generation,
                pts,
                #[cfg(feature = "recording")]
                timestamp: frame.timestamp,
                packets,
                popup: popup_sample.map(|sample| PopupVideoTiming {
                    sample,
                    encode_queued: queued,
                    encode_started: started,
                    encoded: completed,
                }),
                timing: measurement.map(|(origin, mut timing)| {
                    timing.encode_started_us = clock_us(origin, started);
                    timing.encode_stages = stages.map(|stages| {
                        let color_conversion_us = stages.color_conversion.as_micros() as u64;
                        let input_sample_us = stages.input_sample.as_micros() as u64;
                        let codec_processing_us = stages.codec_processing.as_micros() as u64;
                        let total = clock_us(origin, completed) - timing.encode_started_us;
                        VideoEncodeStages {
                            color_conversion_us,
                            input_sample_us,
                            codec_processing_us,
                            other_us: total.saturating_sub(
                                color_conversion_us + input_sample_us + codec_processing_us,
                            ),
                        }
                    });
                    timing
                }),
                completed,
            });
            (completed.duration_since(started), encoded)
        });
        self.pending = Some(EncoderWork::Frame {
            started: queued,
            reply,
        });
    }

    pub(super) async fn next_work(&mut self, timing: &Timing) -> Option<VideoEvent> {
        // While an encoder is busy, retain only the most recent requested rate.
        if self.pending.is_none()
            && let Some((bitrate, fps)) = self.next_rate.take()
        {
            let (previous_bitrate, previous_fps) =
                std::mem::replace(&mut self.rate, (bitrate, fps));
            let reply = self
                .codec
                .submit("update video encoder rate", move |encoder| {
                    if bitrate != previous_bitrate {
                        encoder.set_bitrate(bitrate)?;
                    }
                    if fps != previous_fps {
                        encoder.set_framerate(fps)?;
                    }
                    Ok(())
                });
            self.pending = Some(EncoderWork::Rate(reply));
        }
        let event = match self.pending.as_mut()? {
            EncoderWork::Rate(reply) => VideoEvent::Rate(reply.await.and_then(|result| result)),
            EncoderWork::Frame { started, reply } => {
                let result = match reply.await {
                    Ok((elapsed, result)) => {
                        timing.record(elapsed);
                        if result.is_ok() {
                            self.load.observe(*started, Instant::now(), elapsed);
                        }
                        result
                    }
                    Err(error) => {
                        timing.record(started.elapsed());
                        Err(Error::from(error))
                    }
                };
                VideoEvent::Encoded(result)
            }
        };
        self.pending = None;
        Some(event)
    }

    pub(super) fn sustained_time(&self, now: Instant) -> Duration {
        // An in-flight frame can keep existing evidence fresh, but contributes
        // only after it finishes. A single long frame cannot trigger a cut.
        self.load
            .sustained_time(self.encode_started().unwrap_or(now))
    }

    pub(super) fn pending_encode_time(&self, now: Instant) -> Duration {
        self.encode_started()
            .map_or(Duration::ZERO, |start| now.saturating_duration_since(start))
    }

    fn encode_started(&self) -> Option<Instant> {
        match self.pending {
            Some(EncoderWork::Frame { started, .. }) => Some(started),
            _ => None,
        }
    }
}

#[derive(Default)]
struct EncodeLoad {
    recent: [Duration; 3],
    last_completion: Option<Instant>,
}

impl EncodeLoad {
    fn observe(&mut self, started: Instant, completed: Instant, elapsed: Duration) {
        if !self.is_recent(started) {
            self.recent = [Duration::ZERO; 3];
        }
        self.recent.rotate_right(1);
        self.recent[0] = elapsed;
        self.last_completion = Some(completed);
    }

    fn sustained_time(&self, reference: Instant) -> Duration {
        if self.is_recent(reference) {
            self.recent.into_iter().min().expect("three samples")
        } else {
            Duration::ZERO
        }
    }

    fn is_recent(&self, reference: Instant) -> bool {
        self.last_completion
            .is_some_and(|last| reference.saturating_duration_since(last) <= CONGESTION_INTERVAL)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn encode_load_requires_three_distinct_frames_and_expires_when_idle() {
        let mut load = EncodeLoad::default();
        let start = Instant::now();
        let slow = Duration::from_secs(1);
        load.observe(start, start + slow, slow);
        assert_eq!(load.sustained_time(start + slow), Duration::ZERO);
        load.observe(start + slow, start + slow * 2, slow);
        assert_eq!(load.sustained_time(start + slow * 2), Duration::ZERO);
        load.observe(start + slow * 2, start + slow * 3, slow);
        assert_eq!(load.sustained_time(start + slow * 3), slow);
        let next = start + slow * 4;
        assert_eq!(load.sustained_time(next), Duration::ZERO);
        load.observe(next, next + slow, slow);
        assert_eq!(load.sustained_time(next + slow), Duration::ZERO);
    }
}
