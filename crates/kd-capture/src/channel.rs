use crate::{CaptureError, Frame};
use tokio::sync::watch;

#[derive(Clone, Default)]
struct Packet {
    sequence: u64,
    frame: Option<Frame>,
    error: Option<CaptureError>,
}

/// Producer for a single retained frame. Publishing replaces the previous frame.
pub struct FrameSender(watch::Sender<Packet>);

/// Asynchronous receiver that discards superseded frames instead of accumulating them.
pub struct FrameReceiver {
    inner: watch::Receiver<Packet>,
    sequence: u64,
}

/// Makes a bounded latest-frame channel, also usable by synthetic capturers.
pub fn frame_channel() -> (FrameSender, FrameReceiver) {
    let (sender, receiver) = watch::channel(Packet::default());
    (
        FrameSender(sender),
        FrameReceiver {
            inner: receiver,
            sequence: 0,
        },
    )
}

impl FrameSender {
    /// Publishes a frame. Returns false when the consumer has gone away.
    pub fn send(&self, frame: Frame) -> bool {
        if self.is_closed() {
            return false;
        }
        self.0.send_modify(|packet| {
            packet.sequence = packet.sequence.wrapping_add(1);
            packet.frame = Some(frame);
        });
        true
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
        Self { inner, sequence: 0 }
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
        }
        self.sequence = packet.sequence;
        Some(frame)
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
