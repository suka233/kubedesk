use std::{
    cell::{Cell, RefCell},
    collections::HashMap,
    rc::{Rc, Weak},
};

use kd_capture::{CaptureOptions, Capturer, DisplayInfo, FrameReceiver, frame_channel};
use tokio::sync::{oneshot, watch};

#[derive(Default)]
pub(super) struct SharedCaptures {
    streams: HashMap<(u64, String), Entry>,
}

struct Entry {
    stream: Weak<DisplayCapture>,
    stopped: watch::Receiver<()>,
}

pub(in crate::runtime) struct DisplayCapture {
    layout: DisplayInfo,
    frames: FrameReceiver,
    cancel: RefCell<Option<oneshot::Sender<()>>>,
    retired: Cell<bool>,
}

impl DisplayCapture {
    pub(in crate::runtime) fn matches(&self, display: &DisplayInfo) -> bool {
        self.layout.width == display.width
            && self.layout.height == display.height
            && self.layout.position_pixels == display.position_pixels
    }

    pub(in crate::runtime) fn retired(&self) -> bool {
        self.retired.get()
    }

    pub(in crate::runtime) fn retire(&self) {
        self.retired.set(true);
        self.cancel.borrow_mut().take();
    }
}

impl SharedCaptures {
    pub(super) fn subscribe(
        &mut self,
        desktop: u64,
        display: &DisplayInfo,
        source: &dyn Capturer,
    ) -> Option<(FrameReceiver, Rc<DisplayCapture>)> {
        let factory = source.display_capture_factory()?;
        self.streams.retain(|_, entry| {
            entry.stream.strong_count() > 0 || entry.stopped.has_changed().is_ok()
        });
        let key = (desktop, display.id.clone());
        let previous = self.streams.get(&key);
        if let Some(stream) = previous.and_then(|entry| entry.stream.upgrade()) {
            if stream.matches(display) && !stream.retired() && !stream.frames.is_closed() {
                return Some((stream.frames.subscribe(), stream));
            }
            stream.retire();
        }

        let mut previous = previous.map(|entry| entry.stopped.clone());
        let (done, stopped) = watch::channel(());
        let (cancel, mut cancelled) = oneshot::channel();
        let (send, frames) = frame_channel();
        let runtime = tokio::runtime::Handle::current();
        let native_id = display.id.clone();
        tokio::task::spawn_blocking(move || {
            // A fast unsubscribe followed by a subscribe must release the old
            // OS capture before opening another duplication for this output.
            if let Some(previous) = &mut previous {
                let _ = runtime.block_on(previous.changed());
            }
            if cancelled
                .try_recv()
                .is_err_and(|error| error == oneshot::error::TryRecvError::Empty)
            {
                kd_capture::with_platform_context(|| {
                    let mut source = factory();
                    let options = CaptureOptions {
                        target_fps: 60,
                        ..Default::default()
                    };
                    match source.start(&native_id, options) {
                        Ok(mut incoming) => {
                            tracing::info!(desktop, display = %native_id, "shared display capture started");
                            runtime.block_on(async {
                                loop {
                                    tokio::select! {
                                        biased;
                                        _ = &mut cancelled => break,
                                        frame = incoming.recv() => match frame {
                                            Some(frame) => { send.send(frame); }
                                            None => break,
                                        }
                                    }
                                }
                            });
                            if let Err(error) = source.stop() {
                                tracing::warn!(%error, "could not stop shared display capture");
                            }
                            tracing::info!(desktop, display = %native_id, "shared display capture stopped");
                        }
                        Err(error) => {
                            tracing::warn!(desktop, display = %native_id, %error, "could not start shared display capture")
                        }
                    }
                });
            }
            drop(send);
            drop(done);
        });
        let stream = Rc::new(DisplayCapture {
            layout: display.clone(),
            frames,
            cancel: RefCell::new(Some(cancel)),
            retired: Cell::new(false),
        });
        self.streams.insert(
            key,
            Entry {
                stream: Rc::downgrade(&stream),
                stopped,
            },
        );
        Some((stream.frames.subscribe(), stream))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use kd_capture::{Frame, FrameSender, PixelFormat, Rect};
    use std::{
        sync::{
            Arc, Mutex,
            atomic::{AtomicUsize, Ordering},
        },
        time::{Duration, Instant},
    };

    #[derive(Default)]
    struct Probe {
        starts: AtomicUsize,
        stops: AtomicUsize,
        sender: Mutex<Option<FrameSender>>,
    }

    struct Source(Arc<Probe>);

    impl Capturer for Source {
        fn displays(&self) -> kd_capture::Result<Vec<DisplayInfo>> {
            Ok(vec![display()])
        }

        fn display_capture_factory(&self) -> Option<kd_capture::DisplayCaptureFactory> {
            let probe = self.0.clone();
            Some(Box::new(move || Box::new(Source(probe))))
        }

        fn start(&mut self, _: &str, _: CaptureOptions) -> kd_capture::Result<FrameReceiver> {
            let (sender, receiver) = frame_channel();
            let previous = self.0.sender.lock().unwrap().replace(sender);
            assert!(previous.is_none(), "overlapping acquisition");
            self.0.starts.fetch_add(1, Ordering::Release);
            Ok(receiver)
        }

        fn stop(&mut self) -> kd_capture::Result<()> {
            self.0.sender.lock().unwrap().take();
            self.0.stops.fetch_add(1, Ordering::Release);
            Ok(())
        }
    }

    fn display() -> DisplayInfo {
        DisplayInfo {
            id: "display".into(),
            name: "Display".into(),
            width: 2,
            height: 2,
            scale_factor: 1.0,
            position_pixels: Default::default(),
            position_points: Default::default(),
            is_primary: true,
            is_virtual: false,
        }
    }

    async fn count(value: &AtomicUsize, expected: usize) {
        tokio::time::timeout(Duration::from_secs(3), async {
            while value.load(Ordering::Acquire) != expected {
                tokio::task::yield_now().await;
            }
        })
        .await
        .unwrap();
    }

    fn frame(value: u8) -> Frame {
        Frame {
            width: 2,
            height: 2,
            stride: 8,
            format: PixelFormat::Bgra,
            data: vec![value; 16].into(),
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
    async fn one_source_serves_fast_and_slow_subscribers_and_releases_in_order() {
        let probe = Arc::new(Probe::default());
        let source = Source(probe.clone());
        let mut registry = SharedCaptures::default();
        let (mut fast, lease) = registry.subscribe(0, &display(), &source).unwrap();
        let (mut slow, other) = registry.subscribe(0, &display(), &source).unwrap();
        assert!(Rc::ptr_eq(&lease, &other));
        count(&probe.starts, 1).await;
        for value in 1..=20 {
            probe
                .sender
                .lock()
                .unwrap()
                .as_ref()
                .unwrap()
                .send(frame(value));
            let frame = tokio::time::timeout(Duration::from_secs(1), fast.recv())
                .await
                .unwrap()
                .unwrap();
            assert_eq!(frame.data[0], value);
        }
        let last = slow.recv().await.unwrap();
        assert_eq!(last.data[0], 20);
        assert!(last.dirty_rects.is_none());
        drop(other);
        assert_eq!(probe.stops.load(Ordering::Acquire), 0);
        drop(lease);
        let (_, replacement) = registry.subscribe(0, &display(), &source).unwrap();
        count(&probe.starts, 2).await;
        assert_eq!(probe.stops.load(Ordering::Acquire), 1);
        drop(replacement);
        count(&probe.stops, 2).await;
    }
}
