use super::*;
use crate::runtime::{
    WorkspaceDesktop, WorkspaceDisplay, WorkspaceGeometry,
    features::workspace::{Call, Outcome, VIDEO_ID, authorize, capability, valid_dimensions},
};
use kd_proto::v1::{
    Feature, WorkspaceCaptureMode, WorkspaceOrientation as Orientation, WorkspaceScreen,
    WorkspaceStatus as Status, WorkspaceTarget, WorkspaceTargetUpdate, workspace_request::Action,
};
use std::{future::Future, pin::Pin};
use tokio::sync::oneshot;

mod worker;
pub use worker::CaptureFactory as WorkspaceCaptureFactory;
pub(super) use worker::CaptureLease;
use worker::{CaptureWorker, DesktopQueue, Source};

const FIRST_FRAME_TIMEOUT: Duration = Duration::from_secs(4);
const MAX_GEOMETRY_AGE: Duration = Duration::from_millis(350);
// Virtual display creation can wait for two native mode attempts before moving the window.
const VIRTUAL_DISPLAY_DESKTOP_TIMEOUT: Duration = Duration::from_secs(10);

type Job<T> = Pin<Box<dyn Future<Output = T> + Send>>;
type StatusResult<T> = std::result::Result<T, Status>;
type Started = StatusResult<(kd_capture::FrameReceiver, CaptureLease)>;
type ObservedGeometry = (WorkspaceGeometry, Instant);

#[derive(Clone, Copy)]
enum DisplayMode {
    Window,
    TryVirtual,
    RetireVirtual,
    VirtualUnavailable,
}

struct SelectionOptions {
    focus: bool,
    allow_input: bool,
    resize: StatusResult<WorkspaceScreen>,
    zoom: bool,
    display: DisplayMode,
}

struct Pending {
    task: Job<Effect>,
    reply: Option<oneshot::Sender<Outcome>>,
    selecting: bool,
}

struct Selected {
    window: wire::WorkspaceWindow,
    geometry: ObservedGeometry,
    adjusted: bool,
    zoom: Option<wire::WorkspaceZoomState>,
    display: Option<WorkspaceDisplay>,
    mode: WorkspaceCaptureMode,
    frames: kd_capture::FrameReceiver,
    lease: CaptureLease,
    first: kd_capture::Frame,
}

enum Effect {
    Reply(Outcome),
    Zoom(Outcome),
    Selected(Box<Selected>, Status, Status),
    SelectionFailed(Outcome),
    Restored {
        status: Status,
        adjusted: Option<bool>,
    },
}

pub(super) struct HostWorkspace {
    desktop: DesktopQueue,
    done: oneshot::Receiver<Status>,
    window_capture: CaptureWorker,
    virtual_capture: CaptureWorker,
    display_capture: Option<CaptureWorker>,
    pending: Option<Pending>,
    geometry_read: Option<Job<StatusResult<ObservedGeometry>>>,
    display_start: Option<Job<Completed>>,
    screen: Option<WorkspaceScreen>,
    target: Option<WorkspaceTarget>,
    frame: Option<kd_capture::Frame>,
    desktop_display: Option<u64>,
    input_id: u64,
    geometry: Option<ObservedGeometry>,
    capture_geometry: Option<(f64, f64, f64)>,
    virtual_display: Option<WorkspaceDisplay>,
    virtual_display_unavailable: bool,
    availability: Option<watch::Receiver<bool>>,
    availability_retired: bool,
}

pub(super) struct Event(Completed);

pub(super) enum WorkspaceInput {
    Normal,
    VirtualPointer(f64, f64),
}

enum Completed {
    Operation(Effect, Option<oneshot::Sender<Outcome>>),
    Geometry(StatusResult<ObservedGeometry>),
    Display(u64, Started),
    SessionDisplay(u64),
    Unavailable,
}

async fn next_job<T>(job: Option<&mut Job<T>>) -> T {
    match job {
        Some(job) => job.await,
        None => std::future::pending().await,
    }
}

impl HostWorkspace {
    pub(super) fn last_input_id(&self) -> u64 {
        self.input_id
    }
    fn available(&self) -> bool {
        !self.availability_retired
            && self
                .availability
                .as_ref()
                .is_none_or(|available| *available.borrow())
    }
    pub(super) fn active(&self) -> bool {
        self.target.is_some()
    }

    pub(super) fn selecting(&self) -> bool {
        self.pending.as_ref().is_some_and(|work| work.selecting)
    }

    pub(super) fn preceding_display(&self) -> Option<u64> {
        self.desktop_display
    }

    pub(super) fn uses_session_capture(&self) -> bool {
        self.display_capture.is_none()
    }

    pub(super) async fn next(workspace: &mut Option<Self>) -> Event {
        let Some(workspace) = workspace else {
            return std::future::pending().await;
        };
        Event(tokio::select! {
            effect = next_job(workspace.pending.as_mut().map(|work| &mut work.task)) => {
                Completed::Operation(effect, workspace.pending.take().and_then(|work| work.reply))
            }
            result = next_job(workspace.geometry_read.as_mut()) => {
                workspace.geometry_read = None;
                Completed::Geometry(result)
            }
            display = next_job(workspace.display_start.as_mut()) => {
                workspace.display_start = None;
                display
            }
            _ = async {
                let Some(available) = workspace.availability.as_mut() else {
                    return std::future::pending().await;
                };
                loop {
                    if available.changed().await.is_err() {
                        workspace.availability = None;
                        workspace.availability_retired = true;
                        break;
                    }
                    if !*available.borrow_and_update() {
                        break;
                    }
                }
            } => Completed::Unavailable,
        })
    }

    fn cancel(&mut self) {
        if let Some(pending) = self.pending.take()
            && let Some(reply) = pending.reply
        {
            let _ = reply.send(Status::Unavailable.into());
        }
        self.geometry_read = None;
    }

    pub(super) fn poll_geometry(&mut self) {
        if let Some(id) = self.target_id()
            && self.pending.is_none()
            && self.geometry_read.is_none()
        {
            let desk = self.desktop.clone();
            self.geometry_read = Some(Box::pin(async move {
                desk.call(move |desk, _| observe_geometry(desk, id)).await?
            }));
        }
    }

    fn target_id(&self) -> Option<u64> {
        self.target
            .as_ref()?
            .window
            .as_ref()
            .map(|window| window.id)
    }

    fn restore(&mut self) {
        let desk = self.desktop.clone();
        let id = self.target_id();
        self.pending = Some(Pending {
            reply: None,
            selecting: false,
            task: Box::pin(async move {
                let (status, adjusted) = match desk.restore(id).await {
                    Ok((status, adjusted)) => (status, Some(adjusted)),
                    Err(status) => (status, None),
                };
                Effect::Restored { status, adjusted }
            }),
        });
    }

    fn select_window(&mut self, id: u64, options: SelectionOptions) -> Job<Effect> {
        let SelectionOptions {
            focus,
            allow_input,
            resize,
            zoom: zoom_enabled,
            display: requested,
        } = options;
        let retiring = matches!(requested, DisplayMode::RetireVirtual);
        let desktop_timeout = if matches!(requested, DisplayMode::TryVirtual) && resize.is_ok() {
            VIRTUAL_DISPLAY_DESKTOP_TIMEOUT
        } else {
            worker::DESKTOP_TIMEOUT
        };
        self.geometry_read = None;
        self.geometry = None;
        let desk = self.desktop.clone();
        let capture = self.window_capture.clone();
        let virtual_capture = self.virtual_capture.clone();
        let current = self.target_id();
        Box::pin(async move {
            let prepared = desk
                .call_with_timeout(desktop_timeout, move |desk, canceled| {
                    let mut selection = desk.select(id)?;
                    if current != Some(id) && !canceled() {
                        let status = desk.restore();
                        if status != Status::Success {
                            return Err(status);
                        }
                    }
                    let focus = if focus && !canceled() {
                        desk.focus(id, allow_input)
                    } else {
                        Status::Unspecified
                    };
                    if focus == Status::Success {
                        selection.window.minimized = Some(false);
                    }
                    let mut display = None;
                    let (mut mode, restore) = if retiring {
                        (
                            WorkspaceCaptureMode::VirtualDisplayFallback,
                            desk.discard_virtual_display(),
                        )
                    } else if matches!(requested, DisplayMode::VirtualUnavailable) {
                        (
                            WorkspaceCaptureMode::VirtualDisplayFallback,
                            Status::Success,
                        )
                    } else {
                        (WorkspaceCaptureMode::Window, Status::Success)
                    };
                    let resize_status = match resize.as_ref() {
                        _ if restore != Status::Success => restore,
                        Ok(screen) if !canceled() => {
                            if matches!(requested, DisplayMode::TryVirtual) {
                                match desk.move_to_virtual_display(id, screen) {
                                    Ok(output) => {
                                        mode = WorkspaceCaptureMode::VirtualDisplay;
                                        display = Some(output);
                                    }
                                    Err(status) => {
                                        tracing::debug!(
                                            ?status,
                                            "workspace virtual display unavailable"
                                        );
                                        mode = WorkspaceCaptureMode::VirtualDisplayFallback;
                                    }
                                }
                            }
                            if display.is_some() {
                                Status::Success
                            } else {
                                desk.resize(id, screen)
                            }
                        }
                        Ok(_) => Status::Unspecified,
                        Err(status) => *status,
                    };
                    let geometry = if canceled() {
                        Err(Status::Timeout)
                    } else {
                        observe_geometry(desk, id)
                    };
                    let zoom = if zoom_enabled && !canceled() {
                        desk.prepare_zoom(id, allow_input && focus == Status::Success)
                    } else {
                        None
                    };
                    Ok((
                        selection,
                        focus,
                        resize_status,
                        geometry,
                        desk.adjusted(id),
                        zoom,
                        display,
                        mode,
                    ))
                })
                .await;
            let (
                selection,
                focus,
                mut resize_status,
                mut geometry,
                mut adjusted,
                zoom,
                mut display,
                mut mode,
            ) = match prepared {
                Ok(Ok(prepared)) => prepared,
                Ok(Err(status)) | Err(status @ Status::Busy) if !retiring => {
                    return Effect::Reply(status.into());
                }
                Ok(Err(status)) => {
                    let _ = desk.restore(None).await;
                    return Effect::SelectionFailed(status.into());
                }
                Err(status) => {
                    let _ = desk.restore(None).await;
                    return Effect::SelectionFailed(status.into());
                }
            };
            let mut started = None;
            if let Some(output) = display {
                let source = Source::VirtualDisplay(output.id, selection.capture);
                match tokio::time::timeout(
                    Duration::from_secs(5),
                    start_capture(&virtual_capture, source),
                )
                .await
                .unwrap_or(Err(Status::Timeout))
                {
                    Ok(frames) => started = Some(frames),
                    Err(status) => {
                        tracing::debug!(?status, "workspace virtual display capture failed");
                        display = None;
                        mode = WorkspaceCaptureMode::VirtualDisplayFallback;
                        let physical = desk
                            .call(move |desk, canceled| {
                                let restore = desk.discard_virtual_display();
                                let resize_status = if restore != Status::Success {
                                    restore
                                } else if let Ok(screen) = resize
                                    && !canceled()
                                {
                                    desk.resize(id, &screen)
                                } else {
                                    Status::Unspecified
                                };
                                (resize_status, observe_geometry(desk, id), desk.adjusted(id))
                            })
                            .await;
                        match physical {
                            Ok(physical) => (resize_status, geometry, adjusted) = physical,
                            Err(status) => {
                                let _ = desk.restore(None).await;
                                return Effect::SelectionFailed(selection_outcome(
                                    status,
                                    focus,
                                    resize_status,
                                ));
                            }
                        }
                    }
                }
            }
            let result = async {
                let geometry = geometry?;
                let (frames, lease, first) = match started {
                    Some(started) => started,
                    None => start_capture(&capture, Source::Window(selection.capture)).await?,
                };
                Ok(Selected {
                    window: selection.window,
                    geometry,
                    adjusted,
                    zoom,
                    display,
                    mode,
                    frames,
                    lease,
                    first,
                })
            }
            .await;
            match result {
                Ok(selected) => Effect::Selected(Box::new(selected), focus, resize_status),
                Err(status) => {
                    let _ = desk.restore(None).await;
                    Effect::SelectionFailed(selection_outcome(status, focus, resize_status))
                }
            }
        })
    }
}

impl HostSession {
    /// Installs the desktop and a factory for independently owned display and
    /// window capturers. The factory runs on the capture worker, not the input thread.
    pub fn with_workspace(
        self,
        desktop: Box<dyn WorkspaceDesktop>,
        capture: impl Fn() -> kd_capture::Result<Box<dyn Capturer>> + Send + Sync + 'static,
    ) -> Result<Self> {
        let capture: Arc<WorkspaceCaptureFactory> = Arc::new(capture);
        self.with_workspace_captures(desktop, capture.clone(), Some(capture), None)
    }

    /// Installs a workspace capture factory. Without a display factory, the
    /// workspace returns to the session's ordinary capturer.
    pub fn with_workspace_captures(
        mut self,
        desktop: Box<dyn WorkspaceDesktop>,
        windows: Arc<WorkspaceCaptureFactory>,
        displays: Option<Arc<WorkspaceCaptureFactory>>,
        availability: Option<watch::Receiver<bool>>,
    ) -> Result<Self> {
        self.install_workspace(desktop, windows, displays, availability)?;
        Ok(self)
    }

    pub(super) fn install_workspace(
        &mut self,
        desktop: Box<dyn WorkspaceDesktop>,
        windows: Arc<WorkspaceCaptureFactory>,
        displays: Option<Arc<WorkspaceCaptureFactory>>,
        availability: Option<watch::Receiver<bool>>,
    ) -> Result<()> {
        let (desktop, done) = DesktopQueue::new(desktop)?;
        self.workspace = Some(HostWorkspace {
            desktop,
            done,
            window_capture: CaptureWorker::new(windows.clone()),
            virtual_capture: CaptureWorker::new(windows),
            display_capture: displays.map(CaptureWorker::new),
            pending: None,
            geometry_read: None,
            display_start: None,
            screen: None,
            target: None,
            frame: None,
            desktop_display: None,
            input_id: self.workspace_input_id,
            geometry: None,
            capture_geometry: None,
            virtual_display: None,
            virtual_display_unavailable: false,
            availability,
            availability_retired: false,
        });
        if let (Some(features), Some(commands)) =
            (&self.features, self.workspace_commands.upgrade())
        {
            features.workspace_host(commands);
        }
        Ok(())
    }

    /// Reports fallback when a locally enabled virtual display lacks runtime support.
    pub fn with_unavailable_virtual_display(mut self) -> Self {
        if let Some(workspace) = &mut self.workspace {
            workspace.virtual_display_unavailable = true;
        }
        self
    }

    pub(super) async fn restore_workspace(&mut self) {
        if let Some(mut workspace) = self.workspace.take() {
            workspace.cancel();
            workspace.display_start = None;
            workspace.desktop.shutdown(workspace.done).await;
        }
    }

    pub(super) async fn workspace_call(
        &mut self,
        call: Call,
        grants: &[Permission],
        capture: &mut Option<Capture>,
    ) -> Result<()> {
        if call.reply.is_closed() || self.session.is_closing() {
            return Ok(());
        }
        if call
            .desktop
            .as_ref()
            .is_some_and(|desktop| !*desktop.available.borrow())
        {
            let _ = call.reply.send(Status::Unavailable.into());
            return Ok(());
        }
        let selecting = matches!(
            call.action,
            Action::SelectWindow(_) | Action::ReportScreen(_)
        );
        let result = self.begin_workspace(call.action, grants, capture).await?;
        match result {
            Ok(task) => {
                self.workspace.as_mut().expect("workspace backend").pending = Some(Pending {
                    task,
                    reply: Some(call.reply),
                    selecting,
                });
            }
            Err(status) => {
                let _ = call.reply.send(status.into());
            }
        }
        Ok(())
    }

    async fn begin_workspace(
        &mut self,
        action: Action,
        grants: &[Permission],
        capture: &mut Option<Capture>,
    ) -> Result<StatusResult<Job<Effect>>> {
        if let Err(status) = authorize(&action, grants) {
            return Ok(Err(status));
        }
        let ready = self.session.ready().expect("authenticated workspace");
        if !ready
            .negotiated
            .channels
            .contains(&wire::ChannelKind::Workspace)
            || capability(&action)
                .is_some_and(|feature| !ready.negotiated.features.contains(&feature))
        {
            return Ok(Err(Status::Unsupported));
        }
        let Some(workspace) = &mut self.workspace else {
            return Ok(Err(Status::Unsupported));
        };
        if !workspace.available() && !matches!(action, Action::Leave(_)) {
            return Ok(Err(Status::Unavailable));
        }
        if workspace.pending.is_some() {
            if matches!(action, Action::Leave(_)) && workspace.selecting() {
                workspace.cancel();
            } else {
                return Ok(Err(Status::Busy));
            }
        }
        let desk = workspace.desktop.clone();
        let input = grants.contains(&Permission::Input);
        let id = match action {
            Action::Refresh(_) => {
                return Ok(Ok(Box::pin(async move {
                    let result = desk
                        .call(|desk, _| desk.catalog())
                        .await
                        .and_then(|result| result);
                    let outcome = match result {
                        Ok(catalog)
                            if prost::Message::encoded_len(&catalog)
                                <= kd_proto::MAX_MESSAGE_SIZE - 64 =>
                        {
                            let mut outcome = Outcome::from(Status::Success);
                            outcome.response.catalog = Some(catalog);
                            outcome
                        }
                        Ok(_) => Status::Unavailable.into(),
                        Err(status) => status.into(),
                    };
                    Effect::Reply(outcome)
                })));
            }
            Action::ReportScreen(screen) => {
                if !valid_screen(&screen) {
                    return Ok(Err(Status::InvalidRequest));
                }
                workspace.screen = Some(screen);
                let Some(id) = workspace.target_id() else {
                    return Ok(Err(Status::Success));
                };
                id
            }
            Action::SelectWindow(id) => id,
            Action::Leave(_) => {
                workspace.screen = None;
                self.clear_window(capture, grants.contains(&Permission::View).then_some(0))
                    .await?;
                return Ok(Ok(Box::pin(async move {
                    Effect::Reply(restore_status(&desk).await.into())
                })));
            }
            Action::NewWindow(id) | Action::OpenApp(id) => {
                let feature = capability(&action).expect("app operation");
                if feature == Feature::WorkspaceNewWindow {
                    let _ = self.resources.input.borrow_mut().release_all();
                }
                return Ok(Ok(desktop_action(desk, move |desk| {
                    desk.app_action(feature, id)
                })));
            }
            Action::QuitApp(quit) => {
                return Ok(Ok(desktop_action(desk, move |desk| {
                    desk.app_action(Feature::WorkspaceQuitApp, quit.app_id)
                })));
            }
            Action::CloseWindow(id) => {
                return Ok(Ok(desktop_action(desk, move |desk| desk.close_window(id))));
            }
            Action::Zoom(zoom) => {
                let Some(target) = &workspace.target else {
                    return Ok(Err(Status::WindowNotFound));
                };
                if target.input_id != zoom.input_id {
                    return Ok(Err(Status::WindowNotFound));
                }
                let Some(id) = workspace.target_id() else {
                    return Ok(Err(Status::WindowNotFound));
                };
                return Ok(Ok(Box::pin(async move {
                    let result = desk
                        .call(move |desk, _| desk.zoom(id, zoom.level, zoom.relative))
                        .await;
                    let (status, mut state) = result.unwrap_or_else(|status| (status, None));
                    if let Some(state) = &mut state {
                        state.input_id = zoom.input_id;
                    }
                    let mut outcome = Outcome::from(status);
                    outcome.response.zoom = state;
                    Effect::Zoom(outcome)
                })));
            }
            Action::Screenshot(_) => {
                let Some(id) = workspace.target_id() else {
                    return Ok(Err(Status::WindowNotFound));
                };
                let Some(frame) = workspace.frame.clone() else {
                    return Ok(Err(Status::Unavailable));
                };
                return Ok(Ok(Box::pin(async move {
                    let result = desk
                        .call(move |desk, _| desk.geometry(id))
                        .await
                        .and_then(|result| result);
                    let mut outcome =
                        Outcome::from(result.as_ref().err().copied().unwrap_or(Status::Success));
                    if result.is_ok() {
                        outcome.frame = Some(frame);
                    }
                    Effect::Reply(outcome)
                })));
            }
        };

        if ready.negotiated.codec.is_none()
            || !ready
                .negotiated
                .channels
                .contains(&wire::ChannelKind::Video)
        {
            return Ok(Err(Status::Unsupported));
        }
        let Some(screen) = workspace.screen else {
            return Ok(Err(Status::InvalidRequest));
        };
        let resize = if !ready
            .negotiated
            .features
            .contains(&Feature::WorkspaceResize)
        {
            Err(Status::Unsupported)
        } else if input {
            Ok(screen)
        } else {
            Err(Status::PermissionDenied)
        };
        let focus = matches!(action, Action::SelectWindow(_));
        if focus {
            let _ = self.resources.input.borrow_mut().release_all();
        }
        let zoom_enabled = ready.negotiated.features.contains(&Feature::WorkspaceZoom);
        let virtual_enabled = ready
            .negotiated
            .features
            .contains(&Feature::WorkspaceVirtualDisplay);
        Ok(Ok(workspace.select_window(
            id,
            SelectionOptions {
                focus,
                allow_input: input,
                resize,
                zoom: zoom_enabled,
                display: if virtual_enabled {
                    DisplayMode::TryVirtual
                } else if workspace.virtual_display_unavailable && resize.is_ok() {
                    DisplayMode::VirtualUnavailable
                } else {
                    DisplayMode::Window
                },
            },
        )))
    }

    pub(super) async fn workspace_event(
        &mut self,
        event: Event,
        capture: &mut Option<Capture>,
        outputs: &mut HashMap<u64, VideoOutput>,
        congestion: &CongestionController,
    ) -> Result<()> {
        let (effect, reply) = match event.0 {
            Completed::Operation(effect, reply) => (effect, reply),
            Completed::Geometry(result) => {
                self.update_geometry(result, capture).await?;
                return Ok(());
            }
            Completed::Unavailable => {
                if self
                    .workspace
                    .as_ref()
                    .is_some_and(|workspace| workspace.active() || workspace.selecting())
                {
                    self.leave_workspace(
                        capture,
                        self.session
                            .permissions()
                            .contains(&Permission::View)
                            .then_some(0),
                    )
                    .await?;
                }
                return Ok(());
            }
            Completed::SessionDisplay(id) => {
                match self.select_display(id, outputs, congestion).await {
                    Ok(next) => *capture = Some(next),
                    Err(error) if self.windows_sessions.is_some() => {
                        self.desktop_error(error, capture, outputs).await?;
                    }
                    Err(error) => {
                        tracing::warn!(%error, id, "session display capture could not start")
                    }
                }
                return Ok(());
            }
            Completed::Display(id, frames) => {
                let result = match frames {
                    Ok((frames, lease)) => {
                        let display = self.displays.get(id);
                        if let Some(display) = display {
                            let dimensions = (display.width, display.height);
                            self.install_capture(id, frames, dimensions, outputs, congestion)
                                .await
                                .map(|mut next| {
                                    next.worker = Some(lease);
                                    next
                                })
                        } else {
                            return Ok(());
                        }
                    }
                    Err(status) => {
                        tracing::warn!(?status, id, "display capture could not start");
                        return Ok(());
                    }
                };
                match result {
                    Ok(next) => *capture = Some(next),
                    Err(error) => {
                        tracing::warn!(%error, id, "display capture could not be installed")
                    }
                }
                return Ok(());
            }
        };
        let outcome = match effect {
            Effect::Reply(outcome) => outcome,
            Effect::Zoom(outcome) => {
                let workspace = self.workspace.as_mut().expect("workspace backend");
                if let Some(target) = &mut workspace.target
                    && let Some(zoom) = &outcome.response.zoom
                    && zoom.input_id == target.input_id
                {
                    target.zoom = Some(zoom.clone());
                    let target = target.clone();
                    self.publish_target(Some(target)).await?;
                }
                outcome
            }
            Effect::Selected(selected, focus, resize) => {
                let status = match self
                    .install_window(*selected, capture, outputs, congestion)
                    .await
                {
                    Ok(()) => Status::Success,
                    Err(error) => {
                        tracing::warn!(%error, "window capture could not be installed");
                        self.leave_workspace(capture, Some(0)).await?;
                        native_capture_status(&error)
                    }
                };
                let mut outcome = selection_outcome(status, focus, resize);
                if status == Status::Success {
                    outcome.response.zoom = self
                        .workspace
                        .as_ref()
                        .and_then(|workspace| workspace.target.as_ref()?.zoom.clone());
                }
                outcome
            }
            Effect::SelectionFailed(outcome) => {
                self.clear_window(capture, Some(0)).await?;
                outcome
            }
            Effect::Restored { status, adjusted } => {
                if status != Status::Success {
                    tracing::warn!(?status, "workspace window restoration deferred");
                }
                let workspace = self.workspace.as_mut().expect("workspace backend");
                if let Some(adjusted) = adjusted
                    && let Some(target) = &mut workspace.target
                    && (target.adjusted != adjusted
                        || (status == Status::Success
                            && target.zoom.as_ref().is_some_and(|zoom| zoom.level != 0)))
                {
                    target.adjusted = adjusted;
                    if status == Status::Success
                        && let Some(zoom) = &mut target.zoom
                    {
                        zoom.level = 0;
                    }
                    let target = target.clone();
                    self.publish_target(Some(target)).await?;
                }
                status.into()
            }
        };
        if let Some(reply) = reply {
            let _ = reply.send(outcome);
        }
        Ok(())
    }

    async fn install_window(
        &mut self,
        selected: Selected,
        capture: &mut Option<Capture>,
        outputs: &mut HashMap<u64, VideoOutput>,
        congestion: &CongestionController,
    ) -> Result<()> {
        let dimensions = (selected.first.width, selected.first.height);
        let mut next = self
            .install_capture(VIDEO_ID, selected.frames, dimensions, outputs, congestion)
            .await?;
        next.worker = Some(selected.lease);
        let workspace = self.workspace.as_mut().expect("workspace backend");
        workspace.display_start = None;
        workspace.input_id += 1;
        next.workspace_input_id = workspace.input_id;
        next.first = Some(VideoInput::Local(selected.first));
        let target = WorkspaceTarget {
            window: Some(selected.window),
            input_id: next.workspace_input_id,
            width: dimensions.0,
            height: dimensions.1,
            adjusted: selected.adjusted,
            zoom: selected.zoom.map(|mut zoom| {
                zoom.input_id = workspace.input_id;
                zoom
            }),
            capture_mode: selected.mode as i32,
        };
        workspace.virtual_display = selected.display;
        workspace.capture_geometry = Some(geometry_signature(&self.displays, selected.geometry.0));
        workspace.geometry = Some(selected.geometry);
        workspace.frame = next.first.as_ref().and_then(VideoInput::local).cloned();
        workspace.target = Some(target.clone());
        *capture = Some(next);
        self.publish_target(Some(target)).await
    }

    // A fallback of zero prefers the preceding display, then the primary.
    async fn clear_window(
        &mut self,
        capture: &mut Option<Capture>,
        fallback: Option<u64>,
    ) -> Result<()> {
        let workspace = self.workspace.as_mut().expect("workspace backend");
        let active = workspace.target.take().is_some();
        workspace.frame = None;
        workspace.geometry = None;
        workspace.geometry_read = None;
        workspace.capture_geometry = None;
        workspace.virtual_display = None;
        if active {
            let _ = self.resources.input.borrow_mut().release_all();
            *capture = None;
            self.publish_target(None).await?;
        }
        if let Some(fallback) = fallback {
            self.start_workspace_display(fallback, capture.as_ref());
        } else {
            self.workspace
                .as_mut()
                .expect("workspace backend")
                .display_start = None;
        }
        Ok(())
    }

    pub(super) async fn leave_workspace(
        &mut self,
        capture: &mut Option<Capture>,
        fallback: Option<u64>,
    ) -> Result<()> {
        self.clear_window(capture, fallback).await?;
        let workspace = self.workspace.as_mut().expect("workspace backend");
        workspace.cancel();
        workspace.restore();
        Ok(())
    }

    pub(super) fn start_workspace_display(&mut self, preferred: u64, active: Option<&Capture>) {
        let workspace = self.workspace.as_mut().expect("workspace backend");
        let id = [Some(preferred), workspace.desktop_display]
            .into_iter()
            .flatten()
            .find(|id| self.displays.get(*id).is_some())
            .or_else(|| {
                let inventory = self.displays.display_list();
                inventory
                    .displays
                    .iter()
                    .find(|display| display.primary)
                    .or(inventory.displays.first())
                    .map(|display| display.id)
            });
        let Some(id) = id else { return };
        let display = self.displays.get(id).expect("mapped display");
        if active.is_some_and(|active| {
            active.id == id && active.dimensions == (display.width, display.height)
        }) {
            workspace.display_start = None;
            return;
        }
        workspace.desktop_display = Some(id);
        let display = display.id.clone();
        let worker = if self.resources.capturer.display_capture_factory().is_some() {
            None
        } else {
            workspace.display_capture.clone()
        };
        workspace.display_start = Some(Box::pin(async move {
            match worker {
                Some(worker) => {
                    Completed::Display(id, worker.start(Source::Display(display)).await)
                }
                None => Completed::SessionDisplay(id),
            }
        }));
    }

    async fn publish_target(&self, target: Option<WorkspaceTarget>) -> Result<()> {
        self.session
            .control_sender()
            .send_wait(message(Payload::WorkspaceTargetUpdate(
                WorkspaceTargetUpdate { target },
            )))
            .await
    }

    pub(super) async fn workspace_frame(&mut self, frame: &kd_capture::Frame) -> Result<()> {
        let Some(workspace) = &mut self.workspace else {
            return Ok(());
        };
        let Some(target) = &mut workspace.target else {
            return Ok(());
        };
        workspace.frame = Some(frame.clone());
        if (target.width, target.height) != (frame.width, frame.height) {
            target.width = frame.width;
            target.height = frame.height;
            let target = target.clone();
            self.publish_target(Some(target)).await?;
        }
        Ok(())
    }

    pub(super) async fn workspace_grants_changed(
        &mut self,
        grants: &[Permission],
        updated: &[Permission],
        capture: &mut Option<Capture>,
    ) -> Result<()> {
        let Some(workspace) = &mut self.workspace else {
            return Ok(());
        };
        if grants.contains(&Permission::View) && !updated.contains(&Permission::View) {
            workspace.screen = None;
            self.leave_workspace(capture, None).await?;
        } else if grants.contains(&Permission::Input) && !updated.contains(&Permission::Input) {
            if workspace.virtual_display.is_some() {
                self.leave_workspace(capture, Some(0)).await?;
            } else {
                workspace.cancel();
                workspace.restore();
            }
        }
        Ok(())
    }

    pub(super) async fn workspace_capture_ended(
        &mut self,
        capture: &mut Option<Capture>,
        input: bool,
    ) -> Result<()> {
        let workspace = self.workspace.as_mut().expect("workspace backend");
        if workspace.virtual_display.is_some()
            && let Some(id) = workspace.target_id()
        {
            *capture = None;
            if !workspace.selecting() {
                workspace.cancel();
                workspace.pending = Some(Pending {
                    task: workspace.select_window(
                        id,
                        SelectionOptions {
                            focus: false,
                            allow_input: input,
                            resize: if input {
                                workspace.screen.ok_or(Status::InvalidRequest)
                            } else {
                                Err(Status::PermissionDenied)
                            },
                            zoom: workspace
                                .target
                                .as_ref()
                                .is_some_and(|target| target.zoom.is_some()),
                            display: DisplayMode::RetireVirtual,
                        },
                    ),
                    reply: None,
                    selecting: true,
                });
            }
            Ok(())
        } else {
            self.leave_workspace(capture, Some(0)).await
        }
    }

    async fn update_geometry(
        &mut self,
        result: StatusResult<ObservedGeometry>,
        capture: &mut Option<Capture>,
    ) -> Result<()> {
        let workspace = self.workspace.as_mut().expect("workspace backend");
        let Some(id) = workspace.target_id() else {
            return Ok(());
        };
        match result {
            Err(Status::WindowNotFound) => self.leave_workspace(capture, Some(0)).await?,
            Ok((rect, observed)) => {
                workspace.geometry = Some((rect, observed));
                if cfg!(target_os = "macos")
                    && workspace.virtual_display.is_none()
                    && workspace.pending.is_none()
                    && workspace.capture_geometry != Some(geometry_signature(&self.displays, rect))
                {
                    workspace.pending = Some(Pending {
                        task: workspace.select_window(
                            id,
                            SelectionOptions {
                                focus: false,
                                allow_input: false,
                                resize: Err(Status::Unspecified),
                                zoom: workspace
                                    .target
                                    .as_ref()
                                    .is_some_and(|target| target.zoom.is_some()),
                                display: if workspace.target.as_ref().is_some_and(|target| {
                                    target.capture_mode()
                                        == WorkspaceCaptureMode::VirtualDisplayFallback
                                }) {
                                    DisplayMode::VirtualUnavailable
                                } else {
                                    DisplayMode::Window
                                },
                            },
                        ),
                        reply: None,
                        selecting: true,
                    });
                }
            }
            Err(_) => workspace.geometry = None,
        }
        Ok(())
    }

    pub(super) fn map_workspace_input(
        &self,
        input: &mut wire::SessionMessage,
    ) -> Option<WorkspaceInput> {
        let Some(workspace) = &self.workspace else {
            return Some(WorkspaceInput::Normal);
        };
        let Some(target) = &workspace.target else {
            return Some(WorkspaceInput::Normal);
        };
        if let Some(Payload::MouseMove(event)) = &mut input.payload {
            if event.display_id != target.input_id {
                return None;
            }
            let (geometry, observed) = workspace.geometry?;
            if observed.elapsed() > MAX_GEOMETRY_AGE {
                return None;
            }
            if let Some(display) = workspace.virtual_display {
                let (x, y) = virtual_point(
                    display.bounds,
                    (target.width, target.height),
                    (event.x, event.y),
                )?;
                return Some(WorkspaceInput::VirtualPointer(x, y));
            }
            let (display, x, y) = map_point(
                geometry,
                (target.width, target.height),
                (event.x, event.y),
                &self.displays.input_geometries(),
                cfg!(target_os = "macos"),
            )?;
            *event = wire::MouseMove {
                display_id: display,
                x,
                y,
            };
        }
        Some(WorkspaceInput::Normal)
    }
}

fn virtual_point(
    bounds: kd_capture::Rect,
    size: (u32, u32),
    point: (i32, i32),
) -> Option<(f64, f64)> {
    if point.0 < 0 || point.1 < 0 || point.0 as u32 >= size.0 || point.1 as u32 >= size.1 {
        return None;
    }
    Some((
        f64::from(bounds.x) + f64::from(point.0) * f64::from(bounds.width) / f64::from(size.0),
        f64::from(bounds.y) + f64::from(point.1) * f64::from(bounds.height) / f64::from(size.1),
    ))
}

async fn start_capture(
    capture: &CaptureWorker,
    source: Source,
) -> StatusResult<(kd_capture::FrameReceiver, CaptureLease, kd_capture::Frame)> {
    let (mut frames, lease) = capture.start(source).await?;
    let first = tokio::time::timeout(FIRST_FRAME_TIMEOUT, frames.recv())
        .await
        .map_err(|_| Status::Timeout)?
        .ok_or(Status::WindowNotFound)?;
    if !valid_dimensions(first.width, first.height) {
        return Err(Status::Unsupported);
    }
    Ok((frames, lease, first))
}

fn desktop_action(
    desk: DesktopQueue,
    action: impl FnOnce(&mut dyn WorkspaceDesktop) -> Status + Send + 'static,
) -> Job<Effect> {
    Box::pin(async move {
        Effect::Reply(
            desk.call(move |desk, _| action(desk))
                .await
                .unwrap_or_else(|status| status)
                .into(),
        )
    })
}

fn observe_geometry(desk: &dyn WorkspaceDesktop, id: u64) -> StatusResult<ObservedGeometry> {
    desk.geometry(id).map(|rect| (rect, Instant::now()))
}

fn selection_outcome(status: Status, focus: Status, resize: Status) -> Outcome {
    let mut outcome = Outcome::from(status);
    outcome.response.focus_status = focus as i32;
    outcome.response.resize_status = resize as i32;
    outcome
}

async fn restore_status(desk: &DesktopQueue) -> Status {
    match desk.restore(None).await {
        Ok((status, _)) | Err(status) => status,
    }
}

fn valid_screen(screen: &WorkspaceScreen) -> bool {
    valid_dimensions(screen.width, screen.height)
        && screen.scale.is_finite()
        && screen.scale > 0.0
        && matches!(
            Orientation::try_from(screen.orientation),
            Ok(Orientation::Portrait | Orientation::Landscape)
        )
}

fn native_capture_status(error: &Error) -> Status {
    match error {
        Error::Unsupported(_) | Error::Capture(kd_capture::CaptureError::Unsupported) => {
            Status::Unsupported
        }
        Error::PermissionDenied | Error::Capture(kd_capture::CaptureError::PermissionDenied) => {
            Status::PermissionDenied
        }
        Error::Capture(kd_capture::CaptureError::WindowNotFound) => Status::WindowNotFound,
        Error::Timeout | Error::Capture(kd_capture::CaptureError::Timeout(_)) => Status::Timeout,
        _ => Status::SystemDenied,
    }
}

fn geometry_signature(displays: &DisplayMap, geometry: WorkspaceGeometry) -> (f64, f64, f64) {
    let display_scale = if cfg!(target_os = "macos") {
        let overlap = |d: &DisplayGeometry| {
            ((d.origin_x + f64::from(d.pixel_width) / d.scale_factor)
                .min(geometry.x + geometry.width)
                - d.origin_x.max(geometry.x))
            .max(0.0)
                * ((d.origin_y + f64::from(d.pixel_height) / d.scale_factor)
                    .min(geometry.y + geometry.height)
                    - d.origin_y.max(geometry.y))
                .max(0.0)
        };
        displays
            .input_geometries()
            .iter()
            .max_by(|a, b| overlap(a).total_cmp(&overlap(b)))
            .map_or(1.0, |d| d.scale_factor)
    } else {
        1.0
    };
    (geometry.width, geometry.height, display_scale)
}

fn map_point(
    rect: WorkspaceGeometry,
    size: (u32, u32),
    point: (i32, i32),
    displays: &[DisplayGeometry],
    logical: bool,
) -> Option<(u64, i32, i32)> {
    let x =
        rect.x + f64::from(point.0.clamp(0, size.0 as i32 - 1)) * rect.width / f64::from(size.0);
    let y =
        rect.y + f64::from(point.1.clamp(0, size.1 as i32 - 1)) * rect.height / f64::from(size.1);
    displays.iter().find_map(|d| {
        let scale = if logical { d.scale_factor } else { 1.0 };
        let x = ((x - d.origin_x) * scale).floor();
        let y = ((y - d.origin_y) * scale).floor();
        (x >= 0.0 && y >= 0.0 && x < f64::from(d.pixel_width) && y < f64::from(d.pixel_height))
            .then_some((d.id, x as i32, y as i32))
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn pointer_uses_window_pixels_across_displays_and_dpi() {
        let displays = [
            DisplayGeometry {
                id: 1,
                pixel_width: 1600,
                pixel_height: 1200,
                scale_factor: 2.0,
                origin_x: -800.0,
                origin_y: 0.0,
            },
            DisplayGeometry {
                id: 2,
                pixel_width: 1000,
                pixel_height: 800,
                scale_factor: 1.0,
                origin_x: 0.0,
                origin_y: 0.0,
            },
        ];
        let window = WorkspaceGeometry {
            x: -100.0,
            y: 50.0,
            width: 200.0,
            height: 400.0,
        };
        assert_eq!(
            map_point(window, (400, 800), (-4, 0), &displays, true),
            Some((1, 1400, 100))
        );
        assert_eq!(
            map_point(window, (400, 800), (200, 200), &displays, true),
            Some((2, 0, 150))
        );
        assert_eq!(
            map_point(window, (400, 800), (999, 999), &displays, true),
            Some((2, 99, 449))
        );
        assert_eq!(
            map_point(window, (400, 800), (0, 0), &displays, false),
            Some((1, 700, 50))
        );
    }
}
