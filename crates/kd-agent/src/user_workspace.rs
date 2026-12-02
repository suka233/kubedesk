//! Authenticated local operations for the logged-in Windows desktop and service journal.

use crate::{
    helper::WindowCapture,
    protocol::{self, Frame as FrameHeader},
    user_rpc::{self, Endpoint, Operation as Rpc},
    windows::process,
};
use kd_core::{
    WorkspaceAdjustment,
    internal::{
        Desktop, NativeWorkspaceWindow, Registry,
        journal::{self, Record, Store},
        kd_capture::{
            self as capture, CaptureOptions, Capturer, DisplayInfo, Frame, FrameReceiver,
            WindowTarget,
        },
        kd_proto::v1::{self as wire, Feature, WorkspaceStatus as Status},
        kd_session::runtime::{
            WorkspaceDesktop, WorkspaceGeometry, WorkspaceScreenshotBackend, WorkspaceSelection,
        },
    },
};
use prost::Message;
use serde::{Deserialize, Serialize};
use std::{
    collections::HashMap,
    io,
    sync::{
        Arc, Mutex, Weak,
        atomic::{AtomicBool, AtomicU64, Ordering},
    },
    thread,
    time::{Duration, Instant},
};
use tokio::sync::{OnceCell, Semaphore};

#[derive(Debug, Serialize, Deserialize)]
pub enum Operation {
    Ready,
    Open,
    Desktop { id: u64, action: Action },
    Close { id: u64 },
    Capture { desktop: u64, window: u64, fps: u32 },
    Frame { id: u64 },
    StopCapture { id: u64 },
    ClipboardImage,
    Journal(JournalOperation),
}

#[derive(Debug, Serialize, Deserialize)]
pub enum Action {
    Catalog,
    Select(u64),
    Geometry(u64),
    Focus {
        window: u64,
        allow_input: bool,
    },
    Resize(u64),
    Restore,
    App {
        feature: i32,
        app: u64,
    },
    Close(u64),
    PrepareZoom {
        window: u64,
        allow_input: bool,
    },
    Zoom {
        window: u64,
        level: i32,
        relative: bool,
    },
}

#[derive(Debug, Serialize, Deserialize)]
pub enum JournalOperation {
    Load(NativeWorkspaceWindow),
    Write,
    Remove(NativeWorkspaceWindow),
    Records,
}

struct RemoteJournal(Weak<Endpoint>);

impl RemoteJournal {
    fn call(&self, operation: JournalOperation, blob: Vec<u8>) -> Result<Vec<u8>, journal::Error> {
        Ok(self
            .0
            .upgrade()
            .ok_or_else(user_rpc::unavailable)?
            .blocking(Rpc::Workspace(Operation::Journal(operation)), blob)?)
    }
}

impl Store for RemoteJournal {
    fn load(&self, window: NativeWorkspaceWindow) -> Result<Option<Record>, journal::Error> {
        Ok(user_rpc::decode(
            &self.call(JournalOperation::Load(window), Vec::new())?,
        )?)
    }

    fn write(&self, record: &Record) -> Result<(), journal::Error> {
        self.call(JournalOperation::Write, user_rpc::encode(record)?)?;
        Ok(())
    }

    fn remove(&self, window: NativeWorkspaceWindow) -> Result<(), journal::Error> {
        self.call(JournalOperation::Remove(window), Vec::new())?;
        Ok(())
    }

    fn records(&self) -> Result<Vec<Record>, journal::Error> {
        Ok(user_rpc::decode(
            &self.call(JournalOperation::Records, Vec::new())?,
        )?)
    }
}

#[derive(Default)]
pub(crate) struct Server {
    pub(crate) journal: Option<journal::Journal>,
    registry: OnceCell<Option<Arc<Registry>>>,
    desktop_gate: tokio::sync::Mutex<bool>,
    desktops: Mutex<HashMap<u64, Arc<Mutex<Desktop>>>>,
    captures: Mutex<HashMap<u64, Arc<WindowCapture>>>,
    next: AtomicU64,
}

async fn blocking<T: Send + 'static>(
    operation: impl FnOnce() -> io::Result<T> + Send + 'static,
) -> io::Result<T> {
    tokio::task::spawn_blocking(operation)
        .await
        .map_err(io::Error::other)?
}

impl Server {
    async fn registry(&self, peer: Weak<Endpoint>) -> Option<Arc<Registry>> {
        let mut ready = self.desktop_gate.lock().await;
        if !process::workspace_desktop() {
            *ready = false;
            return None;
        }
        let registry = self
            .registry
            .get_or_init(|| Registry::open(Arc::new(RemoteJournal(peer))))
            .await
            .as_ref()?;
        if !*ready {
            let desktops: Vec<_> = self
                .desktops
                .lock()
                .expect("workspace desktops")
                .values()
                .cloned()
                .collect();
            if !desktops.is_empty() {
                let _ = blocking(move || {
                    for desktop in desktops {
                        desktop.lock().expect("workspace desktop").restore();
                    }
                    Ok(())
                })
                .await;
            }
            *ready = true;
        }
        Some(registry.clone())
    }

    fn desktop(&self, id: u64) -> io::Result<Arc<Mutex<Desktop>>> {
        self.desktops
            .lock()
            .expect("workspace desktops")
            .get(&id)
            .cloned()
            .ok_or_else(user_rpc::unavailable)
    }

    pub(crate) async fn handle(
        &self,
        native: bool,
        peer: Weak<Endpoint>,
        op: Operation,
        blob: Vec<u8>,
    ) -> io::Result<Vec<u8>> {
        if let Operation::Journal(operation) = op {
            let journal = self
                .journal
                .as_ref()
                .filter(|_| !native)
                .ok_or_else(user_rpc::unavailable)?;
            return match operation {
                JournalOperation::Load(window) => {
                    user_rpc::encode(&journal.load(window).map_err(io::Error::other)?)
                }
                JournalOperation::Write => {
                    journal
                        .write(&user_rpc::decode(&blob)?)
                        .map_err(io::Error::other)?;
                    Ok(Vec::new())
                }
                JournalOperation::Remove(window) => {
                    journal.remove(window).map_err(io::Error::other)?;
                    Ok(Vec::new())
                }
                JournalOperation::Records => {
                    user_rpc::encode(&journal.records().map_err(io::Error::other)?)
                }
            };
        }
        if !native {
            return Err(user_rpc::unavailable());
        }
        // Cleanup stays possible on the user's own desktop after it stops receiving input.
        if !matches!(
            op,
            Operation::Ready
                | Operation::Desktop {
                    action: Action::Restore,
                    ..
                }
                | Operation::Close { .. }
                | Operation::StopCapture { .. }
        ) && !process::workspace_desktop()
        {
            return Err(user_rpc::unavailable());
        }
        match op {
            Operation::Ready => user_rpc::encode(&self.registry(peer).await.is_some()),
            Operation::Open => {
                let registry = self
                    .registry(peer)
                    .await
                    .ok_or_else(user_rpc::unavailable)?;
                let mut desktops = self.desktops.lock().expect("workspace desktops");
                if desktops.len() >= 16 {
                    return Err(io::Error::new(
                        io::ErrorKind::WouldBlock,
                        "too many window workspaces",
                    ));
                }
                let id = self.next.fetch_add(1, Ordering::Relaxed);
                desktops.insert(
                    id,
                    Arc::new(Mutex::new(Desktop::for_user_helper(
                        registry,
                        id.to_string(),
                    ))),
                );
                user_rpc::encode(&id)
            }
            Operation::Desktop { id, action } => {
                let desktop = self.desktop(id)?;
                blocking(move || {
                    let mut desktop = desktop.lock().expect("workspace desktop");
                    if !matches!(action, Action::Restore) && !process::workspace_desktop() {
                        return Err(user_rpc::unavailable());
                    }
                    desktop_call(&mut desktop, action, &blob)
                })
                .await
            }
            Operation::Close { id } => {
                let desktop = self
                    .desktops
                    .lock()
                    .expect("workspace desktops")
                    .remove(&id);
                blocking(move || {
                    drop(desktop);
                    Ok(Vec::new())
                })
                .await
            }
            Operation::Capture {
                desktop,
                window,
                fps,
            } => {
                static STARTS: Semaphore = Semaphore::const_new(16);
                let _permit = STARTS.try_acquire().map_err(|_| user_rpc::unavailable())?;
                let desktop = self.desktop(desktop)?;
                let target = blocking(move || {
                    desktop
                        .lock()
                        .expect("workspace desktop")
                        .capture_target(window)
                        .map_err(|status| io::Error::other(status.as_str_name()))
                })
                .await?;
                let capture = WindowCapture::start(target, fps).await?;
                let mut captures = self.captures.lock().expect("workspace captures");
                if captures.len() >= 16 || !process::workspace_desktop() {
                    return Err(user_rpc::unavailable());
                }
                let id = self.next.fetch_add(1, Ordering::Relaxed);
                captures.insert(id, Arc::new(capture));
                user_rpc::encode(&id)
            }
            Operation::Frame { id } => {
                let capture = self
                    .captures
                    .lock()
                    .expect("workspace captures")
                    .get(&id)
                    .cloned()
                    .ok_or_else(user_rpc::unavailable)?;
                let mut frames = capture.frames.lock().await;
                match tokio::time::timeout(Duration::from_millis(100), frames.recv()).await {
                    Ok(Some(frame)) => pack_frame(&frame),
                    Ok(None) => Err(user_rpc::unavailable()),
                    Err(_) => Ok(Vec::new()),
                }
            }
            Operation::StopCapture { id } => {
                self.captures
                    .lock()
                    .expect("workspace captures")
                    .remove(&id);
                Ok(Vec::new())
            }
            Operation::ClipboardImage => {
                blocking(move || {
                    if !process::workspace_desktop() {
                        return Err(user_rpc::unavailable());
                    }
                    kd_clipboard::clipboard()
                        .and_then(|clipboard| clipboard.write_image(&blob))
                        .map_err(io::Error::other)?;
                    Ok(Vec::new())
                })
                .await
            }
            Operation::Journal(_) => unreachable!(),
        }
    }
}

fn desktop_call(desktop: &mut Desktop, action: Action, blob: &[u8]) -> io::Result<Vec<u8>> {
    let status = match action {
        Action::Catalog => {
            let response = match desktop.catalog() {
                Ok(catalog) => wire::WorkspaceResponse {
                    status: Status::Success as i32,
                    catalog: Some(catalog),
                    ..Default::default()
                },
                Err(status) => wire::WorkspaceResponse {
                    status: status as i32,
                    ..Default::default()
                },
            };
            return Ok(response.encode_to_vec());
        }
        Action::Select(window) => {
            let (status, window) = match desktop.select(window) {
                Ok(selection) => (Status::Success, selection.window.encode_to_vec()),
                Err(status) => (status, Vec::new()),
            };
            let mut output = (status as i32).to_le_bytes().to_vec();
            output.extend(window);
            return Ok(output);
        }
        Action::Geometry(window) => {
            let result = desktop
                .geometry(window)
                .map(|rect| [rect.x, rect.y, rect.width, rect.height])
                .map_err(|status| status as i32);
            return user_rpc::encode(&result);
        }
        Action::Focus {
            window,
            allow_input,
        } => desktop.focus(window, allow_input),
        Action::Resize(window) => {
            let screen = wire::WorkspaceScreen::decode(blob).map_err(io::Error::other)?;
            desktop.resize(window, &screen)
        }
        Action::Restore => desktop.restore(),
        Action::App { feature, app } => desktop.app_action(
            Feature::try_from(feature).unwrap_or(Feature::Unspecified),
            app,
        ),
        Action::Close(window) => desktop.close_window(window),
        Action::PrepareZoom {
            window,
            allow_input,
        } => {
            return Ok(desktop
                .prepare_zoom(window, allow_input)
                .map_or_else(Vec::new, |zoom| zoom.encode_to_vec()));
        }
        Action::Zoom {
            window,
            level,
            relative,
        } => {
            let (status, zoom) = desktop.zoom(window, level, relative);
            return Ok(wire::WorkspaceResponse {
                status: status as i32,
                zoom,
                ..Default::default()
            }
            .encode_to_vec());
        }
    };
    user_rpc::encode(&(status as i32, desktop.adjustment()))
}

fn pack_frame(frame: &Frame) -> io::Result<Vec<u8>> {
    frame.validate().map_err(io::Error::other)?;
    let metadata = user_rpc::encode(&FrameHeader {
        width: frame.width,
        height: frame.height,
        stride: frame.stride,
        format: frame.format.into(),
    })?;
    if 4 + metadata.len() + frame.data.len() > protocol::MAX_BLOB {
        return Err(io::Error::new(
            io::ErrorKind::InvalidData,
            "workspace frame exceeds the local pipe limit",
        ));
    }
    let mut bytes = Vec::with_capacity(4 + metadata.len() + frame.data.len());
    bytes.extend((metadata.len() as u32).to_le_bytes());
    bytes.extend(metadata);
    bytes.extend_from_slice(&frame.data);
    Ok(bytes)
}

fn unpack_frame(mut bytes: Vec<u8>) -> io::Result<Frame> {
    let invalid = || io::Error::new(io::ErrorKind::InvalidData, "invalid workspace frame");
    let length = u32::from_le_bytes(
        bytes
            .get(..4)
            .and_then(|bytes| bytes.try_into().ok())
            .ok_or_else(invalid)?,
    ) as usize;
    let size = 4 + length;
    let meta: FrameHeader = user_rpc::decode(bytes.get(4..size).ok_or_else(invalid)?)?;
    let frame = Frame {
        width: meta.width,
        height: meta.height,
        stride: meta.stride,
        format: meta.format.into(),
        data: bytes.split_off(size).into(),
        timestamp: Instant::now(),
        dirty_rects: None,
    };
    frame.validate().map_err(io::Error::other)?;
    Ok(frame)
}

pub(crate) struct Lease {
    pub(crate) peer: Arc<Endpoint>,
    id: Mutex<Option<u64>>,
}

impl Lease {
    pub(crate) fn new(peer: Arc<Endpoint>) -> Self {
        Self {
            peer,
            id: Mutex::new(None),
        }
    }

    fn id(&self) -> io::Result<u64> {
        let mut id = self.id.lock().expect("workspace lease");
        if let Some(id) = *id {
            return Ok(id);
        }
        let opened = user_rpc::decode(&self.call(Operation::Open, Vec::new())?)?;
        *id = Some(opened);
        Ok(opened)
    }

    fn call(&self, operation: Operation, blob: Vec<u8>) -> io::Result<Vec<u8>> {
        self.peer.blocking(Rpc::Workspace(operation), blob)
    }
}

impl Drop for Lease {
    fn drop(&mut self) {
        if let Some(id) = *self.id.get_mut().expect("workspace lease") {
            self.peer.notify(Rpc::Workspace(Operation::Close { id }));
        }
    }
}

fn status(value: i32) -> Status {
    Status::try_from(value).unwrap_or(Status::SystemDenied)
}

fn io_status(error: io::Error) -> Status {
    tracing::debug!(%error, "interactive workspace request failed");
    match error.kind() {
        io::ErrorKind::NotConnected => Status::Unavailable,
        io::ErrorKind::TimedOut => Status::Timeout,
        io::ErrorKind::PermissionDenied => Status::PermissionDenied,
        _ => Status::SystemDenied,
    }
}

pub(crate) struct DesktopProxy {
    pub(crate) lease: Arc<Lease>,
    pub(crate) session: String,
    pub(crate) events: tokio::sync::broadcast::Sender<kd_core::HostEvent>,
    pub(crate) adjusted: Option<WorkspaceAdjustment>,
}

impl DesktopProxy {
    fn call(&self, action: Action, blob: Vec<u8>) -> Result<Vec<u8>, Status> {
        let id = self.lease.id().map_err(io_status)?;
        self.lease
            .call(Operation::Desktop { id, action }, blob)
            .map_err(io_status)
    }

    fn change(&mut self, action: Action, blob: Vec<u8>) -> Status {
        let result: Result<(i32, Option<WorkspaceAdjustment>), Status> = self
            .call(action, blob)
            .and_then(|bytes| user_rpc::decode(&bytes).map_err(io_status));
        match result {
            Ok((value, notice)) => {
                if self.adjusted != notice {
                    self.adjusted = notice.clone();
                    let _ = self.events.send(kd_core::HostEvent::WorkspaceAdjusted {
                        session_id: self.session.clone(),
                        window: notice,
                    });
                }
                status(value)
            }
            Err(error) => error,
        }
    }
}

impl WorkspaceDesktop for DesktopProxy {
    fn catalog(&mut self) -> Result<wire::WorkspaceCatalog, Status> {
        let bytes = self.call(Action::Catalog, Vec::new())?;
        let response =
            wire::WorkspaceResponse::decode(bytes.as_slice()).map_err(|_| Status::SystemDenied)?;
        let status = response.status();
        response.catalog.ok_or(status)
    }

    fn select(&mut self, id: u64) -> Result<WorkspaceSelection, Status> {
        let bytes = self.call(Action::Select(id), Vec::new())?;
        let (code, window) = bytes.split_at_checked(4).ok_or(Status::SystemDenied)?;
        let status = status(i32::from_le_bytes(
            code.try_into().map_err(|_| Status::SystemDenied)?,
        ));
        if status != Status::Success {
            return Err(status);
        }
        let window = wire::WorkspaceWindow::decode(window).map_err(|_| Status::SystemDenied)?;
        // The helper resolves this catalog ID again before opening a native window capture.
        Ok(WorkspaceSelection {
            capture: WindowTarget { id, owner_pid: 0 },
            window,
        })
    }

    fn geometry(&self, id: u64) -> Result<WorkspaceGeometry, Status> {
        let bytes = self.call(Action::Geometry(id), Vec::new())?;
        let result: Result<[f64; 4], i32> = user_rpc::decode(&bytes).map_err(io_status)?;
        let [x, y, width, height] = result.map_err(status)?;
        Ok(WorkspaceGeometry {
            x,
            y,
            width,
            height,
        })
    }

    fn focus(&mut self, id: u64, allow_input: bool) -> Status {
        self.change(
            Action::Focus {
                window: id,
                allow_input,
            },
            Vec::new(),
        )
    }

    fn resize(&mut self, id: u64, screen: &wire::WorkspaceScreen) -> Status {
        self.change(Action::Resize(id), screen.encode_to_vec())
    }

    fn restore(&mut self) -> Status {
        if self.lease.id.lock().expect("workspace lease").is_none() {
            return Status::Success;
        }
        let result = self.change(Action::Restore, Vec::new());
        if result == Status::Unavailable && self.adjusted.take().is_some() {
            let _ = self.events.send(kd_core::HostEvent::WorkspaceAdjusted {
                session_id: self.session.clone(),
                window: None,
            });
        }
        result
    }

    fn adjusted(&self, id: u64) -> bool {
        self.adjusted
            .as_ref()
            .is_some_and(|notice| notice.window_id == id)
    }

    fn app_action(&mut self, feature: Feature, id: u64) -> Status {
        self.change(
            Action::App {
                feature: feature as i32,
                app: id,
            },
            Vec::new(),
        )
    }

    fn close_window(&mut self, id: u64) -> Status {
        self.change(Action::Close(id), Vec::new())
    }

    fn prepare_zoom(&mut self, id: u64, allow_input: bool) -> Option<wire::WorkspaceZoomState> {
        let bytes = self
            .call(
                Action::PrepareZoom {
                    window: id,
                    allow_input,
                },
                Vec::new(),
            )
            .ok()?;
        (!bytes.is_empty())
            .then(|| wire::WorkspaceZoomState::decode(bytes.as_slice()).ok())
            .flatten()
    }

    fn zoom(
        &mut self,
        id: u64,
        level: i32,
        relative: bool,
    ) -> (Status, Option<wire::WorkspaceZoomState>) {
        let result = self
            .call(
                Action::Zoom {
                    window: id,
                    level,
                    relative,
                },
                Vec::new(),
            )
            .and_then(|bytes| {
                wire::WorkspaceResponse::decode(bytes.as_slice()).map_err(|_| Status::SystemDenied)
            });
        result.map_or_else(
            |status| (status, None),
            |reply| (reply.status(), reply.zoom),
        )
    }
}

pub(crate) struct WindowProxy {
    lease: Arc<Lease>,
    capture: Option<(u64, Arc<AtomicBool>)>,
}

impl WindowProxy {
    pub(crate) fn new(lease: Arc<Lease>) -> Self {
        Self {
            lease,
            capture: None,
        }
    }
}

fn capture_error(error: impl std::fmt::Display) -> capture::CaptureError {
    capture::CaptureError::Platform(error.to_string())
}

impl Capturer for WindowProxy {
    fn displays(&self) -> capture::Result<Vec<DisplayInfo>> {
        Err(capture::CaptureError::Unsupported)
    }
    fn start(&mut self, _: &str, _: CaptureOptions) -> capture::Result<FrameReceiver> {
        Err(capture::CaptureError::Unsupported)
    }
    fn start_window(
        &mut self,
        target: WindowTarget,
        options: CaptureOptions,
    ) -> capture::Result<FrameReceiver> {
        self.stop()?;
        let id = user_rpc::decode(
            &self
                .lease
                .call(
                    Operation::Capture {
                        desktop: self.lease.id().map_err(capture_error)?,
                        window: target.id,
                        fps: options.target_fps,
                    },
                    Vec::new(),
                )
                .map_err(capture_error)?,
        )
        .map_err(capture_error)?;
        let (sender, receiver) = capture::frame_channel();
        let stop = Arc::new(AtomicBool::new(false));
        self.capture = Some((id, stop.clone()));
        let lease = self.lease.clone();
        thread::Builder::new()
            .name("user.workspace.frames".into())
            .spawn(move || {
                while !stop.load(Ordering::Acquire) && !sender.is_closed() {
                    let Ok(blob) = lease.call(Operation::Frame { id }, Vec::new()) else {
                        break;
                    };
                    if blob.is_empty() {
                        continue;
                    }
                    let Ok(frame) = unpack_frame(blob) else {
                        break;
                    };
                    if !sender.send(frame) {
                        break;
                    }
                }
            })
            .map_err(capture_error)?;
        Ok(receiver)
    }
    fn stop(&mut self) -> capture::Result<()> {
        if let Some((id, stop)) = self.capture.take() {
            stop.store(true, Ordering::Release);
            self.lease
                .peer
                .notify(Rpc::Workspace(Operation::StopCapture { id }));
        }
        Ok(())
    }
}

impl Drop for WindowProxy {
    fn drop(&mut self) {
        let _ = self.stop();
    }
}

impl WorkspaceScreenshotBackend for Lease {
    fn write_clipboard(&self, png: Vec<u8>) -> Result<(), Status> {
        self.call(Operation::ClipboardImage, png)
            .map(drop)
            .map_err(io_status)
    }
}
