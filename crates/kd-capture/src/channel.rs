use std::{
    collections::HashMap,
    sync::atomic::{AtomicUsize, Ordering},
    sync::{Arc, Mutex},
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
    layout_generation: u64,
    timing_readers: AtomicUsize,
    ready_at: Option<Instant>,
    dxgi: Option<DxgiCaptureTiming>,
}

/// A subscription's requested frame rate and ability to read native surfaces.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash)]
pub struct FrameDemand {
    /// Requested rate, or zero to leave pacing to the source or other subscribers.
    pub target_fps: u32,
    /// This subscription can receive native-only frames.
    pub accepts_native: bool,
}

struct Demands {
    readers: Mutex<HashMap<FrameDemand, usize>>,
    combined: watch::Sender<FrameDemand>,
}

impl Demands {
    fn replace(&self, previous: Option<FrameDemand>, next: Option<FrameDemand>) {
        if previous == next {
            return;
        }
        let mut readers = self.readers.lock().expect("frame demand poisoned");
        if let Some(previous) = previous {
            let count = readers.get_mut(&previous).expect("registered frame reader");
            *count -= 1;
            if *count == 0 {
                readers.remove(&previous);
            }
        }
        if let Some(next) = next {
            *readers.entry(next).or_default() += 1;
        }
        let demand = FrameDemand {
            target_fps: readers
                .keys()
                .map(|reader| reader.target_fps)
                .max()
                .unwrap_or_default(),
            accepts_native: !readers.is_empty()
                && readers.keys().all(|reader| reader.accepts_native),
        };
        self.combined.send_if_modified(|current| {
            if *current == demand {
                return false;
            }
            *current = demand;
            true
        });
    }
}

/// Producer for a single retained frame. Publishing replaces the previous frame.
pub struct FrameSender {
    inner: watch::Sender<Packet>,
    demands: Arc<Demands>,
}

/// A handle for making subscriptions without counting as a frame consumer itself.
pub struct FrameSource {
    inner: watch::Receiver<Packet>,
    demands: Arc<Demands>,
}

/// Asynchronous receiver that discards superseded frames instead of accumulating them.
pub struct FrameReceiver {
    inner: watch::Receiver<Packet>,
    demands: Arc<Demands>,
    demand: FrameDemand,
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
    let demand = FrameDemand::default();
    let demands = Arc::new(Demands {
        readers: Mutex::new(HashMap::from([(demand, 1)])),
        combined: watch::channel(demand).0,
    });
    (
        FrameSender {
            inner: sender,
            demands: demands.clone(),
        },
        FrameReceiver {
            inner: receiver,
            demands,
            demand,
            sequence: 0,
            timing: None,
        },
    )
}

impl FrameSender {
    /// Maximum requested rate and unanimous consent for native-only frames.
    pub fn demand(&self) -> FrameDemand {
        *self.demands.combined.borrow()
    }

    /// Observes combined requirements, including when no frames are flowing.
    pub fn demand_changes(&self) -> watch::Receiver<FrameDemand> {
        self.demands.combined.subscribe()
    }

    /// Publishes a frame. Returns false when the consumer has gone away.
    pub fn send(&self, frame: impl Into<Frame>) -> bool {
        self.send_with_timing(frame.into(), None)
    }

    /// Publishes a frame with any source timing observed for that frame.
    pub fn send_with_timing(&self, frame: Frame, dxgi: Option<DxgiCaptureTiming>) -> bool {
        self.publish(frame, dxgi, 0)
    }

    /// Publishes stage pixels with the layout verified by the native capturer.
    pub fn send_with_layout(&self, frame: Frame, layout_generation: u64) -> bool {
        self.publish(frame, None, layout_generation)
    }

    fn publish(
        &self,
        frame: Frame,
        dxgi: Option<DxgiCaptureTiming>,
        layout_generation: u64,
    ) -> bool {
        if self.is_closed() {
            return false;
        }
        self.inner.send_if_modified(|packet| {
            if frame.is_native_only() && !self.demand().accepts_native {
                return false;
            }
            packet.ready_at = (*packet.timing_readers.get_mut() != 0).then(Instant::now);
            packet.dxgi = packet.ready_at.and(dxgi);
            packet.sequence = packet.sequence.wrapping_add(1);
            packet.frame = Some(frame);
            packet.layout_generation = layout_generation;
            true
        });
        true
    }

    /// Whether any subscription requests per-frame timing.
    pub fn timing_enabled(&self) -> bool {
        self.inner.borrow().timing_readers.load(Ordering::Relaxed) != 0
    }

    /// Whether the receiving end was dropped.
    pub fn is_closed(&self) -> bool {
        self.inner.is_closed()
    }

    #[cfg(any(
        all(feature = "drm", target_os = "linux"),
        all(feature = "native", target_os = "macos")
    ))]
    pub(crate) fn fail(self, error: CaptureError) {
        self.inner.send_modify(|packet| {
            packet.frame = None;
            packet.error = Some(error);
        });
    }
}

fn subscribe(
    inner: &watch::Receiver<Packet>,
    demands: &Arc<Demands>,
    demand: FrameDemand,
) -> FrameReceiver {
    demands.replace(None, Some(demand));
    let mut inner = inner.clone();
    if inner.borrow().frame.is_some() {
        inner.mark_changed();
    }
    FrameReceiver {
        inner,
        demands: demands.clone(),
        demand,
        sequence: 0,
        timing: None,
    }
}

impl FrameSource {
    /// Subscribes at the given rate and with the given native-frame support.
    pub fn subscribe(&self, demand: FrameDemand) -> FrameReceiver {
        subscribe(&self.inner, &self.demands, demand)
    }

    /// Whether publication has ended.
    pub fn is_closed(&self) -> bool {
        self.inner.has_changed().is_err()
    }
}

impl FrameReceiver {
    /// Subscribes to the same source, starting with the latest retained frame if any.
    pub fn subscribe(&self) -> Self {
        subscribe(&self.inner, &self.demands, FrameDemand::default())
    }

    /// Turns a subscription into a handle for re-subscribing without requesting frames.
    pub fn into_source(self) -> FrameSource {
        FrameSource {
            inner: self.inner.clone(),
            demands: self.demands.clone(),
        }
    }

    /// Updates the source's live frame-rate and native-buffer requirements.
    pub fn set_demand(&mut self, demand: FrameDemand) {
        self.demands.replace(Some(self.demand), Some(demand));
        self.demand = demand;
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
        self.recv_with_layout().await.map(|(frame, _)| frame)
    }

    /// Receives a frame with its verified stage layout generation, or zero for other video.
    pub async fn recv_with_layout(&mut self) -> Option<(Frame, u64)> {
        loop {
            self.inner.changed().await.ok()?;
            let packet = self.inner.borrow_and_update();
            let mut frame = packet.frame.clone()?;
            if frame.is_native_only() && !self.demand.accepts_native {
                continue;
            }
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
            return Some((frame, packet.layout_generation));
        }
    }
}

impl Drop for FrameReceiver {
    fn drop(&mut self) {
        self.set_timing_enabled(false);
        self.demands.replace(Some(self.demand), None);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{CpuFrame, PixelFormat, Rect};
    use bytes::Bytes;
    use std::time::Instant;

    fn frame(value: u8) -> Frame {
        CpuFrame {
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
        .into()
    }

    #[tokio::test]
    async fn demand_uses_maximum_rate_and_requires_all_subscribers_for_native() {
        let (sender, root) = frame_channel();
        let source = root.into_source();
        let mut demand = sender.demand_changes();
        let fast = FrameDemand {
            target_fps: 120,
            accepts_native: true,
        };
        let slow = FrameDemand {
            target_fps: 60,
            accepts_native: false,
        };
        let encoder = source.subscribe(fast);
        demand.changed().await.unwrap();
        assert_eq!(*demand.borrow_and_update(), fast);
        let other = source.subscribe(slow);
        demand.changed().await.unwrap();
        assert_eq!(
            *demand.borrow_and_update(),
            FrameDemand {
                target_fps: 120,
                accepts_native: false
            }
        );
        drop(encoder);
        demand.changed().await.unwrap();
        assert_eq!(*demand.borrow_and_update(), slow);
        drop(other);
        demand.changed().await.unwrap();
        assert_eq!(*demand.borrow_and_update(), FrameDemand::default());
    }

    #[cfg(all(feature = "native", target_os = "macos"))]
    #[tokio::test]
    async fn native_only_publication_never_reaches_a_cpu_subscriber() {
        use objc2_core_foundation::CFRetained;
        use objc2_core_video::{CVPixelBufferCreate, kCVPixelFormatType_32BGRA, kCVReturnSuccess};
        use std::ptr::NonNull;

        let mut buffer = std::ptr::null_mut();
        let status = unsafe {
            CVPixelBufferCreate(
                None,
                1,
                1,
                kCVPixelFormatType_32BGRA,
                None,
                NonNull::from(&mut buffer),
            )
        };
        assert_eq!(status, kCVReturnSuccess);
        let buffer = unsafe { CFRetained::from_raw(NonNull::new(buffer).unwrap()) };
        let mut native_only = frame(1);
        native_only.cpu.data = Bytes::new();
        native_only.native = Some(crate::NativeFrame::Macos(unsafe {
            crate::MacPixelBuffer::new(buffer)
        }));
        let (sender, mut encoder) = frame_channel();
        encoder.set_demand(FrameDemand {
            target_fps: 120,
            accepts_native: true,
        });
        sender.send(native_only.clone());
        assert!(encoder.recv().await.unwrap().is_native_only());
        let mut cpu = encoder.subscribe();
        sender.send(frame(2));
        sender.send(native_only);
        assert_eq!(cpu.recv().await.unwrap().data[0], 2);
        assert_eq!(encoder.recv().await.unwrap().data[0], 2);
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
