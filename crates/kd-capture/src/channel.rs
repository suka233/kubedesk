use std::{
    sync::atomic::{AtomicUsize, Ordering},
    time::Instant,
};

use crate::{CaptureError, Frame};
use tokio::sync::watch;

/// Per-frame desktop duplication timings in microseconds.
#[derive(Clone, Copy, Debug, Default, Eq, PartialEq)]
pub struct DxgiCaptureTiming {
    /// Time spent acquiring a desktop update.
    pub acquire_wait_us: u64,
    /// Time issuing the staging texture copy, zero for a pointer-only update.
    pub staging_copy_us: u64,
    /// Time mapping the staging texture, including any wait for the copy.
    pub map_us: u64,
    /// Time copying pixels and processing rotation, dirty regions and the cursor.
    pub cpu_and_pointer_us: u64,
}

#[derive(Default)]
struct Packet {
    sequence: u64,
    frame: Option<Frame>,
    error: Option<CaptureError>,
    timing_readers: AtomicUsize,
    ready_at: Option<Instant>,
    dxgi: Option<DxgiCaptureTiming>,
}

/// Producer for a single retained frame. Publishing replaces the previous frame.
pub struct FrameSender(watch::Sender<Packet>);

/// Asynchronous receiver that discards superseded frames instead of accumulating them.
pub struct FrameReceiver {
    inner: watch::Receiver<Packet>,
    sequence: u64,
    timing: Option<ReadTiming>,
}

#[derive(Default)]
struct ReadTiming {
    last: Option<(Instant, Instant, Option<DxgiCaptureTiming>)>,
    overwritten: u64,
}

/// Makes a bounded latest-frame channel, also usable by synthetic capturers.
pub fn frame_channel() -> (FrameSender, FrameReceiver) {
    let (sender, receiver) = watch::channel(Packet::default());
    (
        FrameSender(sender),
        FrameReceiver {
            inner: receiver,
            sequence: 0,
            timing: None,
        },
    )
}

impl FrameSender {
    /// Publishes a frame. Returns false when the consumer has gone away.
    pub fn send(&self, frame: Frame) -> bool {
        self.send_with_timing(frame, None)
    }

    /// Publishes a frame with any source timing observed for that frame.
    pub fn send_with_timing(&self, frame: Frame, dxgi: Option<DxgiCaptureTiming>) -> bool {
        if self.is_closed() {
            return false;
        }
        self.0.send_modify(|packet| {
            packet.ready_at = (*packet.timing_readers.get_mut() != 0).then(Instant::now);
            packet.dxgi = packet.ready_at.and(dxgi);
            packet.sequence = packet.sequence.wrapping_add(1);
            packet.frame = Some(frame);
        });
        true
    }

    /// Whether any subscription requests per-frame timing.
    pub fn timing_enabled(&self) -> bool {
        self.0.borrow().timing_readers.load(Ordering::Relaxed) != 0
    }

    /// Whether the receiving end was dropped.
    pub fn is_closed(&self) -> bool {
        self.0.is_closed()
    }

    #[cfg(all(feature = "drm", target_os = "linux"))]
    pub(crate) fn fail(self, error: CaptureError) {
        self.0.send_modify(|packet| {
            packet.frame = None;
            packet.error = Some(error);
        });
    }
}

impl FrameReceiver {
    /// Subscribes to the same source, starting with the latest retained frame if any.
    pub fn subscribe(&self) -> Self {
        let mut inner = self.inner.clone();
        if inner.borrow().frame.is_some() {
            inner.mark_changed();
        }
        Self {
            inner,
            sequence: 0,
            timing: None,
        }
    }

    /// Enables publication timestamps and overwrite counts for this subscription.
    pub fn enable_timing(&mut self) {
        self.set_timing_enabled(true);
    }

    /// Changes timing collection for this subscription, including forwarded frames.
    pub fn set_timing_enabled(&mut self, enabled: bool) {
        match (enabled, self.timing.is_some()) {
            (true, false) => {
                self.inner
                    .borrow()
                    .timing_readers
                    .fetch_add(1, Ordering::Relaxed);
                self.timing = Some(ReadTiming::default());
            }
            (false, true) => {
                self.inner
                    .borrow()
                    .timing_readers
                    .fetch_sub(1, Ordering::Relaxed);
                self.timing = None;
            }
            _ => {}
        }
    }

    /// Takes the publication time and intervening overwrite count for the last frame.
    pub fn take_timing(&mut self, frame_timestamp: Instant) -> Option<(Instant, u64)> {
        self.take_timing_with_stages(frame_timestamp)
            .map(|(ready_at, overwritten, _)| (ready_at, overwritten))
    }

    /// Takes publication timing and any source-stage timings for the last frame.
    pub fn take_timing_with_stages(
        &mut self,
        frame_timestamp: Instant,
    ) -> Option<(Instant, u64, Option<DxgiCaptureTiming>)> {
        let timing = self.timing.as_mut()?;
        let (timestamp, ready_at, dxgi) = timing.last?;
        if timestamp != frame_timestamp {
            return None;
        }
        timing.last = None;
        Some((ready_at, std::mem::take(&mut timing.overwritten), dxgi))
    }

    /// Whether the producer has stopped publishing.
    pub fn is_closed(&self) -> bool {
        self.inner.has_changed().is_err()
    }

    /// Returns the backend's diagnostic after the stream ends with an error.
    pub fn terminal_error(&self) -> Option<CaptureError> {
        self.inner.borrow().error.clone()
    }

    /// Waits for the newest frame, or returns None once capture has stopped.
    /// The first frame and frames after a drop invalidate dirty-region metadata,
    /// ensuring incremental consumers refresh all pixels after missing updates.
    pub async fn recv(&mut self) -> Option<Frame> {
        self.inner.changed().await.ok()?;
        let packet = self.inner.borrow_and_update();
        let mut frame = packet.frame.clone()?;
        if self.sequence == 0 || packet.sequence != self.sequence.wrapping_add(1) {
            frame.dirty_rects = None;
            if self.sequence != 0
                && let Some(timing) = &mut self.timing
            {
                timing.overwritten += packet
                    .sequence
                    .wrapping_sub(self.sequence)
                    .saturating_sub(1);
            }
        }
        if let Some(timing) = &mut self.timing {
            timing.last = packet.ready_at.map(|at| (frame.timestamp, at, packet.dxgi));
        }
        self.sequence = packet.sequence;
        Some(frame)
    }
}

impl Drop for FrameReceiver {
    fn drop(&mut self) {
        self.set_timing_enabled(false);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{PixelFormat, Rect};
    use bytes::Bytes;
    use std::time::Instant;

    fn frame(value: u8) -> Frame {
        Frame {
            width: 1,
            height: 1,
            stride: 4,
            format: PixelFormat::Bgra,
            data: Bytes::from(vec![value; 4]),
            timestamp: Instant::now(),
            dirty_rects: Some(vec![Rect {
                x: 0,
                y: 0,
                width: 1,
                height: 1,
            }]),
        }
    }

    #[tokio::test]
    async fn publication_timing_counts_only_overwrites_for_that_subscription() {
        let (sender, mut measured) = frame_channel();
        let mut normal = measured.subscribe();
        measured.enable_timing();
        assert!(sender.timing_enabled());
        sender.send(frame(1));
        let first = measured.recv().await.unwrap();
        let (ready, skipped) = measured.take_timing(first.timestamp).unwrap();
        assert!(ready >= first.timestamp);
        assert_eq!(skipped, 0);
        sender.send(frame(2));
        sender.send(frame(3));
        let stages = DxgiCaptureTiming {
            map_us: 17,
            ..Default::default()
        };
        sender.send_with_timing(frame(4), Some(stages));
        let newest = measured.recv().await.unwrap();
        assert_eq!(newest.data[0], 4);
        let (_, skipped, dxgi) = measured.take_timing_with_stages(newest.timestamp).unwrap();
        assert_eq!(skipped, 2);
        assert_eq!(dxgi, Some(stages));
        assert!(measured.take_timing(newest.timestamp).is_none());
        let normal_frame = normal.recv().await.unwrap();
        assert!(normal.take_timing(normal_frame.timestamp).is_none());
        drop(measured);
        assert!(!sender.timing_enabled());
        sender.send_with_timing(frame(5), Some(stages));
        assert!(normal.inner.borrow().ready_at.is_none());
        assert!(normal.inner.borrow().dxgi.is_none());
    }

    #[tokio::test]
    async fn slow_consumer_gets_newest_and_lost_deltas_are_invalidated() {
        let (sender, mut receiver) = frame_channel();
        sender.send(frame(1));
        assert!(receiver.recv().await.unwrap().dirty_rects.is_none());
        sender.send(frame(2));
        assert!(receiver.recv().await.unwrap().dirty_rects.is_some());
        for value in 3..=255 {
            sender.send(frame(value));
        }
        let latest = receiver.recv().await.unwrap();
        assert_eq!(latest.data[0], 255);
        assert!(latest.dirty_rects.is_none());
        drop(sender);
        assert!(receiver.recv().await.is_none());
    }

    #[test]
    fn dropping_consumer_is_observable_by_producer() {
        let (sender, receiver) = frame_channel();
        drop(receiver);
        assert!(!sender.send(frame(0)));
    }
}
