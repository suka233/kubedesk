use std::{
    cell::{Cell, RefCell},
    collections::HashMap,
    rc::{Rc, Weak},
};

use kd_capture::{
    CaptureError, CaptureOptions, Capturer, DisplayInfo, Frame, FrameDemand, FrameReceiver,
    FrameSource, frame_channel,
};
use tokio::sync::{mpsc, oneshot, watch};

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
    window_match: bool,
    frames: FrameSource,
    started: watch::Receiver<bool>,
    resize: mpsc::Sender<Resize>,
    cancel: RefCell<Option<oneshot::Sender<()>>>,
    retired: Cell<bool>,
}

struct Resize {
    size: (u32, u32),
    reply: oneshot::Sender<kd_capture::Result<oneshot::Receiver<Frame>>>,
}

impl DisplayCapture {
    pub(in crate::runtime) fn matches(&self, display: &DisplayInfo) -> bool {
        self.layout.id == display.id
            && (self.window_match
                || (self.layout.width, self.layout.height) == (display.width, display.height)
                    && (cfg!(target_os = "macos")
                        || self.layout.position_pixels == display.position_pixels))
    }

    pub(in crate::runtime) fn window_match(&self) -> bool {
        self.window_match
    }

    pub(in crate::runtime) fn subscribe(&self) -> FrameReceiver {
        self.frames.subscribe(FrameDemand::default())
    }

    pub(in crate::runtime) async fn started(&self) -> bool {
        self.started
            .clone()
            .wait_for(|&started| started)
            .await
            .is_ok()
    }

    pub(in crate::runtime) async fn update_size(
        &self,
        size: (u32, u32),
    ) -> kd_capture::Result<Frame> {
        let (reply, result) = oneshot::channel();
        let closed = || CaptureError::Platform("display capture ended while changing size".into());
        self.resize
            .send(Resize { size, reply })
            .await
            .map_err(|_| closed())?;
        result
            .await
            .map_err(|_| closed())??
            .await
            .map_err(|_| closed())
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
    pub(super) fn existing(&self, desktop: u64, display: &str) -> Option<Rc<DisplayCapture>> {
        self.streams
            .get(&(desktop, display.to_owned()))?
            .stream
            .upgrade()
    }

    pub(super) fn subscribe(
        &mut self,
        desktop: u64,
        display: &DisplayInfo,
        source: &dyn Capturer,
        window_match: bool,
        demand: FrameDemand,
    ) -> Option<(FrameReceiver, Rc<DisplayCapture>)> {
        let factory = source.display_capture_factory()?;
        self.streams.retain(|_, entry| {
            entry.stream.strong_count() > 0 || entry.stopped.has_changed().is_ok()
        });
        let key = (desktop, display.id.clone());
        let previous = self.streams.get(&key);
        if let Some(stream) = previous.and_then(|entry| entry.stream.upgrade()) {
            if stream.matches(display) && !stream.retired() && !stream.frames.is_closed() {
                return Some((stream.frames.subscribe(demand), stream));
            }
            stream.retire();
        }

        let mut previous = previous.map(|entry| entry.stopped.clone());
        let (done, stopped) = watch::channel(());
        let (ready, started) = watch::channel(false);
        let (cancel, mut cancelled) = oneshot::channel();
        let (resize, mut resizes) = mpsc::channel::<Resize>(1);
        let (send, frames) = frame_channel();
        let frames = frames.into_source();
        let receiver = frames.subscribe(demand);
        let mut demands = send.demand_changes();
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
                let mut source = kd_capture::with_platform_context(factory);
                let mut demand = capture_demand(*demands.borrow_and_update(), window_match);
                let mut options = CaptureOptions {
                    target_fps: demand.target_fps,
                    ..Default::default()
                };
                match kd_capture::with_platform_context(|| source.start(&native_id, options)) {
                    Ok(mut incoming) => {
                        incoming.set_demand(demand);
                        ready.send_replace(true);
                        tracing::info!(desktop, display = %native_id, "shared display capture started");
                        runtime.block_on(async {
                            loop {
                                incoming.set_timing_enabled(send.timing_enabled());
                                tokio::select! {
                                    biased;
                                    _ = &mut cancelled => break,
                                    Ok(()) = demands.changed() => {
                                        demand = capture_demand(*demands.borrow_and_update(), window_match);
                                        if options.target_fps != demand.target_fps {
                                            options.target_fps = demand.target_fps;
                                            match kd_capture::with_platform_context(|| {
                                                source.stop()?;
                                                source.start(&native_id, options)
                                            }) {
                                                Ok(frames) => incoming = frames,
                                                Err(error) => {
                                                    tracing::warn!(desktop, display = %native_id, %error, "could not change shared display capture rate");
                                                    break;
                                                }
                                            }
                                        }
                                        incoming.set_demand(demand);
                                    }
                                    Some(Resize { size, reply }) = resizes.recv() => {
                                        if !reply.is_closed() {
                                            let result = kd_capture::with_platform_context(|| {
                                                source.update_display_size(size, options)
                                            });
                                            let _ = reply.send(result);
                                        }
                                    }
                                    frame = incoming.recv() => match frame {
                                        Some(frame) => {
                                            let dxgi = incoming.take_timing_with_stages(frame.timestamp)
                                                .and_then(|(_, _, stages)| stages);
                                            send.send_with_timing(frame, dxgi);
                                        }
                                        None => break,
                                    }
                                }
                            }
                        });
                        // Tell subscribers about capture end even if native shutdown is slow.
                        drop(send);
                        drop(resizes);
                        if let Err(error) = kd_capture::with_platform_context(|| source.stop()) {
                            tracing::warn!(%error, "could not stop shared display capture");
                        }
                        tracing::info!(desktop, display = %native_id, "shared display capture stopped");
                    }
                    Err(error) => {
                        tracing::warn!(desktop, display = %native_id, %error, "could not start shared display capture");
                    }
                }
            }
            drop(done);
        });
        let stream = Rc::new(DisplayCapture {
            layout: display.clone(),
            window_match,
            frames,
            started,
            resize,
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
        Some((receiver, stream))
    }
}

fn capture_demand(demand: FrameDemand, window_match: bool) -> FrameDemand {
    FrameDemand {
        target_fps: if window_match || demand.target_fps == 0 {
            60
        } else {
            demand.target_fps.min(120)
        },
        accepts_native: demand.accepts_native && !window_match,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use kd_capture::{CpuFrame, DxgiCaptureTiming, Frame, FrameSender, PixelFormat, Rect};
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
        fps: AtomicUsize,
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

        fn start(&mut self, _: &str, options: CaptureOptions) -> kd_capture::Result<FrameReceiver> {
            let (sender, receiver) = frame_channel();
            let previous = self.0.sender.lock().unwrap().replace(sender);
            assert!(previous.is_none(), "overlapping acquisition");
            self.0
                .fps
                .store(options.target_fps as usize, Ordering::Release);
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
        CpuFrame {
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
        .into()
    }

    #[tokio::test]
    async fn one_source_serves_fast_and_slow_subscribers_and_releases_in_order() {
        let probe = Arc::new(Probe::default());
        let source = Source(probe.clone());
        let mut registry = SharedCaptures::default();
        let (mut fast, lease) = registry
            .subscribe(0, &display(), &source, false, FrameDemand::default())
            .unwrap();
        let (mut slow, other) = registry
            .subscribe(0, &display(), &source, false, FrameDemand::default())
            .unwrap();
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
        let (_, replacement) = registry
            .subscribe(0, &display(), &source, false, FrameDemand::default())
            .unwrap();
        count(&probe.starts, 2).await;
        assert_eq!(probe.stops.load(Ordering::Acquire), 1);
        drop(replacement);
        count(&probe.stops, 2).await;
    }

    #[tokio::test]
    async fn shared_capture_passes_the_largest_active_fps_to_the_backend() {
        let probe = Arc::new(Probe::default());
        let source = Source(probe.clone());
        let mut registry = SharedCaptures::default();
        let slow = FrameDemand {
            target_fps: 30,
            accepts_native: false,
        };
        let fast = FrameDemand {
            target_fps: 120,
            accepts_native: true,
        };
        let (slow_viewer, lease) = registry
            .subscribe(0, &display(), &source, false, slow)
            .unwrap();
        count(&probe.starts, 1).await;
        assert_eq!(probe.fps.load(Ordering::Acquire), 30);
        let (fast_viewer, other) = registry
            .subscribe(0, &display(), &source, false, fast)
            .unwrap();
        assert!(Rc::ptr_eq(&lease, &other));
        count(&probe.starts, 2).await;
        assert_eq!(probe.fps.load(Ordering::Acquire), 120);
        drop(fast_viewer);
        count(&probe.starts, 3).await;
        assert_eq!(probe.fps.load(Ordering::Acquire), 30);
        drop(slow_viewer);
        drop(other);
        drop(lease);
    }

    #[tokio::test]
    async fn shared_capture_forwards_source_timing_only_to_measuring_subscribers() {
        let probe = Arc::new(Probe::default());
        let source = Source(probe.clone());
        let mut registry = SharedCaptures::default();
        let (mut measured, lease) = registry
            .subscribe(0, &display(), &source, false, FrameDemand::default())
            .unwrap();
        let mut normal = lease.subscribe();
        measured.enable_timing();
        count(&probe.starts, 1).await;
        let stages = DxgiCaptureTiming {
            acquire_wait_us: 23,
            ..Default::default()
        };
        let received = tokio::time::timeout(Duration::from_secs(2), async {
            loop {
                probe
                    .sender
                    .lock()
                    .unwrap()
                    .as_ref()
                    .unwrap()
                    .send_with_timing(frame(1), Some(stages));
                let frame = measured.recv().await.unwrap();
                if let Some((_, _, Some(dxgi))) = measured.take_timing_with_stages(frame.timestamp)
                {
                    break dxgi;
                }
            }
        })
        .await
        .unwrap();
        assert_eq!(received, stages);
        let frame = normal.recv().await.unwrap();
        assert!(normal.take_timing_with_stages(frame.timestamp).is_none());
    }
}
