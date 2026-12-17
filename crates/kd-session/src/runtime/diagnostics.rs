use std::{
    collections::HashMap,
    net::SocketAddr,
    sync::Mutex,
    time::{Duration, Instant},
};

use kd_transport::QuicPathStats;

use super::{GameModeControl, SecondScreenPen, VideoMeasurement, VideoPresentation};

/// Transport and media measurements for the current session.
#[derive(Clone, Debug, Default)]
pub struct SessionDiagnostics {
    /// Logical session's physical path generation.
    pub path_generation: u64,
    /// Active transport's local socket address, when known.
    pub local_addr: Option<SocketAddr>,
    /// Active transport's peer socket address, when known.
    pub peer_addr: Option<SocketAddr>,
    /// Current QUIC path measurements, when available.
    pub quic: Option<QuicPathStats>,
    /// Longest time a heartbeat waited for its reply.
    pub heartbeat_max: Duration,
    /// Longest wait for a video message received successfully in this sample.
    pub video_read_max: Duration,
    /// Longest decoder initialization or frame processing operation.
    pub decode_max: Duration,
    /// Most frames awaiting output from any one video decoder in this sample.
    pub decode_pending_max_frames: usize,
    /// Longest video encoder operation.
    pub encode_max: Duration,
    /// Longest video write through the session stream.
    pub video_write_max: Duration,
    /// Longest control write through the session stream.
    pub control_write_max: Duration,
    /// Frame observations when the controller requested and negotiated video timing.
    pub video_measurement: Option<VideoMeasurement>,
    /// Game controls for viewer integrations using the internal session adapter.
    pub game_mode_control: Option<GameModeControl>,
    /// Pen input on a dedicated display with a compatible host.
    pub second_screen_pen: Option<SecondScreenPen>,
    /// Latest-frame access for an in-process desktop renderer.
    pub video_presentation: Option<VideoPresentation>,
}

#[derive(Default)]
pub(super) struct Timings {
    pub(super) heartbeat: Timing,
    pub(super) video_read: Timing,
    pub(super) decode: Timing,
    pub(super) decode_pending: DecodePending,
    pub(super) encode: Timing,
    pub(super) video_write: Timing,
    pub(super) control_write: Timing,
}

#[derive(Default)]
pub(super) struct DecodePending(Mutex<PendingDecodes>);

#[derive(Default)]
struct PendingDecodes {
    streams: HashMap<usize, usize>,
    maximum: usize,
}

impl DecodePending {
    pub(super) fn stream(&self, channel: usize) -> PendingDecodeStream<'_> {
        PendingDecodeStream {
            pending: self,
            channel,
            frames: 0,
        }
    }

    pub(super) fn take_max(&self) -> usize {
        let mut state = self.0.lock().expect("pending decode metrics poisoned");
        let current_max = state.streams.values().copied().max().unwrap_or(0);
        // A frame still waiting at the boundary counts in the next window too.
        std::mem::replace(&mut state.maximum, current_max)
    }
}

pub(super) struct PendingDecodeStream<'a> {
    pending: &'a DecodePending,
    channel: usize,
    frames: usize,
}

impl PendingDecodeStream<'_> {
    pub(super) fn record(&mut self, frames: usize) {
        if self.frames == frames {
            return;
        }
        let mut state = self
            .pending
            .0
            .lock()
            .expect("pending decode metrics poisoned");
        if frames == 0 {
            state.streams.remove(&self.channel);
        } else {
            state.streams.insert(self.channel, frames);
            state.maximum = state.maximum.max(frames);
        }
        self.frames = frames;
    }
}

impl Drop for PendingDecodeStream<'_> {
    fn drop(&mut self) {
        self.record(0);
    }
}

#[derive(Default)]
pub(super) struct Timing(Mutex<Measurements>);

#[derive(Default)]
struct Measurements {
    active: Vec<Instant>,
    completed: Duration,
}

impl Timing {
    pub(super) fn record(&self, elapsed: Duration) {
        let mut state = self.0.lock().expect("session timing poisoned");
        state.completed = state.completed.max(elapsed);
    }

    pub(super) fn start(&self) -> Measurement<'_> {
        let start = Instant::now();
        self.0
            .lock()
            .expect("session timing poisoned")
            .active
            .push(start);
        Measurement {
            timing: self,
            start,
        }
    }

    pub(super) fn take_max(&self) -> Duration {
        let mut state = self.0.lock().expect("session timing poisoned");
        let completed = std::mem::take(&mut state.completed);
        // A wait still open when the log is emitted is visible in that window.
        state
            .active
            .iter()
            .min()
            .map_or(completed, |start| completed.max(start.elapsed()))
    }
}

pub(super) struct Measurement<'a> {
    timing: &'a Timing,
    start: Instant,
}

impl Drop for Measurement<'_> {
    fn drop(&mut self) {
        let mut state = self.timing.0.lock().expect("session timing poisoned");
        let position = state
            .active
            .iter()
            .position(|&start| start == self.start)
            .expect("registered timing");
        state.active.swap_remove(position);
        state.completed = state.completed.max(self.start.elapsed());
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn maxima_include_pending_operations_and_reset_after_completion() {
        let timing = Timing::default();
        let older = timing.start();
        let newer = timing.start();
        assert!(!timing.take_max().is_zero());
        drop(newer);
        let before_completion = timing.take_max();
        drop(older);
        assert!(timing.take_max() >= before_completion);
        assert_eq!(timing.take_max(), Duration::ZERO);
    }
}
