use std::{
    collections::VecDeque,
    future::Future,
    sync::{Arc, Mutex},
    time::{Duration, Instant},
};

use kd_codec::DecodePath;
use kd_proto::v1::{Codec, DxgiCaptureStages, VideoClockReply, VideoEncodeStages, VideoFrame};
use tokio::sync::broadcast;

tokio::task_local! {
    static MEASURE_VIDEO: VideoTimingOptions;
}

/// Options for measuring a single viewer connection.
#[derive(Clone, Copy, Debug, Default)]
pub struct VideoTimingOptions {
    /// Minimum time spent processing each submitted video packet in measurements.
    pub minimum_decode_time: Duration,
    /// Omit decode feedback capability to measure legacy behavior.
    pub disable_decode_feedback: bool,
    /// Discard decoded outputs after collecting timing, without publishing any frames.
    pub discard_decoded_frames: bool,
}

/// Requests frame timing in viewer authentication while this future is polled.
pub async fn with_video_timing<F: Future>(connect: F) -> F::Output {
    with_video_timing_options(VideoTimingOptions::default(), connect).await
}

/// Requests frame timing with diagnostic options while authenticating a viewer.
pub async fn with_video_timing_options<F: Future>(
    options: VideoTimingOptions,
    connect: F,
) -> F::Output {
    MEASURE_VIDEO.scope(options, connect).await
}

pub(super) fn options() -> Option<VideoTimingOptions> {
    MEASURE_VIDEO.try_with(|options| *options).ok().or_else(|| {
        std::env::var_os("KD_VIDEO_TIMING")
            .is_some_and(|value| value == "1")
            .then(VideoTimingOptions::default)
    })
}

/// Estimated writer-to-receiver interval on the current physical path.
#[derive(Clone, Copy, Debug)]
pub struct NetworkTiming {
    /// Signed estimate in microseconds, including serialization and receive-side stream waiting.
    pub elapsed_us: i64,
    /// Half of the clock probe's round trip after subtracting time spent at the device.
    pub uncertainty_us: u64,
}

/// Sender-side stages and complete-message reception for one encoded frame.
#[derive(Clone, Copy, Debug)]
pub struct ReceivedVideoTiming {
    pub display_id: u64,
    pub pts_us: i64,
    pub width: u32,
    pub height: u32,
    pub codec: Codec,
    pub channel: usize,
    pub path_generation: u64,
    pub at: Instant,
    pub encoded_bytes: usize,
    pub capture_work_us: u64,
    pub capture_to_encode_us: u64,
    pub encode_us: u64,
    pub encode_to_send_us: u64,
    pub network: Option<NetworkTiming>,
    /// Native encoder timings for this PTS when returned by one encode call.
    pub encode_stages: Option<VideoEncodeStages>,
    /// Native desktop duplication timings when available for this frame.
    pub dxgi_capture_stages: Option<DxgiCaptureStages>,
    /// Counts encoder candidates including frames discarded before being written.
    pub sequence: u64,
    /// Captures overwritten in the host's latest-frame slot on this stream.
    pub capture_overwrites: u64,
    /// Observed captures skipped by the host's frame-rate limiter on this stream.
    pub paced_out: u64,
}

/// Viewer observation on the local monotonic clock, keyed by display and media PTS.
#[derive(Clone, Copy, Debug)]
pub struct VideoFramePoint {
    pub display_id: u64,
    pub pts_us: i64,
    pub at: Instant,
}

/// Completed decode and the output storage actually returned for this frame.
#[derive(Clone, Debug)]
pub struct DecodedVideoTiming {
    pub point: VideoFramePoint,
    pub path: DecodePath,
    /// Cause of CPU output when native output was requested.
    pub fallback_reason: Option<Arc<str>>,
}

/// Observations made while measuring one video session.
#[derive(Clone, Debug)]
pub enum VideoTimingEvent {
    Received(ReceivedVideoTiming),
    Decoded(DecodedVideoTiming),
    Presented(VideoFramePoint),
}

/// Optional diagnostic stream for one controller session.
#[derive(Clone, Debug)]
pub struct VideoMeasurement(Arc<ControllerTiming>);

#[derive(Debug)]
struct ControllerTiming {
    clock: Mutex<VecDeque<ClockSample>>,
    events: broadcast::Sender<VideoTimingEvent>,
}

pub(super) struct SessionVideoTiming {
    pub(super) origin: Instant,
    pub(super) minimum_decode_time: Duration,
    pub(super) discard_decoded_frames: bool,
    // Only the controller collects clock estimates and frame observations.
    pub(super) measurement: Option<VideoMeasurement>,
}

impl SessionVideoTiming {
    pub(super) fn new(controller: bool) -> Self {
        let options = if controller {
            options().unwrap_or_default()
        } else {
            VideoTimingOptions::default()
        };
        Self {
            origin: Instant::now(),
            minimum_decode_time: options.minimum_decode_time,
            discard_decoded_frames: options.discard_decoded_frames,
            measurement: controller.then(|| {
                VideoMeasurement(Arc::new(ControllerTiming {
                    clock: Mutex::default(),
                    events: broadcast::channel(1024).0,
                }))
            }),
        }
    }
}

pub(super) fn clock_us(origin: Instant, at: Instant) -> u64 {
    at.saturating_duration_since(origin).as_micros() as u64
}

const CLOCK_SAMPLE_AGE: Duration = Duration::from_secs(5);

#[derive(Debug)]
struct ClockSample {
    generation: u64,
    at: Instant,
    device_minus_controller_us: i128,
    round_trip_us: u64,
}

impl ClockSample {
    fn new(generation: u64, at: Instant, [t1, t2, t3, t4]: [u64; 4]) -> Option<Self> {
        let turn = t3.checked_sub(t2)?;
        let round_trip_us = t4.checked_sub(t1)?.checked_sub(turn)?;
        let [t1, t2, t3, t4] = [t1, t2, t3, t4].map(i128::from);
        Some(Self {
            generation,
            at,
            device_minus_controller_us: ((t2 - t1) + (t3 - t4)) / 2,
            round_trip_us,
        })
    }

    fn estimate(&self, send_us: u64, receive_us: u64) -> Option<NetworkTiming> {
        let elapsed =
            i128::from(receive_us) - i128::from(send_us) + self.device_minus_controller_us;
        Some(NetworkTiming {
            elapsed_us: elapsed.try_into().ok()?,
            uncertainty_us: self.round_trip_us.div_ceil(2),
        })
    }
}

impl VideoMeasurement {
    /// Subscribes to subsequent frame samples. Slow consumers may miss observations.
    pub fn subscribe(&self) -> broadcast::Receiver<VideoTimingEvent> {
        self.0.events.subscribe()
    }

    pub(super) fn clock_reply(
        &self,
        origin: Instant,
        generation: u64,
        sent: Instant,
        received: Instant,
        reply: VideoClockReply,
    ) {
        if let Some(sample) = ClockSample::new(
            generation,
            received,
            [
                clock_us(origin, sent),
                reply.received_us,
                reply.send_started_us,
                clock_us(origin, received),
            ],
        ) {
            let mut clock = self.0.clock.lock().expect("video clock poisoned");
            clock.retain(|old| {
                old.generation == generation && received.duration_since(old.at) <= CLOCK_SAMPLE_AGE
            });
            clock.push_back(sample);
        }
    }

    pub(super) fn received(
        &self,
        origin: Instant,
        channel: usize,
        generation: u64,
        frame: &VideoFrame,
        at: Instant,
    ) {
        let Some(timing) = frame.timing else { return };
        let Some(send) = timing.send_started_us else {
            return;
        };
        let (Some(queue), Some(encode), Some(writer)) = (
            timing
                .encode_started_us
                .checked_sub(timing.capture_ready_us),
            timing.encoded_us.checked_sub(timing.encode_started_us),
            send.checked_sub(timing.encoded_us),
        ) else {
            return;
        };
        let network = self
            .0
            .clock
            .lock()
            .expect("video clock poisoned")
            .iter()
            .filter(|sample| {
                sample.generation == generation
                    && at
                        .checked_duration_since(sample.at)
                        .is_some_and(|age| age <= CLOCK_SAMPLE_AGE)
            })
            .min_by_key(|sample| sample.round_trip_us)
            .and_then(|sample| sample.estimate(send, clock_us(origin, at)));
        let sample = ReceivedVideoTiming {
            display_id: frame.display_id,
            pts_us: frame.pts_us as i64,
            width: frame.width,
            height: frame.height,
            codec: frame.codec(),
            channel,
            path_generation: generation,
            at,
            encoded_bytes: frame.data.len(),
            capture_work_us: timing.capture_work_us,
            capture_to_encode_us: queue,
            encode_us: encode,
            encode_to_send_us: writer,
            network,
            encode_stages: timing.encode_stages,
            dxgi_capture_stages: timing.dxgi_capture_stages,
            sequence: timing.sequence,
            capture_overwrites: timing.capture_overwrites,
            paced_out: timing.paced_out,
        };
        tracing::debug!(target: "video_timing", display_id = sample.display_id, pts_us = sample.pts_us,
            generation, capture_work_us = timing.capture_work_us, capture_to_encode_us = queue,
            encode_us = encode, encode_to_send_us = writer,
            network_us = network.map(|value| value.elapsed_us),
            uncertainty_us = network.map(|value| value.uncertainty_us), "received video frame");
        let _ = self.0.events.send(VideoTimingEvent::Received(sample));
    }

    pub(super) fn decoded(&self, frame: DecodedVideoTiming, received: Instant) {
        let VideoFramePoint {
            display_id,
            pts_us,
            at,
        } = frame.point;
        tracing::debug!(target: "video_timing", display_id, pts_us,
            decode_path = frame.path.as_str(),
            receive_to_decode_us = at.duration_since(received).as_micros(), "decoded video frame");
        let _ = self.0.events.send(VideoTimingEvent::Decoded(frame));
    }

    /// Marks a successful presentation submission for these decoded pixels.
    pub fn presented(&self, display_id: u64, pts_us: i64, decoded_at: Instant) {
        let at = Instant::now();
        tracing::debug!(target: "video_timing", display_id, pts_us,
            decode_to_present_us = at.duration_since(decoded_at).as_micros(), "submitted video frame for presentation");
        let _ = self
            .0
            .events
            .send(VideoTimingEvent::Presented(VideoFramePoint {
                display_id,
                pts_us,
                at,
            }));
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn clock_probe_removes_turnaround_and_bounds_asymmetry() {
        let at = Instant::now();
        // Device clock is 10 seconds ahead. Outbound takes 300 us, inbound 700 us.
        let sample = ClockSample::new(1, at, [1_000, 10_001_300, 10_005_300, 6_000]).unwrap();
        let estimate = sample.estimate(10_006_000, 7_100).unwrap();
        assert_eq!(estimate.elapsed_us, 900);
        assert_eq!(estimate.uncertainty_us, 500);
        assert!(estimate.elapsed_us.abs_diff(1_100) <= estimate.uncertainty_us);
        assert_eq!(sample.estimate(10_006_000, 6_100).unwrap().elapsed_us, -100);
        assert!(ClockSample::new(1, at, [1_000, 100, 10_000, 6_000]).is_none());
    }
}
