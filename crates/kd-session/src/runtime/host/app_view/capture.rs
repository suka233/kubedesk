use std::{cell::RefCell, rc::Rc, sync::Mutex, thread, time::Duration};

use kd_capture::{
    AppStageCapture, AppWindowCapture, DisplayCaptureFactory, FrameReceiver, FrameSender,
};

use super::{CaptureError, CaptureOptions, Capturer, Instant, Weak, watch};

const RETRY_DELAY: Duration = Duration::from_millis(100);
const RETRY_LOG_INTERVAL: Duration = Duration::from_secs(5);
const FIRST_FRAME_TIMEOUT: Duration = Duration::from_secs(30);
const STAGE_LAYOUT_TIMEOUT: Duration = Duration::from_secs(2);
static LAST_RETRY_LOG: Mutex<Option<Instant>> = Mutex::new(None);

fn log_retry() -> bool {
    let mut last = LAST_RETRY_LOG.lock().expect("app view retry log");
    let now = Instant::now();
    if last.is_some_and(|last| now.duration_since(last) < RETRY_LOG_INTERVAL) {
        return false;
    }
    *last = Some(now);
    true
}

#[derive(Clone, Copy)]
pub(super) struct CaptureTiming {
    pub(super) request_id: u64,
    pub(super) requested: Instant,
    pub(super) display_ready: Instant,
}

#[derive(Clone, PartialEq)]
pub(super) enum Target {
    Application {
        display: u32,
        pid: u32,
        id: Option<String>,
    },
    Window(AppWindowCapture),
    Stage(AppStageCapture),
}

impl Target {
    fn start(
        &self,
        source: &mut dyn Capturer,
        options: CaptureOptions,
    ) -> kd_capture::Result<FrameReceiver> {
        match self {
            Self::Application { display, pid, id } => {
                let info = source.app_view_display_info(*display)?;
                if let Some(id) = id
                    && *id != info.id
                {
                    return Err(CaptureError::DisplayNotFound(id.clone()));
                }
                source.start_application_on_display(*display, *pid, options)
            }
            Self::Window(region) => source.start_app_window(region, options),
            Self::Stage(stage) => source.start_app_stage(stage, options),
        }
    }

    fn update(&self, source: &mut dyn Capturer) -> kd_capture::Result<()> {
        match self {
            Self::Window(region) => source.update_app_window(region),
            Self::Stage(stage) => source.update_app_stage(stage),
            Self::Application { .. } => unreachable!("application capture is replaced to resize"),
        }
    }

    fn layout_generation(&self) -> Option<u64> {
        match self {
            Self::Stage(stage) => Some(stage.generation),
            _ => None,
        }
    }

    fn ids(&self) -> (u32, u32, Option<u64>) {
        match self {
            Self::Application { display, pid, .. } => (*display, *pid, None),
            Self::Stage(stage) => (stage.display, stage.pid, None),
            Self::Window(region) => (
                region.display,
                region.windows[0].owner_pid,
                Some(region.windows[0].id),
            ),
        }
    }
}

#[derive(Clone, Default)]
struct Startup {
    delayed: bool,
    result: Option<kd_capture::Result<()>>,
}

pub(in crate::runtime::host) struct AppViewStream {
    pub(in crate::runtime::host) frames: FrameReceiver,
    updates: RefCell<Option<watch::Sender<Option<Target>>>>,
    startup: watch::Receiver<Startup>,
    stopped: watch::Receiver<()>,
}

impl AppViewStream {
    pub(super) fn start(
        factory: DisplayCaptureFactory,
        target: Target,
        options: CaptureOptions,
        timing: CaptureTiming,
        mut previous: Option<watch::Receiver<()>>,
    ) -> Rc<Self> {
        let (send, frames) = kd_capture::frame_channel();
        let (updates, receive_updates) = watch::channel(None);
        let (ready, startup) = watch::channel(Startup::default());
        let (done, stopped) = watch::channel(());
        let runtime = tokio::runtime::Handle::current();
        let queued = Instant::now();
        tokio::task::spawn_blocking(move || {
            if let Some(previous) = &mut previous {
                let _ = runtime.block_on(previous.changed());
            }
            if receive_updates.has_changed().is_ok() {
                let mut source = kd_capture::with_platform_context(factory);
                Worker {
                    target,
                    options,
                    timing,
                    queued,
                    updates: receive_updates,
                    ready,
                    send,
                }
                .run(&runtime, &mut *source);
                kd_capture::with_platform_context(|| drop(source));
            }
            drop(done);
        });
        Rc::new(Self {
            frames,
            updates: RefCell::new(Some(updates)),
            startup,
            stopped,
        })
    }

    pub(super) async fn prepared(&self) -> kd_capture::Result<()> {
        self.startup
            .clone()
            .wait_for(|state| state.delayed || state.result.is_some())
            .await
            .map_err(|_| CaptureError::Platform("app view capture worker ended".into()))?
            .result
            .clone()
            .unwrap_or(Ok(()))
    }

    pub(in crate::runtime::host) async fn delayed(&self) {
        if self
            .startup
            .clone()
            .wait_for(|state| state.delayed)
            .await
            .is_err()
        {
            std::future::pending::<()>().await;
        }
    }

    pub(in crate::runtime::host) fn error(&self) -> Option<CaptureError> {
        self.startup
            .borrow()
            .result
            .as_ref()?
            .as_ref()
            .err()
            .cloned()
    }

    pub(super) fn update(&self, region: Target) {
        if let Some(updates) = self.updates.borrow().as_ref() {
            updates.send_replace(Some(region));
        }
    }

    pub(in crate::runtime::host) fn stop(&self) {
        self.updates.take();
    }

    pub(super) fn stopped(&self) -> watch::Receiver<()> {
        self.stopped.clone()
    }
}

#[derive(Default)]
pub(super) struct StreamSlot {
    pub(super) stream: Weak<AppViewStream>,
    pub(super) stopped: Option<watch::Receiver<()>>,
}

impl StreamSlot {
    pub(super) fn set(&mut self, stream: &Rc<AppViewStream>) {
        self.stream = Rc::downgrade(stream);
        self.stopped = Some(stream.stopped.clone());
    }

    pub(super) fn active(&self) -> Option<Rc<AppViewStream>> {
        self.stream
            .upgrade()
            .filter(|stream| stream.updates.borrow().is_some())
    }

    pub(super) fn stop(&self) -> Option<watch::Receiver<()>> {
        if let Some(stream) = self.stream.upgrade() {
            stream.stop();
        }
        self.stopped.clone()
    }

    pub(super) fn stopping(&self) -> bool {
        self.stopped
            .as_ref()
            .is_some_and(|stopped| stopped.has_changed().is_ok())
    }
}

pub(super) async fn wait_stopped(stops: Vec<watch::Receiver<()>>) {
    for mut stopped in stops {
        let _ = stopped.changed().await;
    }
}

struct Worker {
    target: Target,
    options: CaptureOptions,
    timing: CaptureTiming,
    queued: Instant,
    updates: watch::Receiver<Option<Target>>,
    ready: watch::Sender<Startup>,
    send: FrameSender,
}

impl Worker {
    fn run(mut self, runtime: &tokio::runtime::Handle, source: &mut dyn Capturer) {
        let worker_started = Instant::now();
        let (native_display, pid, window_id) = self.target.ids();
        let mut attempts = 0;
        while self.updates.has_changed().is_ok() {
            if let Some(region) = self.updates.borrow_and_update().clone() {
                self.target = region;
            }
            attempts += 1;
            let outcome =
                kd_capture::with_platform_context(|| self.target.start(source, self.options));
            let failure = match outcome {
                Ok(mut incoming) => {
                    let stream_ready = Instant::now();
                    let content_ready = source.app_view_content_ready();
                    if self.updates.has_changed().is_ok() {
                        self.ready.send_modify(|state| state.result = Some(Ok(())));
                    }
                    let timing = self.timing;
                    let queued = self.queued;
                    let result =
                        runtime.block_on(self.forward(source, &mut incoming, |first_frame| {
                            let elapsed = |instant: Instant| {
                                instant
                                    .saturating_duration_since(timing.requested)
                                    .as_millis() as u64
                            };
                            tracing::info!(
                                native_display, pid, ?window_id, attempts,
                                request_id = timing.request_id,
                                display_ready_ms = elapsed(timing.display_ready),
                                capture_queued_ms = elapsed(queued),
                                worker_started_ms = elapsed(worker_started),
                                content_ready_ms = ?content_ready.map(elapsed),
                                stream_ready_ms = elapsed(stream_ready),
                                first_frame_ms = elapsed(first_frame),
                                "app view capture first frame"
                            );
                        }));
                    if let Err(error) = kd_capture::with_platform_context(|| source.stop()) {
                        tracing::warn!(native_display, ?window_id, %error, "could not stop app view capture");
                    }
                    tracing::debug!(native_display, ?window_id, "app view capture stopped");
                    let Err(error) = result else { break };
                    error
                }
                Err(error) => error,
            };
            if self.updates.has_changed().is_err() {
                break;
            }
            if !matches!(failure, CaptureError::Timeout(_)) {
                tracing::warn!(native_display, pid, ?window_id, %failure, "could not start app view capture");
                self.ready
                    .send_modify(|state| state.result = Some(Err(failure)));
                break;
            }
            self.ready
                .send_if_modified(|state| !std::mem::replace(&mut state.delayed, true));
            if log_retry() {
                tracing::warn!(
                    native_display, pid, ?window_id, attempts, %failure,
                    waited_ms = self.queued.elapsed().as_millis() as u64,
                    "waiting for app view capture"
                );
            }
            thread::sleep(RETRY_DELAY);
        }
    }

    async fn forward(
        &mut self,
        source: &mut dyn Capturer,
        incoming: &mut FrameReceiver,
        first_frame: impl FnOnce(Instant),
    ) -> kd_capture::Result<()> {
        let mut first_frame = Some(first_frame);
        let deadline = tokio::time::Instant::now() + FIRST_FRAME_TIMEOUT;
        let mut layout_deadline = None;
        loop {
            tokio::select! {
                biased;
                update = self.updates.changed() => {
                    if update.is_err() {
                        return Ok(());
                    }
                    let region = self.updates.borrow_and_update().clone();
                    if let Some(region) = region {
                        if let Some(generation) = region.layout_generation()
                            && self.target.layout_generation() != Some(generation)
                        {
                            layout_deadline = Some(tokio::time::Instant::now() + STAGE_LAYOUT_TIMEOUT);
                        }
                        kd_capture::with_platform_context(|| region.update(source))?;
                        self.target = region;
                    }
                }
                () = tokio::time::sleep_until(deadline), if first_frame.is_some() => {
                    return Err(CaptureError::Timeout("waiting for the first app view frame"));
                }
                () = async {
                    if let Some(deadline) = layout_deadline {
                        tokio::time::sleep_until(deadline).await;
                    } else {
                        std::future::pending::<()>().await;
                    }
                } => {
                    // A still stage can finish recompositing before ScreenCaptureKit
                    // applies the update. Reopen the capture to obtain its current surface.
                    return Err(CaptureError::Timeout("waiting for the new app stage layout"));
                }
                frame = incoming.recv_with_layout() => {
                    let Some((frame, generation)) = frame else {
                        return Err(incoming.terminal_error().unwrap_or_else(|| {
                            CaptureError::Platform("app view capture stream closed".into())
                        }));
                    };
                    if let Some(expected) = self.target.layout_generation() {
                        if generation != expected {
                            continue;
                        }
                        layout_deadline = None;
                    }
                    if !self.send.send_with_layout(frame, generation) {
                        return Ok(());
                    }
                    if let Some(first_frame) = first_frame.take() {
                        first_frame(Instant::now());
                    }
                }
            }
        }
    }
}
