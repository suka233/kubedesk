use std::rc::Rc;

use async_trait::async_trait;
use futures::future::LocalBoxFuture;
use kd_capture::{DisplayInfo, Frame, FrameReceiver};
use kd_proto::v1::{
    self as wire, Feature, MatchWindowAction as Action, MatchWindowSize, Permission, Platform,
    VirtualDisplayStatus as Status, session_message::Payload,
};

use super::match_window_slot::{MatchWindowOwner, TakeoverAttempt};
use super::*;
use crate::runtime::collaboration::capture::DisplayCapture;

type Outcome<T> = std::result::Result<T, Status>;
const FIRST_FRAME_TIMEOUT: Duration = Duration::from_secs(10);
const RESIZE_FRAME_TIMEOUT: Duration = Duration::from_secs(3);

/// The matched virtual display owned by one incoming session.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[cfg_attr(feature = "screen", derive(serde::Deserialize, serde::Serialize))]
pub struct MatchedDisplay {
    /// Display ID in the current session.
    pub id: u64,
    /// Width in physical pixels.
    pub width: u32,
    /// Height in physical pixels.
    pub height: u32,
    /// Whether the display uses a two-times backing scale.
    pub hi_dpi: bool,
}

impl From<wire::MatchedDisplay> for MatchedDisplay {
    fn from(display: wire::MatchedDisplay) -> Self {
        Self {
            id: display.display_id,
            width: display.width,
            height: display.height,
            hi_dpi: display.hi_dpi,
        }
    }
}

/// Owns the native display and the desktop changes made for a window match.
pub trait MatchWindowLease: Send {
    /// Returns the live display geometry for capture and input.
    fn display(&self) -> Outcome<DisplayInfo>;
    /// Changes the display mode or replaces the display while retaining the original placements.
    fn resize(&mut self, size: MatchWindowSize) -> Outcome<()>;
    /// Replaces a display whose capture did not follow the new mode.
    fn rebuild(&mut self, _size: MatchWindowSize) -> Outcome<()> {
        Err(Status::Unsupported)
    }
    /// Schedules release of the previous display after the replacement capture is ready.
    fn capture_ready(&mut self) {}
    /// Restores the desktop and releases the display. Drop must also restore on cancellation.
    fn restore(&mut self) -> Outcome<()>;
    /// Signals that platform controls restored the desktop independently of this session.
    fn restoration(&self) -> Option<watch::Receiver<bool>> {
        None
    }
}

/// Platform operations and local panel updates for window matching.
#[async_trait(?Send)]
pub trait MatchWindowBackend {
    /// Current host settings, accessibility permission and ownership.
    fn availability(&self) -> Status;
    /// Checks availability without a synchronous wait when the backend requires native I/O.
    async fn availability_async(&self) -> Status {
        self.availability()
    }
    /// Creates the display and moves windows from the selected native display.
    /// Retains the reservation until the native lease and desktop lock have been released.
    async fn start(
        &self,
        source: &DisplayInfo,
        size: MatchWindowSize,
        reservation: MatchWindowReservation,
    ) -> Outcome<Box<dyn MatchWindowLease>>;
    /// Reports the active display to the host panel.
    fn changed(&self, display: Option<MatchedDisplay>);
}

pub(super) struct OwnedMatchWindow {
    pub(super) display: wire::MatchedDisplay,
    lease: Box<dyn MatchWindowLease>,
    previous: Vec<u64>,
    restore_source: bool,
    owner: MatchWindowOwner,
}

impl OwnedMatchWindow {
    pub(super) fn display_info(&self) -> Outcome<DisplayInfo> {
        self.lease.display()
    }

    pub(super) fn restoration(&self) -> Option<watch::Receiver<bool>> {
        self.lease.restoration()
    }

    fn restore(mut self) -> Status {
        let status = self.lease.restore().err().unwrap_or(Status::Success);
        let _ = self.owner.restored.set(status);
        status
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub(super) struct MatchWindowAvailability {
    pub(super) status: Status,
    pub(super) occupant: Option<u64>,
}

pub(super) struct MatchWindowOperation {
    request_id: u64,
    cancellation: watch::Sender<Option<Status>>,
    pub(super) waiting_for_release: bool,
    pub(super) restoring: bool,
    job: LocalBoxFuture<'static, Result<MatchWindowEffect>>,
}

pub(super) struct MatchWindowStart {
    source: DisplayInfo,
    size: MatchWindowSize,
    previous: Vec<u64>,
}

pub(super) enum MatchWindowEffect {
    Released(MatchWindowStart, TakeoverAttempt, Status),
    Update(MatchWindowUpdate, Outcome<MatchWindowProgress>),
    StartFailed(Vec<u64>, Status, Instant),
    Restored {
        display_id: u64,
        previous: Vec<u64>,
        physical: Option<(u64, Rc<DisplayCapture>)>,
        started: Instant,
        restored_at: Instant,
        status: Status,
        reply: RestoreReply,
    },
}

pub(super) struct MatchWindowUpdate {
    state: OwnedMatchWindow,
    started: Instant,
    takeover: Option<TakeoverAttempt>,
}

pub(super) struct MatchDisplay {
    info: DisplayInfo,
    ready: Instant,
}

impl MatchDisplay {
    fn read(state: &OwnedMatchWindow) -> Outcome<Self> {
        let ready = Instant::now();
        let info = state.display_info()?;
        Ok(Self { info, ready })
    }
}

pub(super) enum MatchWindowProgress {
    DisplayReady(MatchDisplay, Option<MatchWindowSize>),
    CaptureReady(MatchDisplay, Box<MatchCapture>),
    Rebuild(MatchWindowSize),
}

pub(super) struct MatchCapture {
    stream: Rc<DisplayCapture>,
    frames: FrameReceiver,
    first: Frame,
}

async fn first_display_frame(
    stream: &DisplayCapture,
    frames: &mut FrameReceiver,
    size: (u32, u32),
) -> Option<Frame> {
    tokio::time::timeout(FIRST_FRAME_TIMEOUT, async {
        if !stream.started().await {
            return None;
        }
        while let Some(frame) = frames.recv().await {
            if (frame.width, frame.height) == size {
                return Some(frame);
            }
        }
        None
    })
    .await
    .ok()
    .flatten()
}

pub(super) enum RestoreReply {
    End(Status),
    Failed(Status),
    StartFailed(Status),
    HostRestored { opening: bool },
}

impl RestoreReply {
    fn failed(status: Status, old_id: u64) -> Self {
        if old_id == 0 {
            Self::StartFailed(status)
        } else {
            Self::Failed(status)
        }
    }
}

pub(super) struct MatchWindowVideo<'a> {
    pub capture: &'a mut Option<Capture>,
    pub concurrent: &'a mut Vec<Capture>,
    pub outputs: &'a mut HashMap<u64, VideoOutput>,
    pub congestion: &'a CongestionController,
    pub restored_video_after: &'a mut Option<(u64, Instant)>,
}

impl MatchWindowVideo<'_> {
    pub(super) fn selection(&self) -> Vec<u64> {
        self.capture
            .iter()
            .chain(self.concurrent.iter())
            .map(|capture| capture.id)
            .collect()
    }

    fn stop_single(&mut self, resources: &mut SessionResources) {
        if self.capture.take().is_some()
            && let Err(error) = resources.capturer.stop()
        {
            tracing::warn!(%error, "could not stop capture for window matching");
        }
    }
}

impl HostSession {
    /// Attaches a window matching backend to a host with a display capture factory.
    pub fn with_match_window(mut self, backend: Box<dyn MatchWindowBackend>) -> Self {
        self.match_window_backend = Some(Rc::from(backend));
        self
    }

    pub(super) fn match_window_negotiated(&self) -> bool {
        let ready = self.session.ready().expect("authenticated");
        ready.negotiated.features.contains(&Feature::MatchWindow)
            && matches!(
                ready.peer_platform,
                Platform::Macos | Platform::Windows | Platform::Linux
            )
    }

    pub(super) fn match_window_multi_display(&self) -> bool {
        let ready = self.session.ready().expect("authenticated");
        self.multi_display()
            && !ready.recording_required
            && self.match_window_negotiated()
            && ready
                .negotiated
                .features
                .contains(&Feature::MatchWindowMultiDisplay)
    }

    fn match_window_takeover_negotiated(&self) -> bool {
        self.session
            .ready()
            .expect("authenticated")
            .match_window_takeover
    }

    /// Availability included in the display list for the controller.
    pub(super) async fn report_match_window_status(
        &self,
        grants: &[Permission],
    ) -> MatchWindowAvailability {
        let available = self.match_window_availability(grants).await;
        if self.reported_match_window_status.replace(available) != available {
            tracing::info!(?available, "window match availability advertised");
        }
        available
    }

    pub(super) async fn match_window_availability(
        &self,
        grants: &[Permission],
    ) -> MatchWindowAvailability {
        let status = if !self.match_window_negotiated() {
            Status::Unspecified
        } else if !grants.contains(&Permission::View) || !grants.contains(&Permission::Input) {
            Status::PermissionDenied
        } else if let Some(backend) = &self.match_window_backend {
            backend.availability_async().await
        } else {
            Status::Unsupported
        };
        let occupant = matches!(status, Status::Success | Status::Occupied)
            .then(|| self.match_window_occupant())
            .flatten();
        MatchWindowAvailability {
            status: if occupant.is_some() {
                Status::Occupied
            } else {
                status
            },
            occupant,
        }
    }

    fn match_window_occupant(&self) -> Option<u64> {
        let member = self.collaboration();
        member.match_window_slot().occupant(member.peer().id())
    }

    pub(super) fn receive_match_window_request(
        &self,
        request: &wire::MatchWindowRequest,
    ) -> Result<()> {
        if !self.match_window_negotiated() {
            return Err(Error::Protocol("unexpected host control message"));
        }
        if request.request_id == 0 {
            return Err(Error::Protocol("invalid window match request ID"));
        }
        let request_id = request.request_id;
        let action = request.action();
        let size = request.size.as_ref();
        tracing::info!(
            request_id,
            ?action,
            width = size.map(|size| size.width),
            height = size.map(|size| size.height),
            hi_dpi = size.map(|size| size.hi_dpi),
            "window match request received"
        );
        Ok(())
    }

    pub(super) async fn match_window_request(
        &mut self,
        request: wire::MatchWindowRequest,
        canceling: bool,
        grants: &[Permission],
        video: MatchWindowVideo<'_>,
    ) -> Result<()> {
        let request_id = request.request_id;
        let action = request.action();
        let takeover = action == Action::TakeOver;
        if takeover && !self.match_window_takeover_negotiated() {
            return self
                .publish_match_window_result(request_id, Status::Unsupported, false, grants, &video)
                .await;
        }
        if action != Action::End && self.collaboration().peer().shared_action().is_err() {
            return self
                .publish_match_window_result(
                    request_id,
                    if takeover {
                        Status::ControlRequired
                    } else {
                        self.control_required_status()
                    },
                    false,
                    grants,
                    &video,
                )
                .await;
        }
        let status = match action {
            Action::End => {
                if self.begin_match_restore(request_id, RestoreReply::End(Status::Success)) {
                    return Ok(());
                } else if canceling {
                    Status::Success
                } else {
                    Status::NotFound
                }
            }
            _ if self.macos_locked() => Status::CreationFailed,
            action => {
                let available = self.match_window_availability(grants).await;
                let can_replace = takeover && available.occupant.is_some();
                if available.status != Status::Success && !can_replace {
                    if self.begin_match_restore(request_id, RestoreReply::Failed(available.status))
                    {
                        return Ok(());
                    }
                    available.status
                } else if let Some(size) = request.size.filter(valid_size) {
                    match action {
                        Action::Start | Action::TakeOver if self.matched_display.is_some() => {
                            Status::SessionLimit
                        }
                        Action::Start | Action::TakeOver
                            if !self.app_views.is_empty() && !self.match_window_multi_display() =>
                        {
                            Status::SessionLimit
                        }
                        Action::Start | Action::TakeOver => {
                            let previous = video.selection();
                            if previous
                                .iter()
                                .filter(|&&id| {
                                    self.displays.is_app_view(id)
                                        && !self.displays.is_app_view_window(id)
                                })
                                .count()
                                >= super::super::media::MAX_SUBSCRIBED_DISPLAYS
                            {
                                return self
                                    .publish_match_window_result(
                                        request_id,
                                        Status::SessionLimit,
                                        false,
                                        grants,
                                        &video,
                                    )
                                    .await;
                            }
                            match self.match_window_source(&previous, can_replace) {
                                Some(source) => {
                                    #[cfg(feature = "workspace")]
                                    if let Some(workspace) = &self.workspace {
                                        if workspace.active() || workspace.selecting() {
                                            return self
                                                .publish_match_window_result(
                                                    request_id,
                                                    Status::SessionLimit,
                                                    false,
                                                    grants,
                                                    &video,
                                                )
                                                .await;
                                        }
                                        self.leave_workspace(video.capture, None).await?;
                                    }
                                    let start = MatchWindowStart {
                                        source,
                                        size,
                                        previous,
                                    };
                                    match self.begin_match_start(request_id, start, takeover) {
                                        Ok(()) => return Ok(()),
                                        Err(status) => status,
                                    }
                                }
                                None => Status::NotFound,
                            }
                        }
                        Action::Resize
                            if self.matched_display.as_ref().is_some_and(|active| {
                                (
                                    active.display.width,
                                    active.display.height,
                                    active.display.hi_dpi,
                                ) == (size.width, size.height, size.hi_dpi)
                            }) =>
                        {
                            Status::Success
                        }
                        Action::Resize if self.matched_display.is_some() => {
                            self.resize_match_window(request_id, size);
                            return Ok(());
                        }
                        Action::Resize => Status::NotFound,
                        _ => Status::InvalidSize,
                    }
                } else {
                    Status::InvalidSize
                }
            }
        };
        self.publish_match_window_result(request_id, status, false, grants, &video)
            .await
    }

    fn match_window_source(&self, previous: &[u64], replacing: bool) -> Option<DisplayInfo> {
        let selected = previous.first().and_then(|&id| self.displays.get(id));
        if let Some(source) = selected.filter(|source| !source.is_virtual) {
            return Some(source.clone());
        }
        // A viewer following the virtual primary may have no physical display selected.
        if replacing {
            let owner = self.collaboration().match_window_slot().owner();
            let physical = self
                .displays
                .entries()
                .iter()
                .map(|(_, info)| info)
                .filter(|info| !info.is_virtual);
            return physical
                .clone()
                .find(|info| owner.as_ref().is_some_and(|owner| info.id == owner.source))
                .or_else(|| physical.clone().find(|info| info.is_primary))
                .or_else(|| physical.into_iter().next())
                .cloned();
        }
        None
    }

    fn begin_match_start(
        &mut self,
        request_id: u64,
        start: MatchWindowStart,
        takeover: bool,
    ) -> Outcome<()> {
        let member = self.collaboration();
        if takeover && member.peer().shared_action().is_err() {
            return Err(Status::ControlRequired);
        }
        if takeover
            && let Some(attempt) = member
                .match_window_slot()
                .begin_takeover(member.peer().id())?
        {
            let (cancellation, mut cancelled) = watch::channel(None);
            self.run_match_window_job(request_id, cancellation, async move {
                let status = tokio::select! {
                    status = attempt.wait_for_release() => status,
                    _ = cancelled.wait_for(Option::is_some) => Status::NotFound,
                };
                Ok(MatchWindowEffect::Released(start, attempt, status))
            });
            self.match_window_operation
                .as_mut()
                .expect("takeover operation")
                .waiting_for_release = true;
            Ok(())
        } else {
            self.start_match_window(request_id, start, None)
        }
    }

    fn start_match_window(
        &mut self,
        request_id: u64,
        start: MatchWindowStart,
        takeover: Option<TakeoverAttempt>,
    ) -> Outcome<()> {
        let MatchWindowStart {
            source,
            size,
            previous,
        } = start;
        let member = self.collaboration();
        let (cancellation, cancelled) = watch::channel(None);
        let (reservation, owner) = member.match_window_slot().reserve(
            member.peer().id(),
            source.id.clone(),
            takeover.as_ref(),
        )?;
        let reservation = reservation.with_cancellation(cancelled);
        let backend = self
            .match_window_backend
            .clone()
            .expect("available backend");
        let started = Instant::now();
        let restore_source = self
            .displays
            .id(&source.id)
            .is_some_and(|id| previous.contains(&id));
        self.run_match_window_job(request_id, cancellation, async move {
            let lease = match backend.start(&source, size, reservation).await {
                Ok(lease) => lease,
                Err(status) => {
                    return Ok(MatchWindowEffect::StartFailed(previous, status, started));
                }
            };
            let (state, display) = tokio::task::spawn_blocking(move || {
                let state = OwnedMatchWindow {
                    display: wire::MatchedDisplay::default(),
                    lease,
                    previous,
                    restore_source,
                    owner,
                };
                let display = MatchDisplay::read(&state);
                (state, display)
            })
            .await
            .map_err(|_| Error::Unavailable)?;
            Ok(MatchWindowEffect::Update(
                MatchWindowUpdate {
                    state,
                    started,
                    takeover,
                },
                display.map(|display| MatchWindowProgress::DisplayReady(display, None)),
            ))
        });
        Ok(())
    }

    fn resize_match_window(&mut self, request_id: u64, size: MatchWindowSize) {
        let state = self.matched_display.take().expect("active match");
        let update = MatchWindowUpdate {
            state,
            started: Instant::now(),
            takeover: None,
        };
        self.change_match_size(request_id, update, size, false);
    }

    fn change_match_size(
        &mut self,
        request_id: u64,
        update: MatchWindowUpdate,
        size: MatchWindowSize,
        rebuild: bool,
    ) {
        self.run_match_window_job(request_id, watch::channel(None).0, async move {
            let MatchWindowUpdate {
                mut state,
                started,
                takeover,
            } = update;
            let (state, display) = tokio::task::spawn_blocking(move || {
                let changed = if rebuild {
                    state.lease.rebuild(size)
                } else {
                    state.lease.resize(size)
                };
                let display = changed.and_then(|()| MatchDisplay::read(&state));
                (state, display)
            })
            .await
            .map_err(|_| Error::Unavailable)?;
            Ok(MatchWindowEffect::Update(
                MatchWindowUpdate {
                    state,
                    started,
                    takeover,
                },
                display.map(|display| {
                    MatchWindowProgress::DisplayReady(display, (!rebuild).then_some(size))
                }),
            ))
        });
    }

    fn run_match_window_job(
        &mut self,
        request_id: u64,
        cancellation: watch::Sender<Option<Status>>,
        job: impl Future<Output = Result<MatchWindowEffect>> + 'static,
    ) {
        // Pointer coordinates can change before the new layout is published.
        if let Err(error) = self.release_input() {
            tracing::warn!(%error, "could not release input for window matching");
        }
        self.continue_match_window_job(request_id, cancellation, job);
    }

    fn continue_match_window_job(
        &mut self,
        request_id: u64,
        cancellation: watch::Sender<Option<Status>>,
        job: impl Future<Output = Result<MatchWindowEffect>> + 'static,
    ) {
        self.match_window_operation = Some(MatchWindowOperation {
            request_id,
            cancellation,
            waiting_for_release: false,
            restoring: false,
            job: Box::pin(job),
        });
    }

    pub(super) async fn next_match_window(
        operation: &mut Option<MatchWindowOperation>,
    ) -> (u64, Option<Status>, Result<MatchWindowEffect>) {
        let Some(pending) = operation.as_mut() else {
            return std::future::pending().await;
        };
        let effect = pending.job.as_mut().await;
        let pending = operation.take().expect("pending window match");
        let cancelled = *pending.cancellation.borrow();
        (pending.request_id, cancelled, effect)
    }

    pub(super) async fn finish_match_window(
        &mut self,
        request_id: u64,
        cancelled: Option<Status>,
        effect: Result<MatchWindowEffect>,
        grants: &[Permission],
        mut video: MatchWindowVideo<'_>,
    ) -> Result<()> {
        let mut completed_takeover = None;
        let status = match effect.inspect_err(|_| self.match_window_restored())? {
            MatchWindowEffect::Released(start, takeover, released) => {
                if self.session.is_closing() || self.session.end() != SessionEnd::Open {
                    return Ok(());
                }
                let status = if let Some(status) = cancelled {
                    if status == Status::Success {
                        self.notify_match_restored_locally().await?;
                        Status::NotFound
                    } else {
                        status
                    }
                } else if released != Status::Success {
                    released
                } else if self.collaboration().peer().shared_action().is_err() {
                    Status::ControlRequired
                } else {
                    self.match_window_availability(grants).await.status
                };
                let status = if status == Status::Success {
                    match self.start_match_window(request_id, start, Some(takeover)) {
                        Ok(()) => return Ok(()),
                        Err(status) => status,
                    }
                } else {
                    status
                };
                return self
                    .publish_match_window_result(request_id, status, false, grants, &video)
                    .await;
            }
            MatchWindowEffect::Update(update, progress) => {
                let old_id = update.state.display.display_id;
                let available = if let Some(status) = cancelled {
                    status
                } else if self.collaboration().peer().shared_action().is_err() {
                    if update.takeover.is_some() {
                        Status::ControlRequired
                    } else {
                        self.control_required_status()
                    }
                } else {
                    self.match_window_availability(grants).await.status
                };
                let locally_restored = cancelled == Some(Status::Success)
                    || update
                        .state
                        .restoration()
                        .is_some_and(|restored| *restored.borrow());
                let (target, capture) = match if locally_restored {
                    self.matched_display = Some(update.state);
                    self.begin_match_restore(
                        request_id,
                        RestoreReply::HostRestored {
                            opening: old_id == 0,
                        },
                    );
                    return Ok(());
                } else if available == Status::Success {
                    progress
                } else {
                    Err(available)
                } {
                    Ok(MatchWindowProgress::DisplayReady(display, resize)) => {
                        self.prepare_match_capture(request_id, update, display, resize);
                        return Ok(());
                    }
                    Ok(MatchWindowProgress::Rebuild(size)) => {
                        self.change_match_size(request_id, update, size, true);
                        return Ok(());
                    }
                    Ok(MatchWindowProgress::CaptureReady(display, capture)) => (display, capture),
                    Err(status) => {
                        self.matched_display = Some(update.state);
                        self.begin_match_restore(request_id, RestoreReply::failed(status, old_id));
                        return Ok(());
                    }
                };
                let first_frame = capture.first.timestamp;
                let MatchWindowUpdate {
                    state,
                    started,
                    takeover,
                } = update;
                self.matched_display = Some(state);
                match self
                    .install_match_capture(old_id, &target.info.id, *capture, &mut video)
                    .await
                {
                    Ok(matched) => {
                        self.matched_display
                            .as_mut()
                            .expect("active match")
                            .lease
                            .capture_ready();
                        self.match_window_backend
                            .as_ref()
                            .expect("active match backend")
                            .changed(Some(matched.into()));
                        completed_takeover = takeover;
                        tracing::info!(
                            request_id,
                            action = if old_id == 0 { "start" } else { "resize" },
                            display_id = matched.display_id,
                            width = matched.width,
                            height = matched.height,
                            hi_dpi = matched.hi_dpi,
                            in_place = old_id == matched.display_id,
                            display_ready_ms =
                                target.ready.duration_since(started).as_millis() as u64,
                            first_frame_ms =
                                first_frame.saturating_duration_since(started).as_millis() as u64,
                            capture_switch_ms = started.elapsed().as_millis() as u64,
                            "window match capture switched"
                        );
                        Status::Success
                    }
                    Err(error) => {
                        tracing::warn!(%error, "could not start window match capture");
                        self.begin_match_restore(
                            request_id,
                            RestoreReply::failed(Status::CreationFailed, old_id),
                        );
                        return Ok(());
                    }
                }
            }
            MatchWindowEffect::StartFailed(previous, status, started) => {
                self.resume_after_match(previous, true, grants, &mut video)
                    .await?;
                tracing::info!(
                    request_id,
                    ?status,
                    elapsed_ms = started.elapsed().as_millis() as u64,
                    "window match start failed"
                );
                match cancelled.unwrap_or(status) {
                    Status::Success => {
                        self.notify_match_restored_locally().await?;
                        Status::NotFound
                    }
                    status => status,
                }
            }
            MatchWindowEffect::Restored {
                display_id,
                previous,
                physical,
                started,
                restored_at,
                status,
                reply,
            } => {
                self.match_window_restored();
                let restore_saved = !self.match_window_multi_display()
                    || matches!(
                        reply,
                        RestoreReply::StartFailed(_) | RestoreReply::HostRestored { opening: true }
                    );
                let mut selected = if restore_saved {
                    previous
                } else {
                    video.selection()
                };
                if (request_id != 0 || matches!(reply, RestoreReply::HostRestored { .. }))
                    && !restore_saved
                    && let Some((physical_id, _)) = &physical
                    && !selected.iter().any(|&id| {
                        self.displays
                            .get(id)
                            .is_some_and(|display| !display.is_virtual)
                    })
                    && let Some(index) = selected.iter().position(|&id| id == display_id)
                {
                    selected[index] = *physical_id;
                }
                selected.retain(|&id| id != display_id);
                self.resume_after_match(selected, restore_saved, grants, &mut video)
                    .await?;
                if let Some(active) = video.capture.as_mut().or(video.concurrent.first_mut())
                    && self
                        .displays
                        .get(active.id)
                        .is_some_and(|display| !display.is_virtual)
                {
                    // The physical stream was prewarmed before the layout was
                    // restored. Drop its queued frames and cached keyframe source.
                    active.first = None;
                    active.last_frame = None;
                    active.need_keyframe = true;
                    *video.restored_video_after = Some((active.id, restored_at));
                }
                if video
                    .capture
                    .as_ref()
                    .is_some_and(|capture| capture.id == display_id)
                {
                    video.stop_single(&mut self.resources);
                }
                video.concurrent.retain(|active| active.id != display_id);
                video.outputs.remove(&display_id);
                drop(physical);
                tracing::info!(
                    request_id,
                    display_id,
                    ?status,
                    desktop_restored_ms = restored_at.duration_since(started).as_millis() as u64,
                    capture_resumed_ms = started.elapsed().as_millis() as u64,
                    "window match ended"
                );
                match reply {
                    RestoreReply::Failed(reason) | RestoreReply::StartFailed(reason) => reason,
                    RestoreReply::End(reason) if status == Status::Success => reason,
                    RestoreReply::End(_) => status,
                    RestoreReply::HostRestored { .. } => {
                        if status == Status::Success {
                            self.notify_match_restored_locally().await?;
                            if request_id == 0 {
                                Status::Success
                            } else {
                                Status::NotFound
                            }
                        } else {
                            status
                        }
                    }
                }
            }
        };
        if completed_takeover.is_some()
            && (self.session.is_closing() || self.session.end() != SessionEnd::Open)
        {
            self.end_match_window(Status::Success);
            return Ok(());
        }
        if request_id != 0 && status == Status::Success {
            self.collaboration()
                .peer()
                .announce(wire::SharedAction::MatchWindow);
        }
        self.publish_match_window_result(request_id, status, true, grants, &video)
            .await?;
        if let Some(takeover) = completed_takeover {
            takeover.complete();
        }
        Ok(())
    }

    fn prepare_match_capture(
        &mut self,
        request_id: u64,
        update: MatchWindowUpdate,
        target: MatchDisplay,
        resize: Option<MatchWindowSize>,
    ) {
        let native_id = &target.info.id;
        let old_id = update.state.display.display_id;
        let active = resize
            .filter(|_| self.displays.id(native_id) == Some(old_id))
            .and_then(|_| self.collaboration().existing_capture(native_id));
        let resize_in_place = resize.filter(|_| active.is_some());
        let capture = active
            .map(|stream| (stream.subscribe(), stream))
            .or_else(|| {
                self.collaboration().capture(
                    &target.info,
                    &*self.resources.capturer,
                    true,
                    Default::default(),
                )
            });
        let (cancellation, mut cancelled) = watch::channel(None);
        let mut restoration = update.state.restoration();
        self.continue_match_window_job(request_id, cancellation, async move {
            let prepare = async {
                let Some((mut frames, stream)) = capture else {
                    return Err(Status::CreationFailed);
                };
                let size = (target.info.width, target.info.height);
                let first = if let Some(resize) = resize_in_place {
                    let deadline = target.ready + RESIZE_FRAME_TIMEOUT;
                    let frame =
                        tokio::time::timeout_at(deadline.into(), stream.update_size(size)).await;
                    match frame {
                        Ok(Ok(frame)) if frame.timestamp <= deadline => Some(frame),
                        other => {
                            let error = other.ok().and_then(|result| result.err());
                            tracing::warn!(
                                request_id,
                                display_id = old_id,
                                width = size.0,
                                height = size.1,
                                elapsed_ms = target.ready.elapsed().as_millis() as u64,
                                reason = if error.is_some() {
                                    "stream update failed"
                                } else {
                                    "no frame at the new size"
                                },
                                ?error,
                                "rebuilding window match display"
                            );
                            return Ok(MatchWindowProgress::Rebuild(resize));
                        }
                    }
                } else {
                    first_display_frame(&stream, &mut frames, size).await
                };
                first
                    .map(|first| {
                        MatchWindowProgress::CaptureReady(
                            target,
                            Box::new(MatchCapture {
                                stream,
                                frames,
                                first,
                            }),
                        )
                    })
                    .ok_or(Status::CreationFailed)
            };
            let progress = tokio::select! {
                result = prepare => result,
                _ = cancelled.wait_for(Option::is_some) => Err(Status::NotFound),
                _ = async {
                    if let Some(restored) = &mut restoration {
                        let _ = restored.wait_for(|&done| done).await;
                    } else {
                        std::future::pending::<()>().await;
                    }
                } => Err(Status::NotFound),
            };
            if matches!(progress, Err(Status::CreationFailed)) {
                tracing::warn!(
                    request_id,
                    display_id = old_id,
                    "window match capture did not deliver a first frame"
                );
            }
            Ok(MatchWindowEffect::Update(update, progress))
        });
    }

    async fn install_match_capture(
        &mut self,
        old_id: u64,
        native_id: &str,
        mut capture: MatchCapture,
        video: &mut MatchWindowVideo<'_>,
    ) -> Result<wire::MatchedDisplay> {
        let mut selected = video.selection();
        self.refresh_display_inventory().await?;
        let state = self.matched_display.as_mut().expect("active match");
        let (id, info) = self
            .displays
            .entries()
            .iter()
            .find(|(_, info)| info.id == native_id)
            .ok_or(Error::Protocol("matched display missing from inventory"))?;
        let display = wire::MatchedDisplay {
            display_id: *id,
            width: info.width,
            height: info.height,
            hi_dpi: info.scale_factor == 2.0,
        };
        state.display = display;
        let source = self.displays.id(&state.owner.source);
        let id = display.display_id;
        let multi = self.match_window_multi_display();
        if multi {
            let replaced = if old_id == 0 { source } else { Some(old_id) };
            if let Some(index) = selected.iter().position(|id| Some(*id) == replaced) {
                selected[index] = id;
            } else if old_id == 0 {
                // A takeover may start from another session's matched display.
                selected.retain(|&id| self.displays.get(id).is_some());
                let regular: Vec<_> = selected
                    .iter()
                    .enumerate()
                    .filter(|(_, id)| !self.displays.is_app_view_window(**id))
                    .map(|(index, _)| index)
                    .collect();
                if regular.len() == super::super::media::MAX_SUBSCRIBED_DISPLAYS
                    && let Some(index) = regular
                        .into_iter()
                        .find(|&index| !self.displays.is_app_view(selected[index]))
                {
                    selected.remove(index);
                }
                selected.insert(0, id);
            }
            selected.retain(|&id| self.displays.get(id).is_some());
        }
        let next = if !multi || selected.contains(&id) {
            let mut next = self
                .select_display_with_capture(
                    id,
                    video.outputs,
                    video.congestion,
                    Some((capture.frames, capture.stream)),
                )
                .await?;
            capture.first.dirty_rects = None;
            next.first = Some(VideoInput::Local(capture.first));
            Some(next)
        } else {
            None
        };
        video.stop_single(&mut self.resources);
        if multi {
            video.concurrent.retain(|active| active.id != old_id);
            video.concurrent.extend(next);
            self.subscribe_displays(&selected, video.concurrent, video.outputs, video.congestion)
                .await?;
            if selected.contains(&id) && !video.concurrent.iter().any(|active| active.id == id) {
                return Err(Error::VirtualDisplay(Status::CreationFailed));
            }
        } else {
            video.concurrent.clear();
            *video.capture = next;
        }
        if old_id != id && old_id != 0 {
            self.app_view_input.borrow_mut().remap_display(old_id, id);
            video.outputs.remove(&old_id);
            self.display_codecs.remove(&old_id);
        }
        Ok(display)
    }

    pub(super) fn end_match_window(&mut self, reason: Status) {
        if !self.cancel_match_operation(reason) {
            self.begin_match_restore(0, RestoreReply::End(reason));
        }
    }

    pub(super) fn cancel_match_operation(&self, reason: Status) -> bool {
        let Some(operation) = &self.match_window_operation else {
            return false;
        };
        operation.cancellation.send_if_modified(|cancelled| {
            if cancelled.is_some() {
                return false;
            }
            *cancelled = Some(reason);
            true
        });
        true
    }

    pub(super) fn restore_match_locally(&mut self) {
        if !self.cancel_match_operation(Status::Success) {
            self.begin_match_restore(0, RestoreReply::HostRestored { opening: false });
        }
    }

    pub(super) fn record_match_selection(&mut self, selected: &[u64]) {
        if let Some(state) = &mut self.matched_display
            && !selected.contains(&state.display.display_id)
        {
            state.restore_source = false;
        }
    }

    fn begin_match_restore(&mut self, request_id: u64, reply: RestoreReply) -> bool {
        let Some(mut state) = self.matched_display.take() else {
            return false;
        };
        let display_id = state.display.display_id;
        let started = Instant::now();
        // Start the physical capture while the virtual desktop is still being restored.
        let physical = (display_id != 0
            && (state.restore_source || !self.match_window_multi_display())
            && !self.session.is_closing()
            && self.session.end() == SessionEnd::Open
            && self.session.permissions().contains(&Permission::View))
        .then(|| self.displays.id(&state.owner.source))
        .flatten()
        .and_then(|id| {
            let info = self.displays.get(id)?;
            let (_, stream) = self.shared_capture(info, Default::default())?;
            Some((id, stream))
        });
        self.display_codecs.remove(&display_id);
        self.run_match_window_job(request_id, watch::channel(None).0, async move {
            let previous = std::mem::take(&mut state.previous);
            let status = tokio::task::spawn_blocking(move || state.restore())
                .await
                .unwrap_or(Status::MoveFailed);
            Ok(MatchWindowEffect::Restored {
                display_id,
                previous,
                physical,
                started,
                restored_at: Instant::now(),
                status,
                reply,
            })
        });
        self.match_window_operation
            .as_mut()
            .expect("restoring match")
            .restoring = true;
        true
    }

    async fn resume_after_match(
        &mut self,
        mut selected: Vec<u64>,
        fallback: bool,
        grants: &[Permission],
        video: &mut MatchWindowVideo<'_>,
    ) -> Result<()> {
        if let Err(error) = self.refresh_display_inventory().await {
            tracing::warn!(%error, "could not refresh the restored display layout");
        }
        if !grants.contains(&Permission::View) {
            return Ok(());
        }
        selected.retain(|&id| self.displays.get(id).is_some());
        if selected.is_empty() && fallback && self.app_views.is_empty() {
            let entries = self.displays.entries();
            if let Some((id, _)) = entries
                .iter()
                .find(|(_, display)| display.is_primary)
                .or(entries.first())
            {
                selected.push(*id);
            }
        }
        if self.multi_display() {
            video.stop_single(&mut self.resources);
            self.subscribe_displays(&selected, video.concurrent, video.outputs, video.congestion)
                .await?;
        } else if let Some(id) = selected.first().copied()
            && !video
                .capture
                .as_ref()
                .is_some_and(|capture| capture.id == id && !capture.ended)
        {
            match self
                .select_display(id, video.outputs, video.congestion)
                .await
            {
                Ok(capture) => {
                    video.stop_single(&mut self.resources);
                    *video.capture = Some(capture);
                }
                Err(error) => {
                    tracing::warn!(%error, "could not resume capture after restoring window match")
                }
            }
        }
        Ok(())
    }

    pub(super) async fn restore_match_window(&mut self) {
        self.cancel_match_operation(Status::NotFound);
        if self.match_window_operation.is_none() {
            self.begin_match_restore(0, RestoreReply::End(Status::Success));
        }
        while self.match_window_operation.is_some() {
            match Self::next_match_window(&mut self.match_window_operation)
                .await
                .2
            {
                Ok(MatchWindowEffect::Update(update, _)) => {
                    self.matched_display = Some(update.state);
                    self.begin_match_restore(0, RestoreReply::End(Status::Success));
                }
                Ok(MatchWindowEffect::Restored {
                    status,
                    started,
                    restored_at,
                    ..
                }) => {
                    self.match_window_restored();
                    tracing::info!(
                        ?status,
                        desktop_restored_ms =
                            restored_at.duration_since(started).as_millis() as u64,
                        "window match ended"
                    );
                }
                Ok(MatchWindowEffect::StartFailed(..) | MatchWindowEffect::Released(_, _, _)) => {}
                Err(_) => self.match_window_restored(),
            }
        }
    }

    fn match_window_restored(&self) {
        self.match_window_backend
            .as_ref()
            .expect("active match backend")
            .changed(None);
    }

    pub(super) fn drop_match_window(&mut self) {
        let pending = self.match_window_operation.take().is_some();
        if let Some(state) = self.matched_display.take() {
            state.restore();
        } else if !pending {
            return;
        }
        self.match_window_backend
            .as_ref()
            .expect("match backend")
            .changed(None);
    }

    async fn publish_match_window_result(
        &self,
        request_id: u64,
        status: Status,
        selection_changed: bool,
        grants: &[Permission],
        video: &MatchWindowVideo<'_>,
    ) -> Result<()> {
        if request_id != 0 {
            tracing::debug!(request_id, ?status, "window match request processed");
        }
        if selection_changed && super::has_display_access(grants) {
            self.session
                .control_sender()
                .send(message(Payload::DisplayList(
                    self.display_list(grants).await,
                )))
                .await?;
        }
        self.send_match_window_result(
            request_id,
            status,
            selection_changed.then(|| video.selection()),
            None,
        )
        .await
    }

    pub(super) async fn notify_match_taken_over(&self, participant: u64) -> Result<()> {
        if self.match_window_takeover_negotiated() && self.matched_display.is_none() {
            self.send_match_window_result(0, Status::TakenOver, None, Some(participant))
                .await?;
        }
        Ok(())
    }

    async fn notify_match_restored_locally(&self) -> Result<()> {
        // An unsolicited success without a subscription confirms a local restore.
        // The separate result still carries the current display selection.
        self.send_match_window_result(0, Status::Success, None, None)
            .await
    }

    async fn send_match_window_result(
        &self,
        request_id: u64,
        status: Status,
        selection: Option<Vec<u64>>,
        taken_over_by_participant_id: Option<u64>,
    ) -> Result<()> {
        self.session
            .control_sender()
            .send(message(Payload::MatchWindowResult(
                wire::MatchWindowResult {
                    request_id,
                    status: status as i32,
                    display: self.matched_display.as_ref().map(|state| state.display),
                    subscription: selection.map(|display_ids| wire::SubscribeDisplays {
                        display_ids,
                        ..Default::default()
                    }),
                    occupant_participant_id: (status == Status::Occupied)
                        .then(|| self.match_window_occupant())
                        .flatten(),
                    taken_over_by_participant_id,
                },
            )))
            .await
    }
}

pub(super) fn valid_size(size: &MatchWindowSize) -> bool {
    size.width >= 320
        && size.height >= 180
        && size.width.is_multiple_of(2)
        && size.height.is_multiple_of(2)
        && size.width <= size.max_width
        && size.height <= size.max_height
        && size.max_width <= 16383
        && size.max_height <= 16383
        && u64::from(size.max_width) * u64::from(size.max_height) <= 33_554_432
}
