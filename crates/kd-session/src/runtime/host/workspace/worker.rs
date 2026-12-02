use super::{Status, WorkspaceDesktop, native_capture_status};
use kd_capture::{CaptureOptions, Capturer, FrameReceiver, WindowTarget};
use std::{sync::Arc, thread, time::Duration};
use tokio::sync::{Semaphore, mpsc, oneshot};

// The catalog may have to read Start Menu shortcuts and extract cold icons.
pub(super) const DESKTOP_TIMEOUT: Duration = Duration::from_secs(5);
const CAPTURE_TIMEOUT: Duration = Duration::from_secs(11);

type Job = Box<dyn FnOnce(&mut dyn WorkspaceDesktop) + Send>;

#[derive(Clone)]
pub(super) struct DesktopQueue {
    tx: mpsc::UnboundedSender<Job>,
    calls: Arc<Semaphore>,
    restores: Arc<Semaphore>,
}

impl DesktopQueue {
    pub(super) fn new(
        mut desktop: Box<dyn WorkspaceDesktop>,
    ) -> std::io::Result<(Self, oneshot::Receiver<Status>)> {
        let (tx, mut rx) = mpsc::unbounded_channel::<Job>();
        let (finished, done) = oneshot::channel();
        thread::Builder::new()
            .name("workspace.desktop".into())
            .spawn(move || {
                while let Some(job) = rx.blocking_recv() {
                    kd_capture::with_platform_context(|| job(&mut *desktop));
                }
                let status = kd_capture::with_platform_context(|| desktop.restore());
                let _ = finished.send(status);
            })?;
        Ok((
            Self {
                tx,
                // One command may queue behind a geometry read. A timed-out
                // call still occupies its slot until the native call returns.
                calls: Arc::new(Semaphore::new(2)),
                restores: Arc::new(Semaphore::new(1)),
            },
            done,
        ))
    }

    pub(super) async fn call<T: Send + 'static>(
        &self,
        operation: impl FnOnce(&mut dyn WorkspaceDesktop, &dyn Fn() -> bool) -> T + Send + 'static,
    ) -> Result<T, Status> {
        self.call_with_timeout(DESKTOP_TIMEOUT, operation).await
    }

    pub(super) async fn call_with_timeout<T: Send + 'static>(
        &self,
        timeout: Duration,
        operation: impl FnOnce(&mut dyn WorkspaceDesktop, &dyn Fn() -> bool) -> T + Send + 'static,
    ) -> Result<T, Status> {
        if self.restores.available_permits() == 0 {
            return Err(Status::Busy);
        }
        let permit = self
            .calls
            .clone()
            .try_acquire_owned()
            .map_err(|_| Status::Busy)?;
        let (tx, rx) = oneshot::channel();
        self.tx
            .send(Box::new(move |desktop| {
                let result = (!tx.is_closed()).then(|| operation(desktop, &|| tx.is_closed()));
                drop(permit);
                if let Some(result) = result {
                    let _ = tx.send(result);
                }
            }))
            .map_err(|_| Status::SystemDenied)?;
        receive(rx, timeout).await
    }

    pub(super) async fn restore(&self, window: Option<u64>) -> Result<(Status, bool), Status> {
        // Reserve a slot for cleanup even if an earlier desktop call is stuck.
        // This job runs even if the waiter has timed out or disconnected.
        let deadline = tokio::time::Instant::now() + DESKTOP_TIMEOUT;
        let permit = tokio::time::timeout_at(deadline, self.restores.clone().acquire_owned())
            .await
            .map_err(|_| Status::Timeout)?
            .map_err(|_| Status::SystemDenied)?;
        let (tx, rx) = oneshot::channel();
        self.tx
            .send(Box::new(move |desktop| {
                let status = desktop.restore();
                let adjusted = window.is_some_and(|id| desktop.adjusted(id));
                drop(permit);
                let _ = tx.send((status, adjusted));
            }))
            .map_err(|_| Status::SystemDenied)?;
        receive(
            rx,
            deadline.saturating_duration_since(tokio::time::Instant::now()),
        )
        .await
    }

    pub(super) async fn shutdown(self, done: oneshot::Receiver<Status>) {
        drop(self);
        let status = receive(done, DESKTOP_TIMEOUT)
            .await
            .unwrap_or_else(|status| status);
        if status != Status::Success {
            tracing::warn!(?status, "window placement restoration deferred");
        }
    }
}

/// Creates a capture source on the calling worker thread.
pub type CaptureFactory = dyn Fn() -> kd_capture::Result<Box<dyn Capturer>> + Send + Sync;

pub(super) enum Source {
    Display(String),
    Window(WindowTarget),
    VirtualDisplay(u32, WindowTarget),
}

/// Dropping a capture lease asks its worker to stop, even during startup.
pub(in crate::runtime::host) struct CaptureLease {
    _signal: std::sync::mpsc::Sender<()>,
}

#[derive(Clone)]
pub(super) struct CaptureWorker {
    factory: Arc<CaptureFactory>,
    slots: Arc<Semaphore>,
}

impl CaptureWorker {
    pub(super) fn new(factory: Arc<CaptureFactory>) -> Self {
        Self {
            factory,
            // A replacement starts while the current stream is still live.
            slots: Arc::new(Semaphore::new(2)),
        }
    }

    pub(super) async fn start(
        &self,
        source: Source,
    ) -> Result<(FrameReceiver, CaptureLease), Status> {
        let permit = self
            .slots
            .clone()
            .try_acquire_owned()
            .map_err(|_| Status::Busy)?;
        let (signal, stop) = std::sync::mpsc::channel();
        let (tx, rx) = oneshot::channel();
        let factory = self.factory.clone();
        thread::Builder::new()
            .name("workspace.capture".into())
            .spawn(move || {
                let _slot = permit;
                if tx.is_closed() {
                    return;
                }
                let mut capturer = match factory() {
                    Ok(capturer) => capturer,
                    Err(error) => {
                        let _ = tx.send(Err(error));
                        return;
                    }
                };
                let options = CaptureOptions {
                    target_fps: 60,
                    ..Default::default()
                };
                let started = kd_capture::with_platform_context(|| match source {
                    Source::Display(id) => capturer.start(&id, options),
                    Source::Window(target) => capturer.start_window(
                        target,
                        CaptureOptions {
                            show_cursor: true,
                            ..options
                        },
                    ),
                    Source::VirtualDisplay(display, target) => capturer.start_virtual_workspace(
                        display,
                        target,
                        CaptureOptions {
                            show_cursor: true,
                            ..options
                        },
                    ),
                });
                // The lease may already have been dropped while start was blocked.
                if tx.send(started).is_ok() {
                    let _ = stop.recv();
                }
                if let Err(error) = kd_capture::with_platform_context(|| capturer.stop()) {
                    tracing::debug!(%error, "workspace capture stop failed");
                }
            })
            .map_err(|error| {
                tracing::warn!(%error, "could not spawn workspace capture worker");
                Status::SystemDenied
            })?;
        let lease = CaptureLease { _signal: signal };
        let frames = receive(rx, CAPTURE_TIMEOUT).await?.map_err(|error| {
            tracing::debug!(%error, "workspace capture startup failed");
            native_capture_status(&error.into())
        })?;
        Ok((frames, lease))
    }
}

async fn receive<T>(rx: oneshot::Receiver<T>, timeout: Duration) -> Result<T, Status> {
    match tokio::time::timeout(timeout, rx).await {
        Ok(Ok(result)) => Ok(result),
        Ok(Err(_)) => Err(Status::SystemDenied),
        Err(_) => Err(Status::Timeout),
    }
}
