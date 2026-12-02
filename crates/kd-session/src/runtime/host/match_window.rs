use std::rc::Rc;

use async_trait::async_trait;
use futures::future::LocalBoxFuture;
use kd_capture::DisplayInfo;
use kd_proto::v1::{
    self as wire, Feature, MatchWindowAction as Action, MatchWindowSize, Permission, Platform,
    VirtualDisplayStatus as Status, session_message::Payload,
};

use super::*;

type Outcome<T> = std::result::Result<T, Status>;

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
    /// Restores the desktop and releases the display. Drop must also restore on cancellation.
    fn restore(&mut self) -> Outcome<()>;
}

/// Platform operations and local panel updates for window matching.
#[async_trait(?Send)]
pub trait MatchWindowBackend {
    /// Current host settings, accessibility permission and ownership.
    fn availability(&self) -> Status;
    /// Creates the display and moves windows from the selected native display.
    async fn start(
        &self,
        source: &DisplayInfo,
        size: MatchWindowSize,
    ) -> Outcome<Box<dyn MatchWindowLease>>;
    /// Reports the active display to the host panel.
    fn changed(&self, display: Option<MatchedDisplay>);
}

pub(super) struct OwnedMatchWindow {
    pub(super) display: wire::MatchedDisplay,
    lease: Box<dyn MatchWindowLease>,
    previous: Vec<u64>,
}

impl OwnedMatchWindow {
    pub(super) fn display_info(&self) -> Outcome<DisplayInfo> {
        self.lease.display()
    }
}

pub(super) struct MatchWindowOperation {
    request_id: u64,
    cancelled: Option<Status>,
    job: LocalBoxFuture<'static, Result<MatchWindowEffect>>,
}

pub(super) enum MatchWindowEffect {
    Update(OwnedMatchWindow, Outcome<()>),
    StartFailed(Vec<u64>, Status),
    Restored {
        display_id: u64,
        previous: Vec<u64>,
        status: Status,
        reply: RestoreReply,
    },
}

pub(super) enum RestoreReply {
    End(Status),
    Failed(Status),
}

pub(super) struct MatchWindowVideo<'a> {
    pub capture: &'a mut Option<Capture>,
    pub concurrent: &'a mut Vec<Capture>,
    pub outputs: &'a mut HashMap<u64, VideoOutput>,
    pub congestion: &'a CongestionController,
}

impl MatchWindowVideo<'_> {
    fn selection(&self) -> Vec<u64> {
        self.capture
            .iter()
            .chain(self.concurrent.iter())
            .map(|capture| capture.id)
            .collect()
    }

    fn stop(&mut self, resources: &mut SessionResources) {
        self.capture.take();
        self.concurrent.clear();
        if let Err(error) = resources.capturer.stop() {
            tracing::warn!(%error, "could not stop capture for window matching");
        }
        if let Err(error) = resources.input.borrow_mut().release_all() {
            tracing::warn!(%error, "could not release input for window matching");
        }
    }
}

impl HostSession {
    /// Attaches this session's window matching backend.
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

    /// Availability included in the display list for the controller.
    pub(super) fn match_window_status(&self, grants: &[Permission]) -> Status {
        let status = self.match_window_availability(grants);
        if self.reported_match_window_status.replace(status) != status {
            tracing::info!(?status, "window match availability advertised");
        }
        status
    }

    pub(super) fn match_window_availability(&self, grants: &[Permission]) -> Status {
        if !self.match_window_negotiated() {
            return Status::Unspecified;
        }
        if !grants.contains(&Permission::View) || !grants.contains(&Permission::Input) {
            return Status::PermissionDenied;
        }
        self.match_window_backend
            .as_ref()
            .map_or(Status::Unsupported, |backend| backend.availability())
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
        grants: &[Permission],
        video: MatchWindowVideo<'_>,
    ) -> Result<()> {
        let request_id = request.request_id;
        if self.collaboration().peer().shared_action().is_err() {
            return self
                .publish_match_window_result(
                    request_id,
                    self.control_required_status(),
                    false,
                    grants,
                    &video,
                )
                .await;
        }
        let status = match request.action() {
            Action::End => {
                if self.begin_match_restore(request_id, RestoreReply::End(Status::Success)) {
                    return Ok(());
                } else {
                    Status::NotFound
                }
            }
            action => {
                let available = self.match_window_availability(grants);
                if available != Status::Success {
                    if self.begin_match_restore(request_id, RestoreReply::Failed(available)) {
                        return Ok(());
                    }
                    available
                } else if let Some(size) = request.size.filter(valid_size) {
                    match action {
                        Action::Start if self.matched_display.is_some() => Status::SessionLimit,
                        Action::Start => {
                            let previous = video.selection();
                            match previous
                                .first()
                                .and_then(|&id| self.displays.get(id))
                                .filter(|source| !source.is_virtual)
                                .cloned()
                            {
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
                                    self.start_match_window(request_id, source, size, previous);
                                    return Ok(());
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

    fn start_match_window(
        &mut self,
        request_id: u64,
        source: DisplayInfo,
        size: MatchWindowSize,
        previous: Vec<u64>,
    ) {
        let backend = self
            .match_window_backend
            .clone()
            .expect("available backend");
        self.run_match_window_job(request_id, async move {
            Ok(match backend.start(&source, size).await {
                Ok(lease) => MatchWindowEffect::Update(
                    OwnedMatchWindow {
                        display: wire::MatchedDisplay::default(),
                        lease,
                        previous,
                    },
                    Ok(()),
                ),
                Err(status) => MatchWindowEffect::StartFailed(previous, status),
            })
        });
    }

    fn resize_match_window(&mut self, request_id: u64, size: MatchWindowSize) {
        let mut state = self.matched_display.take().expect("active match");
        self.run_match_window_job(request_id, async move {
            tokio::task::spawn_blocking(move || {
                let status = state.lease.resize(size);
                MatchWindowEffect::Update(state, status)
            })
            .await
            .map_err(|_| Error::Unavailable)
        });
    }

    fn run_match_window_job(
        &mut self,
        request_id: u64,
        job: impl Future<Output = Result<MatchWindowEffect>> + 'static,
    ) {
        // Pointer coordinates can change before the new layout is published.
        if let Err(error) = self.resources.input.borrow_mut().release_all() {
            tracing::warn!(%error, "could not release input for window matching");
        }
        self.match_window_operation = Some(MatchWindowOperation {
            request_id,
            cancelled: None,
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
        (pending.request_id, pending.cancelled, effect)
    }

    pub(super) async fn finish_match_window(
        &mut self,
        request_id: u64,
        cancelled: Option<Status>,
        effect: Result<MatchWindowEffect>,
        grants: &[Permission],
        mut video: MatchWindowVideo<'_>,
    ) -> Result<()> {
        let status = match effect.inspect_err(|_| self.match_window_restored(Status::MoveFailed))? {
            MatchWindowEffect::Update(state, resized) => {
                let old_id = state.display.display_id;
                self.matched_display = Some(state);
                let available = cancelled.unwrap_or_else(|| {
                    if self.collaboration().peer().shared_action().is_err() {
                        self.control_required_status()
                    } else {
                        self.match_window_availability(grants)
                    }
                });
                if let Some(status) = resized
                    .err()
                    .or((available != Status::Success).then_some(available))
                {
                    self.begin_match_restore(request_id, RestoreReply::Failed(status));
                    return Ok(());
                }
                video.stop(&mut self.resources);
                match self.install_match_capture(&mut video).await {
                    Ok(matched) => {
                        self.matched_display.as_mut().expect("active match").display = matched;
                        self.match_window_backend
                            .as_ref()
                            .expect("active match backend")
                            .changed(Some(matched.into()));
                        if old_id != matched.display_id {
                            video.outputs.remove(&old_id);
                            self.display_codecs.remove(&old_id);
                        }
                        tracing::info!(
                            display_id = matched.display_id,
                            width = matched.width,
                            height = matched.height,
                            hi_dpi = matched.hi_dpi,
                            "window match capture ready"
                        );
                        Status::Success
                    }
                    Err(error) => {
                        tracing::warn!(%error, "could not start window match capture");
                        self.begin_match_restore(
                            request_id,
                            RestoreReply::Failed(Status::CreationFailed),
                        );
                        return Ok(());
                    }
                }
            }
            MatchWindowEffect::StartFailed(previous, status) => {
                self.resume_after_match(previous, grants, &mut video)
                    .await?;
                status
            }
            MatchWindowEffect::Restored {
                display_id,
                previous,
                status,
                reply,
            } => {
                self.match_window_restored(status);
                video.outputs.remove(&display_id);
                self.resume_after_match(previous, grants, &mut video)
                    .await?;
                match reply {
                    RestoreReply::Failed(reason) => reason,
                    RestoreReply::End(reason) if status == Status::Success => reason,
                    RestoreReply::End(_) => status,
                }
            }
        };
        if request_id != 0 && status == Status::Success {
            self.collaboration()
                .peer()
                .announce(wire::SharedAction::MatchWindow);
        }
        self.publish_match_window_result(request_id, status, true, grants, &video)
            .await
    }

    async fn install_match_capture(
        &mut self,
        video: &mut MatchWindowVideo<'_>,
    ) -> Result<wire::MatchedDisplay> {
        self.refresh_display_inventory()?;
        let native_id = self
            .matched_display
            .as_ref()
            .expect("active match")
            .display_info()
            .map_err(Error::VirtualDisplay)?
            .id;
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
        let active = self
            .select_display(display.display_id, video.outputs, video.congestion)
            .await?;
        *video.capture = Some(active);
        Ok(display)
    }

    pub(super) fn end_match_window(&mut self, reason: Status) {
        if let Some(operation) = &mut self.match_window_operation {
            operation.cancelled.get_or_insert(reason);
        } else {
            self.begin_match_restore(0, RestoreReply::End(reason));
        }
    }

    fn begin_match_restore(&mut self, request_id: u64, reply: RestoreReply) -> bool {
        let Some(mut state) = self.matched_display.take() else {
            return false;
        };
        let display_id = state.display.display_id;
        self.display_codecs.remove(&display_id);
        self.run_match_window_job(request_id, async move {
            let previous = state.previous;
            let status = match tokio::task::spawn_blocking(move || state.lease.restore()).await {
                Ok(Ok(())) => Status::Success,
                Ok(Err(status)) => status,
                Err(_) => Status::MoveFailed,
            };
            Ok(MatchWindowEffect::Restored {
                display_id,
                previous,
                status,
                reply,
            })
        });
        true
    }

    async fn resume_after_match(
        &mut self,
        previous: Vec<u64>,
        grants: &[Permission],
        video: &mut MatchWindowVideo<'_>,
    ) -> Result<()> {
        video.stop(&mut self.resources);
        if grants.contains(&Permission::View) {
            self.resume_before_match(previous, video).await?;
        } else if let Err(error) = self.refresh_display_inventory() {
            tracing::warn!(%error, "could not refresh the restored display layout");
        }
        Ok(())
    }

    async fn resume_before_match(
        &mut self,
        mut previous: Vec<u64>,
        video: &mut MatchWindowVideo<'_>,
    ) -> Result<()> {
        if let Err(error) = self.refresh_display_inventory() {
            tracing::warn!(%error, "could not refresh the restored display layout");
        }
        previous.retain(|&id| self.displays.get(id).is_some());
        if previous.is_empty() {
            let entries = self.displays.entries();
            if let Some((id, _)) = entries
                .iter()
                .find(|(_, display)| display.is_primary)
                .or(entries.first())
            {
                previous.push(*id);
            }
        }
        if self.multi_display() {
            self.subscribe_displays(
                &previous,
                video.concurrent,
                video.outputs,
                &video.congestion.sample(),
            )
            .await?;
        } else if let Some(id) = previous.first().copied() {
            match self
                .select_display(id, video.outputs, video.congestion)
                .await
            {
                Ok(capture) => *video.capture = Some(capture),
                Err(error) => {
                    tracing::warn!(%error, "could not resume capture after restoring window match")
                }
            }
        }
        Ok(())
    }

    pub(super) async fn restore_match_window(&mut self) {
        if self.match_window_operation.is_none() {
            self.begin_match_restore(0, RestoreReply::End(Status::Success));
        }
        while self.match_window_operation.is_some() {
            match Self::next_match_window(&mut self.match_window_operation)
                .await
                .2
            {
                Ok(MatchWindowEffect::Update(state, _)) => {
                    self.matched_display = Some(state);
                    self.begin_match_restore(0, RestoreReply::End(Status::Success));
                }
                Ok(MatchWindowEffect::Restored { status, .. }) => {
                    self.match_window_restored(status)
                }
                Ok(MatchWindowEffect::StartFailed(_, _)) => {}
                Err(_) => self.match_window_restored(Status::MoveFailed),
            }
        }
    }

    fn match_window_restored(&self, status: Status) {
        self.match_window_backend
            .as_ref()
            .expect("active match backend")
            .changed(None);
        tracing::info!(?status, "window match ended");
    }

    pub(super) fn drop_match_window(&mut self) {
        let pending = self.match_window_operation.take().is_some();
        if let Some(mut state) = self.matched_display.take() {
            let _ = state.lease.restore();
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
            tracing::info!(request_id, ?status, "window match request processed");
        }
        if selection_changed && super::has_display_access(grants) {
            self.session
                .control_sender()
                .send(message(Payload::DisplayList(self.display_list(grants))))
                .await?;
        }
        self.send_match_window_result(
            request_id,
            status,
            selection_changed.then(|| video.selection()),
        )
        .await
    }

    async fn send_match_window_result(
        &self,
        request_id: u64,
        status: Status,
        selection: Option<Vec<u64>>,
    ) -> Result<()> {
        self.session
            .control_sender()
            .send(message(Payload::MatchWindowResult(
                wire::MatchWindowResult {
                    request_id,
                    status: status as i32,
                    display: self.matched_display.as_ref().map(|state| state.display),
                    subscription: selection
                        .map(|display_ids| wire::SubscribeDisplays { display_ids }),
                },
            )))
            .await
    }
}

fn valid_size(size: &MatchWindowSize) -> bool {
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
