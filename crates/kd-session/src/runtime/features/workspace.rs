//! Negotiated window workspace requests over one encrypted stream per operation.

use super::{Context, MessageReceiver, MessageSender, message};
use crate::{Error, Result, Role, core::ChannelKind, runtime::host::HostCommand};
use image::ImageEncoder;
use kd_capture::{Frame, PixelFormat};
use kd_proto::v1::{
    self as wire, Feature, Permission, WorkspaceScreenshotDestination as Destination,
    WorkspaceStatus as Status, session_message::Payload, workspace_request::Action,
};
use std::{sync::Arc, time::Duration};
use tokio::sync::{OwnedMutexGuard, oneshot, watch};

// Physical display IDs are allocated from 1. All window targets reuse this
// video stream and use a different, increasing ID for pointer input.
pub(crate) const VIDEO_ID: u64 = 1 << 40;
const MAX_PNG: usize = 144 * 1024 * 1024;
const CHUNK_SIZE: usize = 256 * 1024;
const TIMEOUT: Duration = Duration::from_secs(30);
const HOST_ACTION_TIMEOUT: Duration = Duration::from_secs(27);
const SCREENSHOT_TIMEOUT: Duration = Duration::from_secs(8);

/// Bounds the number of app shortcuts a workspace can apply.
pub const WORKSPACE_ZOOM_LIMIT: i32 = 8;

pub(crate) const OPERATIONS: &[Feature] = &[
    Feature::WorkspaceList,
    Feature::WorkspaceSelect,
    Feature::WorkspaceResize,
    Feature::WorkspaceOpenApp,
    Feature::WorkspaceNewWindow,
    Feature::WorkspaceCloseWindow,
    Feature::WorkspaceQuitApp,
    Feature::WorkspaceScreenshot,
    Feature::WorkspaceClipboard,
    Feature::WorkspaceZoom,
    Feature::WorkspaceVirtualDisplay,
];

/// Adds the host's implemented workspace operations to its encrypted Hello.
pub fn advertise_workspace(hello: &mut wire::Hello, operations: &[Feature]) {
    let capabilities = hello.capabilities.get_or_insert_with(Default::default);
    for operation in operations.iter().filter(|item| OPERATIONS.contains(item)) {
        if !capabilities.features.contains(&(*operation as i32)) {
            capabilities.features.push(*operation as i32);
        }
    }
    let channel = wire::ChannelKind::Workspace as i32;
    if !operations.is_empty() && !capabilities.channels.contains(&channel) {
        capabilities.channels.push(channel);
    }
}

/// Window position and extent in native desktop coordinates. macOS uses
/// Quartz points and Windows uses physical pixels, both with a top-left origin.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct WorkspaceGeometry {
    pub x: f64,
    pub y: f64,
    pub width: f64,
    pub height: f64,
}

/// A catalog entry resolved by the host, with its local-only capture identifier.
pub struct WorkspaceSelection {
    pub window: wire::WorkspaceWindow,
    pub capture: kd_capture::WindowTarget,
}

/// A private display reserved for one session, in Quartz desktop points.
#[derive(Clone, Copy, Debug)]
pub struct WorkspaceDisplay {
    pub id: u32,
    pub bounds: kd_capture::Rect,
}

/// Operations on a dedicated worker. Implementations own the catalog and must persist
/// original placement before changing it, and retain it until restored.
pub trait WorkspaceDesktop: Send {
    fn catalog(&mut self) -> std::result::Result<wire::WorkspaceCatalog, Status>;
    fn select(&mut self, id: u64) -> std::result::Result<WorkspaceSelection, Status>;
    fn geometry(&self, id: u64) -> std::result::Result<WorkspaceGeometry, Status>;
    fn focus(&mut self, id: u64, allow_input: bool) -> Status;
    fn resize(&mut self, id: u64, screen: &wire::WorkspaceScreen) -> Status;
    fn restore(&mut self) -> Status;
    fn adjusted(&self, id: u64) -> bool;
    fn app_action(&mut self, action: Feature, id: u64) -> Status;
    fn close_window(&mut self, id: u64) -> Status;

    /// Identifies a known app and retries any pending zoom cleanup on selection.
    fn prepare_zoom(&mut self, _id: u64, _allow_input: bool) -> Option<wire::WorkspaceZoomState> {
        None
    }

    /// Applies an absolute or relative zoom level to the selected window.
    fn zoom(
        &mut self,
        _id: u64,
        _level: i32,
        _relative: bool,
    ) -> (Status, Option<wire::WorkspaceZoomState>) {
        (Status::Unsupported, None)
    }

    /// Saves the selected window's placement and moves it onto a private display.
    fn move_to_virtual_display(
        &mut self,
        _id: u64,
        _screen: &wire::WorkspaceScreen,
    ) -> std::result::Result<WorkspaceDisplay, Status> {
        Err(Status::Unsupported)
    }

    /// Returns the window to its physical desktop and retires the private display.
    fn discard_virtual_display(&mut self) -> Status {
        Status::Success
    }
}

/// Controller-side preferences scoped to the authenticated host.
pub trait WorkspaceZoomPreferences: Send + Sync {
    fn level(&self, app: &str) -> i32;
    fn remember(&self, app: &str, level: i32) -> std::io::Result<()>;
}

/// Writes workspace screenshots to the clipboard of the selected desktop's login.
pub trait WorkspaceScreenshotBackend: Send + Sync {
    fn write_clipboard(&self, png: Vec<u8>) -> std::result::Result<(), Status>;
}

/// Result of a workspace request. PNG bytes are present for controller screenshots.
#[derive(Debug)]
pub struct WorkspaceReply {
    pub response: wire::WorkspaceResponse,
    pub png: Vec<u8>,
}

/// Controller API for the negotiated workspace channel.
#[derive(Clone)]
pub struct Workspace {
    context: Arc<Context>,
    operations: Vec<Feature>,
}

impl Workspace {
    pub(super) fn new(context: Arc<Context>) -> Option<Self> {
        if context.session.info().role != Role::Controller
            || context.negotiated(ChannelKind::Workspace).is_err()
        {
            return None;
        }
        let negotiated = &context.session.ready()?.negotiated;
        let operations: Vec<_> = negotiated
            .features
            .iter()
            .copied()
            .filter(|item| {
                OPERATIONS.contains(item)
                    && (negotiated.codec.is_some()
                        || !matches!(
                            item,
                            Feature::WorkspaceSelect
                                | Feature::WorkspaceResize
                                | Feature::WorkspaceScreenshot
                                | Feature::WorkspaceClipboard
                                | Feature::WorkspaceZoom
                                | Feature::WorkspaceVirtualDisplay
                        ))
            })
            .collect();
        (!operations.is_empty()).then_some(Self {
            context,
            operations,
        })
    }

    /// Operations both peers support. Permission grants are evaluated separately.
    pub fn operations(&self) -> &[Feature] {
        &self.operations
    }

    /// Latest window target, or None while presenting a display.
    pub fn current_target(&self) -> Option<wire::WorkspaceTarget> {
        self.context.workspace_target.borrow().clone()
    }

    /// Watches reliable target changes, including host-initiated fallback.
    pub fn target_changes(&self) -> watch::Receiver<Option<wire::WorkspaceTarget>> {
        self.context.workspace_target.subscribe()
    }

    /// Sends a workspace action and receives the host's explicit outcome.
    pub async fn request(&self, action: Action) -> Result<WorkspaceReply> {
        let _ordered = if matches!(action, Action::Leave(_)) {
            None
        } else {
            Some(self.context.workspace_requests.lock().await)
        };
        let is_selection = matches!(action, Action::SelectWindow(_));
        let manual_zoom = matches!(action, Action::Zoom(_));
        let mut reply = self.timed_exchange(action).await?;
        let Some(preferences) = self.context.options.workspace_zoom.as_ref() else {
            return Ok(reply);
        };
        let Some(zoom) = &reply.response.zoom else {
            return Ok(reply);
        };
        if reply.response.status() != Status::Success {
            return Ok(reply);
        }
        if manual_zoom {
            preferences.remember(&zoom.app_identifier, zoom.level)?;
        } else if is_selection && self.context.require(Permission::Input).is_ok() {
            let level = preferences
                .level(&zoom.app_identifier)
                .clamp(-WORKSPACE_ZOOM_LIMIT, WORKSPACE_ZOOM_LIMIT);
            if level != zoom.level {
                let result = self
                    .timed_exchange(Action::Zoom(wire::WorkspaceZoomRequest {
                        input_id: zoom.input_id,
                        level,
                        relative: false,
                    }))
                    .await;
                match result {
                    Ok(applied) => {
                        reply.response.zoom_status = applied.response.status;
                        if applied.response.zoom.is_some() {
                            reply.response.zoom = applied.response.zoom;
                        }
                    }
                    Err(error) => {
                        tracing::debug!(%error, "remembered workspace zoom was not confirmed");
                        reply.response.zoom_status = Status::Unavailable as i32;
                    }
                }
            }
        }
        Ok(reply)
    }

    async fn timed_exchange(&self, action: Action) -> Result<WorkspaceReply> {
        tokio::time::timeout(TIMEOUT, self.exchange(action))
            .await
            .map_err(|_| Error::Timeout)?
    }

    async fn exchange(&self, action: Action) -> Result<WorkspaceReply> {
        let download =
            matches!(action, Action::Screenshot(value) if value == Destination::Controller as i32);
        let (sender, mut receiver) = self
            .context
            .session
            .open_channel(ChannelKind::Workspace)
            .await?;
        sender
            .send_wait(message(Payload::WorkspaceRequest(wire::WorkspaceRequest {
                action: Some(action),
            })))
            .await?;
        let Some(Payload::WorkspaceResponse(response)) = receiver.recv().await?.payload else {
            return Err(Error::Protocol("expected workspace response"));
        };
        let bytes = response.screenshot_bytes as usize;
        if response.status() == Status::Unspecified
            || [
                (response.resize_status, response.resize_status()),
                (response.focus_status, response.focus_status()),
                (response.zoom_status, response.zoom_status()),
            ]
            .into_iter()
            .any(|(raw, status)| raw != status as i32)
            || bytes > MAX_PNG
            || response.zoom.as_ref().is_some_and(|zoom| {
                zoom.app_identifier.is_empty()
                    || zoom.app_identifier.len() > 512
                    || zoom.level.unsigned_abs() > WORKSPACE_ZOOM_LIMIT as u32
                    || zoom.input_id == 0
            })
            || (download && response.status() == Status::Success) != (bytes != 0)
        {
            return Err(Error::Protocol("invalid workspace response"));
        }
        let mut png = Vec::new();
        while png.len() < bytes {
            let Some(Payload::WorkspaceScreenshotChunk(chunk)) = receiver.recv().await?.payload
            else {
                return Err(Error::Protocol("expected workspace screenshot data"));
            };
            if chunk.data.is_empty()
                || chunk.data.len() > CHUNK_SIZE
                || chunk.data.len() > bytes - png.len()
            {
                return Err(Error::Protocol("invalid workspace screenshot chunk"));
            }
            png.extend_from_slice(&chunk.data);
        }
        sender.finish().await?;
        Ok(WorkspaceReply { response, png })
    }
}

pub(crate) struct Call {
    pub action: Action,
    pub reply: oneshot::Sender<Outcome>,
    pub desktop: Option<Arc<super::WindowsFeatures>>,
}

pub(crate) struct Outcome {
    pub response: wire::WorkspaceResponse,
    pub frame: Option<Frame>,
}

impl From<Status> for Outcome {
    fn from(status: Status) -> Self {
        Self {
            response: wire::WorkspaceResponse {
                status: status as i32,
                ..Default::default()
            },
            frame: None,
        }
    }
}

pub(crate) fn capability(action: &Action) -> Option<Feature> {
    Some(match action {
        Action::Refresh(_) | Action::ReportScreen(_) => Feature::WorkspaceList,
        Action::SelectWindow(_) => Feature::WorkspaceSelect,
        Action::Leave(_) => return None,
        Action::OpenApp(_) => Feature::WorkspaceOpenApp,
        Action::NewWindow(_) => Feature::WorkspaceNewWindow,
        Action::CloseWindow(_) => Feature::WorkspaceCloseWindow,
        Action::QuitApp(_) => Feature::WorkspaceQuitApp,
        Action::Screenshot(value) if *value == Destination::HostClipboard as i32 => {
            Feature::WorkspaceClipboard
        }
        Action::Screenshot(_) => Feature::WorkspaceScreenshot,
        Action::Zoom(_) => Feature::WorkspaceZoom,
    })
}

pub(crate) fn authorize(action: &Action, grants: &[Permission]) -> std::result::Result<(), Status> {
    let permitted = match action {
        Action::Leave(_) => true,
        Action::OpenApp(_) | Action::NewWindow(_) | Action::CloseWindow(_) | Action::QuitApp(_) => {
            grants.contains(&Permission::Input)
        }
        Action::Screenshot(value) if *value == Destination::HostClipboard as i32 => {
            grants.contains(&Permission::View) && grants.contains(&Permission::ClipboardWrite)
        }
        Action::Zoom(_) => {
            grants.contains(&Permission::View) && grants.contains(&Permission::Input)
        }
        _ => grants.contains(&Permission::View),
    };
    if !permitted || grants.contains(&Permission::Agent) {
        return Err(Status::PermissionDenied);
    }
    if matches!(action, Action::QuitApp(quit) if !quit.confirmed) {
        return Err(Status::ConfirmationRequired);
    }
    if matches!(action, Action::Zoom(zoom) if zoom.input_id == 0 ||
        (zoom.relative && !matches!(zoom.level, -1 | 1)) ||
        zoom.level.unsigned_abs() > WORKSPACE_ZOOM_LIMIT as u32)
    {
        return Err(Status::InvalidRequest);
    }
    if matches!(action, Action::Screenshot(value) if !matches!(Destination::try_from(*value), Ok(Destination::Controller | Destination::HostClipboard)))
    {
        return Err(Status::InvalidRequest);
    }
    Ok(())
}

pub(super) async fn serve(
    ctx: Arc<Context>,
    sender: MessageSender,
    mut receiver: MessageReceiver,
    desktop: Option<Arc<super::WindowsFeatures>>,
    waiting_for_desktop: bool,
) -> Result<()> {
    if ctx.session.info().role != Role::Device {
        return Err(Error::PermissionDenied);
    }
    let incoming = tokio::time::timeout(TIMEOUT, receiver.recv())
        .await
        .map_err(|_| Error::Timeout)??;
    let Some(Payload::WorkspaceRequest(request)) = incoming.payload else {
        return Err(Error::Protocol("expected workspace request"));
    };
    let screenshot = matches!(request.action, Some(Action::Screenshot(_)));
    let transfer = screenshot.then(|| ctx.workspace_screenshot.try_lock());
    let (mut outcome, png) = match request.action {
        Some(_) if waiting_for_desktop => (Status::Unavailable.into(), Vec::new()),
        Some(_) if transfer.as_ref().is_some_and(|result| result.is_err()) => {
            (Status::Busy.into(), Vec::new())
        }
        Some(action @ Action::Leave(_)) => perform(&ctx, action, None, desktop).await,
        Some(action) => match ctx.workspace_requests.clone().try_lock_owned() {
            Ok(lease) => perform(&ctx, action, Some(lease), desktop).await,
            Err(_) => (Status::Busy.into(), Vec::new()),
        },
        None => (Status::InvalidRequest.into(), Vec::new()),
    };
    outcome.response.screenshot_bytes = png.len() as u32;
    sender
        .send_wait(message(Payload::WorkspaceResponse(outcome.response)))
        .await?;
    for chunk in png.chunks(CHUNK_SIZE) {
        if ctx.require(Permission::View).is_err() {
            return Ok(());
        }
        sender
            .send_wait(message(Payload::WorkspaceScreenshotChunk(
                wire::WorkspaceScreenshotChunk {
                    data: chunk.to_vec(),
                },
            )))
            .await?;
    }
    drop(transfer);
    let _ = tokio::time::timeout(TIMEOUT, receiver.recv()).await;
    Ok(())
}

async fn perform(
    ctx: &Arc<Context>,
    action: Action,
    lease: Option<OwnedMutexGuard<()>>,
    desktop: Option<Arc<super::WindowsFeatures>>,
) -> (Outcome, Vec<u8>) {
    let result = async {
        if ctx.input_suspended() {
            return Err(Status::Busy);
        }
        authorize(&action, &ctx.session.permissions())?;
        let dispatcher = ctx.workspace_dispatch.get().ok_or(Status::Unsupported)?;
        let (reply, done) = oneshot::channel();
        dispatcher
            .try_send(HostCommand::Workspace(Call {
                action,
                reply,
                desktop: desktop.clone(),
            }))
            .map_err(|_| Status::Busy)?;
        let mut outcome = tokio::time::timeout(HOST_ACTION_TIMEOUT, done)
            .await
            .map_err(|_| Status::Timeout)?
            .map_err(|_| Status::Unavailable)?;
        let Some(frame) = outcome.frame.take() else {
            return Ok((outcome, Vec::new()));
        };
        let png = screenshot(ctx, action, frame, lease.ok_or(Status::Busy)?, desktop).await?;
        authorize(&action, &ctx.session.permissions())?;
        Ok::<_, Status>((outcome, png))
    }
    .await;
    result.unwrap_or_else(|status| (status.into(), Vec::new()))
}

async fn screenshot(
    ctx: &Arc<Context>,
    action: Action,
    frame: Frame,
    lease: OwnedMutexGuard<()>,
    desktop: Option<Arc<super::WindowsFeatures>>,
) -> std::result::Result<Vec<u8>, Status> {
    let (reply, done) = oneshot::channel();
    let ctx = Arc::downgrade(ctx);
    std::thread::Builder::new()
        .name("workspace.screenshot".into())
        .spawn(move || {
            let result = (|| {
                let context = ctx.upgrade().ok_or(Status::Unavailable)?;
                let backend = desktop.as_ref().map_or_else(|| context.options.workspace_screenshot.clone(), |desktop| desktop.screenshot.clone());
                drop(context);
                let png = encode_png(frame)?;
                if !matches!(action, Action::Screenshot(value) if value == Destination::HostClipboard as i32) {
                    return Ok(png);
                }
                let context = ctx.upgrade().ok_or(Status::Unavailable)?;
                if reply.is_closed() || context.session.is_closing() || desktop.as_ref().is_some_and(|desktop| !*desktop.available.borrow()) {
                    return Err(Status::Unavailable);
                }
                authorize(&action, &context.session.permissions())?;
                if let Some(backend) = backend {
                    drop(context);
                    backend.write_clipboard(png)?;
                    return Ok(Vec::new());
                }
                if desktop.is_some() {
                    return Err(Status::Unavailable);
                }
                let configured = context.clipboard.get().or(context.options.clipboard.as_ref()).cloned();
                let native = context.options.native_clipboard;
                drop(context);
                let clipboard = match configured {
                    Some(clipboard) => clipboard,
                    None if native && !reply.is_closed() => {
                        let clipboard: Arc<dyn kd_clipboard::Clipboard> = Arc::from(kd_clipboard::clipboard().map_err(|_| Status::SystemDenied)?);
                        if let Some(context) = ctx.upgrade() {
                            let _ = context.clipboard.set(clipboard.clone());
                        }
                        clipboard
                    }
                    None => return Err(Status::SystemDenied),
                };
                let context = ctx.upgrade().ok_or(Status::Unavailable)?;
                if reply.is_closed() || context.session.is_closing() {
                    return Err(Status::Unavailable);
                }
                authorize(&action, &context.session.permissions())?;
                drop(context);
                clipboard.write_image(&png).map_err(|_| Status::SystemDenied)?;
                Ok(Vec::new())
            })();
            drop(lease);
            let _ = reply.send(result);
        })
        .map_err(|_| Status::SystemDenied)?;
    tokio::time::timeout(SCREENSHOT_TIMEOUT, done)
        .await
        .map_err(|_| Status::Timeout)?
        .map_err(|_| Status::SystemDenied)?
}

fn encode_png(frame: Frame) -> std::result::Result<Vec<u8>, Status> {
    frame.validate().map_err(|_| Status::SystemDenied)?;
    if frame.format != PixelFormat::Bgra || !valid_dimensions(frame.width, frame.height) {
        return Err(Status::Unsupported);
    }
    let mut rgba = Vec::with_capacity(frame.width as usize * frame.height as usize * 4);
    for row in frame
        .data
        .chunks_exact(frame.stride)
        .take(frame.height as usize)
    {
        for pixel in row[..frame.width as usize * 4].chunks_exact(4) {
            rgba.extend([pixel[2], pixel[1], pixel[0], pixel[3]]);
        }
    }
    let mut png = Vec::new();
    image::codecs::png::PngEncoder::new(&mut png)
        .write_image(
            &rgba,
            frame.width,
            frame.height,
            image::ExtendedColorType::Rgba8,
        )
        .map_err(|_| Status::SystemDenied)?;
    if png.len() > MAX_PNG {
        return Err(Status::Unavailable);
    }
    Ok(png)
}

pub(crate) fn valid_dimensions(width: u32, height: u32) -> bool {
    width > 0
        && height > 0
        && width <= 16383
        && height <= 16383
        && u64::from(width) * u64::from(height) <= 33_554_432
}
