use wire::{AppViewAction as Action, AppViewEndReason as Reason, AppViewStatus as Status};

use super::*;
use crate::runtime::AppViewDisplay;
use crate::runtime::host::{MAX_APP_WINDOW_CHOICES, unique_window_ids};

/// The remote application's shortcut setting for this controller.
#[derive(Clone, Copy, Debug, PartialEq, Eq, serde::Serialize)]
pub struct AppViewKeyMapping {
    /// Whether the controller and host platforms use this mapping.
    pub applies: bool,
    /// The setting for this run of the remote application.
    pub enabled: bool,
    /// The host's default for the selected application's bundle identifier.
    pub default: bool,
}

impl From<wire::AppViewKeyMapping> for AppViewKeyMapping {
    fn from(mapping: wire::AppViewKeyMapping) -> Self {
        Self {
            applies: mapping.applies,
            enabled: mapping.enabled,
            default: mapping.default,
        }
    }
}

/// Why the host is drawing attention to a remote application.
#[derive(Clone, Copy, Debug, PartialEq, Eq, serde::Serialize)]
#[serde(rename_all = "snake_case")]
pub enum AppViewNoticeKind {
    /// The topmost window did not belong to the captured application.
    InputBlocked,
    /// Another application came to the foreground.
    ForegroundChanged,
    /// A system dialog is visible on the host.
    SystemWindow,
}

/// A single host notification, with a sequence number scoped to the session.
#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize)]
pub struct AppViewNotice {
    /// Reason for the notification.
    pub kind: AppViewNoticeKind,
    /// Name of the remote application.
    pub app_name: String,
    /// Window owner or foreground application, when known.
    pub owner: String,
    /// Monotonically increasing notification ID.
    pub seq: u64,
    /// Session display ID of the relevant window, when known.
    pub display_id: Option<u64>,
    /// Application view that produced this notice.
    pub app_view_id: u64,
}

impl TryFrom<wire::AppViewNotice> for AppViewNotice {
    type Error = ();

    fn try_from(notice: wire::AppViewNotice) -> std::result::Result<Self, Self::Error> {
        let kind = match notice.kind() {
            wire::AppViewNoticeKind::InputBlocked => AppViewNoticeKind::InputBlocked,
            wire::AppViewNoticeKind::ForegroundChanged => AppViewNoticeKind::ForegroundChanged,
            wire::AppViewNoticeKind::SystemWindow => AppViewNoticeKind::SystemWindow,
            wire::AppViewNoticeKind::Unspecified => return Err(()),
        };
        Ok(Self {
            kind,
            app_name: notice.app_name,
            owner: notice.owner,
            seq: notice.seq,
            display_id: notice.display_id,
            app_view_id: notice.app_view_id,
        })
    }
}

/// State of one addressed application view, including its most recent end.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct AppViewInstanceState {
    /// Current stage and geometry while the view is open.
    pub display: Option<AppViewDisplay>,
    /// Last rejected request or failed restoration for this view.
    pub failure: Option<Status>,
    /// Why this view was released.
    pub end_reason: Reason,
    /// The participant who displaced this view, when applicable.
    pub taken_over_by_participant_id: Option<u64>,
    /// Shortcut mapping for this view.
    pub key_mapping: Option<AppViewKeyMapping>,
}

/// Negotiated availability and the current session's remote application state.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct AppViewState {
    /// Whether the peers negotiated remote applications.
    pub supported: bool,
    /// Whether this connection can start separate application window streams.
    pub windows_supported: bool,
    /// Whether the host supports choosing which windows go into a view.
    pub window_choice_supported: bool,
    /// Whether the host accepts a normal quit request for a seamless application.
    pub quit_application_supported: bool,
    /// Whether this connection can open several application views at once.
    pub multi_supported: bool,
    /// Active views and recent end states, keyed by stable view ID when negotiated.
    pub views: BTreeMap<u64, AppViewInstanceState>,
    /// Other windows for each active view, keyed by its app view ID.
    pub window_catalogs: BTreeMap<u64, wire::AppViewWindowCatalog>,
    /// The host's current eligibility to start the feature.
    pub availability: Status,
    /// Active application display owned by this session.
    pub display: Option<AppViewDisplay>,
    /// Last rejected request or failed restoration.
    pub failure: Option<Status>,
    /// The participant currently occupying the feature, when known.
    pub occupant_participant_id: Option<u64>,
    /// The participant who displaced this session's remote application.
    pub taken_over_by_participant_id: Option<u64>,
    /// Why the last active application display was released.
    pub end_reason: Reason,
    /// Shortcut mapping while this session owns a remote application.
    pub key_mapping: Option<AppViewKeyMapping>,
}

#[derive(Clone)]
pub(crate) struct AppViewControl {
    pub(super) commands: mpsc::WeakSender<Command>,
    pub(super) supported: bool,
    pub(super) window_choice_supported: bool,
    pub(super) windows: watch::Receiver<Option<wire::AppViewWindows>>,
    pub(super) all_windows: watch::Receiver<BTreeMap<u64, wire::AppViewWindows>>,
    pub(super) stats: watch::Receiver<SessionStats>,
}

impl AppViewControl {
    pub(crate) fn display_fps(&self) -> BTreeMap<u64, f64> {
        self.stats.borrow().display_fps.clone()
    }

    pub(crate) async fn set_window_subscription(
        &self,
        update: wire::AppViewWindowSubscription,
    ) -> Result<()> {
        let commands = self.commands.upgrade().ok_or(Error::Closed)?;
        let (reply, received) = oneshot::channel();
        commands
            .send(Command::AppWindowSubscription(update, reply))
            .await
            .map_err(|_| Error::Closed)?;
        received.await.map_err(|_| Error::Closed)?
    }

    pub(crate) async fn report_window_presence(
        &self,
        session: &SecureSession,
        window_id: u64,
        stream_id: u64,
        visible: bool,
        presence: wire::AppViewWindowPresence,
    ) -> Result<()> {
        let Some(ready) = session
            .ready()
            .filter(|ready| ready.negotiated.app_view_window_visibility)
        else {
            return Ok(());
        };
        if !self.all_windows.borrow().values().any(|snapshot| {
            snapshot.windows.iter().any(|window| {
                window.window_id == window_id
                    && window.parent_window_id.is_none()
                    && window.stream_id == Some(stream_id)
            })
        }) {
            return Ok(());
        }
        session
            .control_sender()
            .send(message(Payload::AppViewWindowVisibility(
                wire::AppViewWindowVisibility {
                    window_id,
                    stream_id,
                    visible,
                    presence: if ready.negotiated.app_view_window_presence {
                        presence as i32
                    } else {
                        0
                    },
                },
            )))
            .await
    }

    async fn request(
        &self,
        action: Action,
        app_id: u64,
        size: Option<wire::MatchWindowSize>,
    ) -> Result<wire::AppViewResult> {
        self.send_request(wire::AppViewRequest {
            action: action as i32,
            app_id,
            size,
            ..Default::default()
        })
        .await
    }

    async fn send_request(&self, request: wire::AppViewRequest) -> Result<wire::AppViewResult> {
        if !self.supported {
            if request.action() == Action::FocusDisplay {
                return Ok(wire::AppViewResult::default());
            }
            return Err(Error::AppView(Status::Unsupported));
        }
        let commands = self.commands.upgrade().ok_or(Error::Closed)?;
        let (reply, response) = oneshot::channel();
        commands
            .send(Command::AppView(request, reply))
            .await
            .map_err(|_| Error::Closed)?;
        response.await.map_err(|_| Error::Closed)?
    }

    pub(crate) async fn take_over(
        &self,
        app_id: u64,
        size: wire::MatchWindowSize,
    ) -> Result<AppViewDisplay> {
        self.open(Action::TakeOver, app_id, size, false, None, false)
            .await
    }

    pub(crate) async fn take_over_windows(
        &self,
        app_id: u64,
        size: wire::MatchWindowSize,
    ) -> Result<AppViewDisplay> {
        self.open(Action::TakeOver, app_id, size, true, None, false)
            .await
    }

    pub(crate) async fn open(
        &self,
        action: Action,
        app_id: u64,
        size: wire::MatchWindowSize,
        seamless: bool,
        window_selection: Option<wire::AppViewWindowSelection>,
        use_stage: bool,
    ) -> Result<AppViewDisplay> {
        if window_selection.is_some() && !self.window_choice_supported {
            return Err(Error::AppView(Status::Unsupported));
        }
        self.send_request(wire::AppViewRequest {
            action: action as i32,
            app_id,
            size: Some(size),
            seamless,
            window_selection,
            use_stage,
            ..Default::default()
        })
        .await?
        .display
        .map(Into::into)
        .ok_or(Error::Protocol("missing app view display"))
    }
}

impl ViewerHandle {
    /// Observes app view availability, geometry and end notifications.
    pub fn app_view_changes(&self) -> watch::Receiver<AppViewState> {
        self.app_view.clone()
    }

    /// Lists the host's applications and the IDs usable on this session.
    pub async fn list_app_view_apps(&self) -> Result<Vec<wire::WorkspaceApp>> {
        Ok(self
            .app_view_control
            .request(Action::List, 0, None)
            .await?
            .apps)
    }

    /// Lists the current top-level windows of a catalog application.
    pub async fn list_app_view_choices(&self, app_id: u64) -> Result<wire::AppViewWindowCatalog> {
        if !self.app_view_control.window_choice_supported {
            return Err(Error::AppView(Status::Unsupported));
        }
        self.app_view_control
            .request(Action::ListWindows, app_id, None)
            .await?
            .window_catalog
            .ok_or(Error::Protocol("missing app view window catalog"))
    }

    /// Opens an app with a window selection. With no explicit choice, the peer's default applies.
    pub async fn start_app_view_selected(
        &self,
        app_id: u64,
        size: wire::MatchWindowSize,
        seamless: bool,
        selection: Option<wire::AppViewWindowSelection>,
    ) -> Result<AppViewDisplay> {
        let seamless = seamless && self.app_view.borrow().windows_supported;
        self.app_view_control
            .open(Action::Start, app_id, size, seamless, selection, true)
            .await
    }

    /// Adds windows to an active app view.
    pub async fn open_app_view_windows(
        &self,
        app_view_id: u64,
        selection: wire::AppViewWindowSelection,
    ) -> Result<()> {
        if !self.app_view_control.window_choice_supported {
            return Err(Error::AppView(Status::Unsupported));
        }
        self.app_view_control
            .send_request(wire::AppViewRequest {
                action: Action::OpenWindows as i32,
                app_view_id,
                window_selection: Some(selection),
                ..Default::default()
            })
            .await?;
        Ok(())
    }

    /// Opens a catalog application and subscribes to its display.
    pub async fn start_app_view(
        &self,
        app_id: u64,
        size: wire::MatchWindowSize,
    ) -> Result<AppViewDisplay> {
        self.app_view_control
            .open(Action::Start, app_id, size, false, None, false)
            .await
    }

    /// Starts individual window streams whenever supported, otherwise opens the application display.
    pub async fn start_app_view_windows(
        &self,
        app_id: u64,
        size: wire::MatchWindowSize,
    ) -> Result<AppViewDisplay> {
        let seamless = self.app_view.borrow().windows_supported;
        self.app_view_control
            .open(Action::Start, app_id, size, seamless, None, false)
            .await
    }

    fn sole_app_view_id(&self) -> Result<u64> {
        let state = self.app_view.borrow();
        if !state.multi_supported {
            return Ok(0);
        }
        let mut views = state
            .views
            .iter()
            .filter(|(_, view)| view.display.is_some());
        let id = *views.next().ok_or(Error::AppView(Status::NotActive))?.0;
        if views.next().is_some() {
            return Err(Error::AppView(Status::InvalidRequest));
        }
        Ok(id)
    }

    /// Resizes the application's display, which may receive a new session-local ID.
    pub async fn resize_app_view(&self, size: wire::MatchWindowSize) -> Result<AppViewDisplay> {
        self.resize_app_view_for(self.sole_app_view_id()?, size)
            .await
    }

    /// Resizes the display of the addressed application view.
    pub async fn resize_app_view_for(
        &self,
        app_view_id: u64,
        size: wire::MatchWindowSize,
    ) -> Result<AppViewDisplay> {
        self.app_view_control
            .send_request(wire::AppViewRequest {
                app_view_id,
                action: Action::Resize as i32,
                size: Some(size),
                ..Default::default()
            })
            .await?
            .display
            .map(Into::into)
            .ok_or(Error::Protocol("missing app view display"))
    }

    /// Restores the application's windows and releases the display.
    pub async fn end_app_view(&self) -> Result<()> {
        self.end_app_view_for(self.sole_app_view_id()?).await
    }

    /// Restores one application view's windows and releases its display.
    pub async fn end_app_view_for(&self, app_view_id: u64) -> Result<()> {
        self.app_view_control
            .send_request(wire::AppViewRequest {
                app_view_id,
                action: Action::End as i32,
                ..Default::default()
            })
            .await
            .map(drop)
    }

    /// Reports which controller window has focus, including when all session windows lose focus.
    pub async fn focus_app_view_display(&self, display_id: Option<u64>) -> Result<()> {
        self.app_view_control
            .send_request(wire::AppViewRequest {
                action: Action::FocusDisplay as i32,
                display_id,
                ..Default::default()
            })
            .await
            .map(drop)
    }

    /// Overrides the current remote application's shortcut mapping for this session.
    pub async fn set_app_view_key_mapping(&self, enabled: bool) -> Result<AppViewKeyMapping> {
        self.set_app_view_key_mapping_for(self.sole_app_view_id()?, enabled)
            .await
    }

    /// Sets the mapping of the addressed application view.
    pub async fn set_app_view_key_mapping_for(
        &self,
        app_view_id: u64,
        enabled: bool,
    ) -> Result<AppViewKeyMapping> {
        self.app_view_control
            .send_request(wire::AppViewRequest {
                action: Action::SetKeyMapping as i32,
                app_view_id,
                key_mapping_enabled: Some(enabled),
                ..Default::default()
            })
            .await?
            .key_mapping
            .map(Into::into)
            .ok_or(Error::AppView(Status::Unsupported))
    }

    /// Takes the slot from the current owner if this viewer may change the shared desktop.
    pub async fn take_over_app_view(
        &self,
        app_id: u64,
        size: wire::MatchWindowSize,
    ) -> Result<AppViewDisplay> {
        self.app_view_control.take_over(app_id, size).await
    }

    /// Takes over the app view and requests individual window streams when supported.
    pub async fn take_over_app_view_windows(
        &self,
        app_id: u64,
        size: wire::MatchWindowSize,
    ) -> Result<AppViewDisplay> {
        let seamless = self.app_view.borrow().windows_supported;
        self.app_view_control
            .open(Action::TakeOver, app_id, size, seamless, None, false)
            .await
    }

    /// Watches replacement window inventories for the current seamless application.
    pub fn app_view_windows_changes(&self) -> watch::Receiver<Option<wire::AppViewWindows>> {
        self.app_view_control.windows.clone()
    }

    /// Watches the current window inventories, keyed by application view ID.
    pub fn app_view_window_lists(&self) -> watch::Receiver<BTreeMap<u64, wire::AppViewWindows>> {
        self.app_view_control.all_windows.clone()
    }

    /// Applies a window operation and returns the window's actual geometry when available.
    pub async fn operate_app_view_window(
        &self,
        operation: wire::AppViewWindowOperation,
    ) -> Result<Option<wire::AppViewWindow>> {
        self.operate_app_view_window_for(self.sole_app_view_id()?, operation)
            .await
    }

    /// Applies an operation to a window belonging to the addressed view.
    pub async fn operate_app_view_window_for(
        &self,
        app_view_id: u64,
        operation: wire::AppViewWindowOperation,
    ) -> Result<Option<wire::AppViewWindow>> {
        let state = self.app_view.borrow();
        let supported = if operation.action() == wire::AppViewWindowAction::QuitApplication {
            state.quit_application_supported
        } else {
            state.windows_supported
        };
        drop(state);
        if !supported {
            return Err(Error::AppView(Status::Unsupported));
        }
        Ok(self
            .app_view_control
            .send_request(wire::AppViewRequest {
                action: Action::Window as i32,
                app_view_id,
                window_operation: Some(operation),
                ..Default::default()
            })
            .await?
            .window
            .map(|window| *window))
    }

    /// Checks a physical press for native dragging without injecting mouse input.
    pub async fn probe_app_view_drag(&self, position: wire::MouseMove) -> Result<bool> {
        self.probe_app_view_window_drag(position, 0).await
    }

    /// Tests a resize or native drag using window-local pixels on a shared stream.
    pub async fn probe_app_view_window_drag(
        &self,
        position: wire::MouseMove,
        window_id: u64,
    ) -> Result<bool> {
        if !self.app_view.borrow().windows_supported {
            return Ok(false);
        }
        Ok(self
            .app_view_control
            .send_request(wire::AppViewRequest {
                action: Action::ProbeDrag as i32,
                pointer: Some(position),
                pointer_window_id: window_id,
                ..Default::default()
            })
            .await?
            .native_drag)
    }

    /// Sends a motion, button or wheel event with its window-local position on the Input channel.
    pub async fn send_app_view_pointer(&self, pointer: wire::AppViewPointer) -> Result<()> {
        let state = self.app_view.borrow();
        let active = if state.multi_supported {
            pointer.position.is_some_and(|position| {
                self.app_view_control
                    .all_windows
                    .borrow()
                    .values()
                    .any(|snapshot| {
                        snapshot
                            .windows
                            .iter()
                            .any(|window| window.stream_id == Some(position.display_id))
                    })
            })
        } else {
            state
                .display
                .as_ref()
                .is_some_and(|display| display.seamless)
        };
        drop(state);
        if !active {
            return Err(Error::AppView(Status::NotActive));
        }
        self.send_input(Payload::AppViewPointer(pointer)).await
    }

    /// Sends window-local input to a named top-level window on a shared stage.
    pub async fn send_app_stage_pointer(
        &self,
        window_id: u64,
        pointer: wire::AppViewPointer,
    ) -> Result<()> {
        if !pointer.position.is_some_and(|position| {
            self.app_view_control
                .all_windows
                .borrow()
                .values()
                .any(|snapshot| {
                    snapshot.windows.iter().any(|window| {
                        window.window_id == window_id
                            && window.parent_window_id.is_none()
                            && window.stage_crop.is_some()
                            && window.stream_id == Some(position.display_id)
                    })
                })
        }) {
            return Err(Error::AppView(Status::NotActive));
        }
        self.send_input(Payload::AppViewStagePointer(wire::AppViewStagePointer {
            window_id,
            pointer: Some(pointer),
        }))
        .await
    }

    /// Reports the controller window's visibility if both peers negotiated it.
    pub async fn report_app_view_window_visibility(
        &self,
        window_id: u64,
        stream_id: u64,
        visible: bool,
    ) -> Result<()> {
        let session = self.session.upgrade().ok_or(Error::Closed)?;
        self.app_view_control
            .report_window_presence(
                &session,
                window_id,
                stream_id,
                visible,
                wire::AppViewWindowPresence::Unspecified,
            )
            .await
    }
}

impl ViewerSession {
    pub(super) fn update_app_window_catalog(&self, id: u64, catalog: wire::AppViewWindowCatalog) {
        if self.app_view_display(id).is_none() {
            return;
        }
        self.app_view.send_if_modified(|state| {
            if state.window_catalogs.get(&id) == Some(&catalog) {
                return false;
            }
            state.window_catalogs.insert(id, catalog);
            true
        });
    }

    pub(super) async fn refresh_legacy_closed_windows(
        &self,
        closed: &mut BTreeMap<(u64, u64), Option<u64>>,
        hidden: &watch::Sender<HashSet<u64>>,
    ) -> Result<()> {
        if closed.is_empty() && hidden.borrow().is_empty() {
            return Ok(());
        }
        let mut streams = HashSet::new();
        let mut reports = Vec::new();
        {
            let snapshots = self.app_window_lists.borrow();
            let selected = self.selected.borrow();
            for (&(view, window), reported) in closed.iter_mut() {
                let stream = snapshots.get(&view).and_then(|snapshot| {
                    snapshot.windows.iter().find_map(|item| {
                        (item.window_id == window && item.parent_window_id.is_none())
                            .then_some(item.stream_id)
                            .flatten()
                    })
                });
                streams.extend(stream);
                let active =
                    stream.filter(|id| selected.as_ref().is_some_and(|ids| ids.contains(id)));
                if *reported != active {
                    *reported = active;
                    if let Some(stream) = active {
                        reports.push((window, stream));
                    }
                }
            }
        }
        hidden.send_if_modified(|previous| {
            if *previous == streams {
                return false;
            }
            *previous = streams;
            true
        });
        for (window, stream) in reports {
            self.app_view_control
                .report_window_presence(
                    &self.session,
                    window,
                    stream,
                    false,
                    wire::AppViewWindowPresence::Hidden,
                )
                .await?;
        }
        Ok(())
    }

    pub(super) fn update_app_view_availability(&self, list: &wire::DisplayList) {
        self.app_view.send_if_modified(|state| {
            let status = list.app_view_status();
            let occupant = list
                .app_view_occupant_participant_id
                .filter(|&id| id != 0 && status == Status::Occupied);
            if state.availability == status && state.occupant_participant_id == occupant {
                return false;
            }
            state.availability = status;
            state.occupant_participant_id = occupant;
            true
        });
    }

    pub(super) fn app_view_display(&self, id: u64) -> Option<AppViewDisplay> {
        let state = self.app_view.borrow();
        if state.multi_supported {
            state.views.get(&id)?.display.clone()
        } else {
            state.display.clone()
        }
    }

    pub(super) fn app_view_caret_is_current(&self, caret: &wire::AppViewCaret) -> bool {
        let Some(display) = self.app_view_display(caret.app_view_id) else {
            return false;
        };
        if display.app_view_id != caret.app_view_id {
            return false;
        }
        let Some(rect) = &caret.rect else {
            return true;
        };
        caret.window_id != 0
            && [rect.x, rect.y, rect.width, rect.height]
                .into_iter()
                .all(f64::is_finite)
            && rect.width >= 0.0
            && rect.height > 0.0
            && if display.seamless {
                self.app_window_lists
                    .borrow()
                    .get(&display.app_view_id)
                    .is_some_and(|snapshot| {
                        snapshot.windows.iter().any(|window| {
                            window.window_id == caret.window_id
                                && window.stream_id == Some(caret.display_id)
                        })
                    })
            } else {
                display.id == caret.display_id
            }
    }

    #[cfg(feature = "files")]
    pub(super) fn app_file_display_is_current(&self, display_id: u64) -> bool {
        let state = self.app_view.borrow();
        state
            .display
            .iter()
            .chain(
                state
                    .views
                    .values()
                    .filter_map(|view| view.display.as_ref()),
            )
            .any(|display| !display.seamless && display.id == display_id)
            || self.app_window_lists.borrow().values().any(|snapshot| {
                snapshot
                    .windows
                    .iter()
                    .any(|window| window.stream_id == Some(display_id))
            })
    }

    fn remove_app_windows(&self, id: u64) {
        let removed = self
            .app_window_lists
            .send_if_modified(|all| all.remove(&id).is_some());
        if removed {
            self.app_windows
                .send_replace(self.app_window_lists.borrow().values().next().cloned());
        }
    }

    pub(super) async fn update_app_view(
        &self,
        result: &wire::AppViewResult,
        sender: &MessageSender,
    ) -> Result<()> {
        let status = Status::try_from(result.status)
            .map_err(|_| Error::Protocol("invalid app view status"))?;
        let reason = Reason::try_from(result.end_reason)
            .map_err(|_| Error::Protocol("invalid app view end reason"))?;
        if status == Status::Unspecified {
            return Err(Error::Protocol("missing app view status"));
        }
        let multi = self.app_view.borrow().multi_supported;
        let previous = self.app_view_display(result.app_view_id);
        let display = result.display.clone().map(AppViewDisplay::from);
        let list = self.displays.borrow().clone();
        let present = |id| {
            list.as_ref()
                .is_some_and(|list| list.displays.iter().any(|item| item.id == id))
        };
        if let Some(display) = &display
            && ((multi && (result.app_view_id == 0 || display.app_view_id != result.app_view_id))
                || (!multi && display.app_view_id != 0)
                || !list.as_ref().is_some_and(|list| {
                    list.displays.iter().any(|item| {
                        item.id == display.id
                            && item.kind() == wire::DisplayKind::AppView
                            && (display.seamless && self.app_view.borrow().windows_supported
                                || !display.seamless
                                    && item.width == display.width
                                    && item.height == display.height)
                            && item.name == display.app_name
                    })
                }))
        {
            return Err(Error::Protocol("invalid app view display"));
        }
        if let Some(subscription) = &result.subscription {
            let ids = &subscription.display_ids;
            if !super::super::media::valid_display_subscription(ids, |id| {
                is_window_display(list.as_ref(), id)
            }) || !ids.iter().copied().all(present)
            {
                return Err(Error::Protocol("invalid app view subscription"));
            }
            let current = self.selected.borrow().clone().unwrap_or_default();
            let mut selected = ids.clone();
            if !multi
                && result.request_id == 0
                && display.is_none()
                && let Some(old) = &previous
                && !old.seamless
                && !current.contains(&old.id)
                && self.grants.borrow().contains(&Permission::View)
            {
                // A local display selection can cross the host's unsolicited end.
                selected = current.iter().copied().filter(|id| present(*id)).collect();
            }
            if selected.first() != current.first() {
                self.frames.send_replace(None);
            }
            self.set_selected(selected.clone());
            if selected != *ids {
                if self
                    .session
                    .ready()
                    .expect("authenticated")
                    .negotiated
                    .features
                    .contains(&wire::Feature::MultiDisplay)
                {
                    sender
                        .send(message(Payload::SubscribeDisplays(
                            wire::SubscribeDisplays {
                                display_ids: selected.clone(),
                                ..Default::default()
                            },
                        )))
                        .await?;
                } else if let Some(&display_id) = selected.first() {
                    sender
                        .send(message(Payload::SelectDisplay(wire::SelectDisplay {
                            display_id,
                        })))
                        .await?;
                }
            }
            for display_id in selected.into_iter().filter(|id| {
                (!current.contains(id) || display.as_ref().is_some_and(|app| app.id == *id))
                    && !(self
                        .session
                        .ready()
                        .is_some_and(|ready| ready.negotiated.app_view_stage)
                        && display.as_ref().is_some_and(|app| app.seamless)
                        && is_window_display(list.as_ref(), *id))
            }) {
                sender
                    .send(message(Payload::KeyframeRequest(wire::KeyframeRequest {
                        display_id,
                    })))
                    .await?;
            }
        }
        if display.as_ref().is_none_or(|display| !display.seamless)
            && (!multi || result.app_view_id != 0)
        {
            self.remove_app_windows(result.app_view_id);
        }
        self.app_view.send_if_modified(|state| {
            let mut next = state.clone();
            let failure = (status != Status::Success).then_some(status);
            let taken_over_by = result.taken_over_by_participant_id.filter(|&id| id != 0);
            let mapping = result.key_mapping.map(Into::into);
            if multi {
                if result.app_view_id != 0 && (display.is_some() || reason != Reason::Unspecified) {
                    let instance = AppViewInstanceState {
                        display,
                        failure,
                        end_reason: reason,
                        key_mapping: mapping,
                        taken_over_by_participant_id: taken_over_by,
                    };
                    next.views.insert(result.app_view_id, instance.clone());
                    // Keep end states across coalesced watch updates, with bounded history.
                    if next.views.len() > 16
                        && let Some((&id, _)) =
                            next.views.iter().find(|(_, item)| item.display.is_none())
                    {
                        next.views.remove(&id);
                    }
                    let primary = next
                        .views
                        .values()
                        .find(|item| item.display.is_some())
                        .unwrap_or(&instance);
                    next.display = primary.display.clone();
                    next.failure = primary.failure;
                    next.key_mapping = primary.key_mapping;
                    next.end_reason = primary.end_reason;
                    next.taken_over_by_participant_id = primary.taken_over_by_participant_id;
                } else if failure.is_some() {
                    next.failure = failure;
                }
            } else {
                next.display = display;
                next.key_mapping = mapping;
                next.failure = failure;
                if next.display.is_some() {
                    next.end_reason = Reason::Unspecified;
                    next.taken_over_by_participant_id = None;
                } else if reason != Reason::Unspecified {
                    next.end_reason = reason;
                    next.taken_over_by_participant_id = taken_over_by;
                }
            }
            if status == Status::Occupied
                && let Some(id) = result.occupant_participant_id.filter(|&id| id != 0)
            {
                next.availability = status;
                next.occupant_participant_id = Some(id);
            }
            if reason != Reason::Unspecified {
                next.window_catalogs.remove(&result.app_view_id);
            }
            if *state == next {
                return false;
            }
            *state = next;
            true
        });
        Ok(())
    }

    pub(super) fn disconnect_app_view(&self) {
        self.app_window_lists.send_if_modified(|all| {
            let changed = !all.is_empty();
            all.clear();
            changed
        });
        self.app_windows
            .send_if_modified(|windows| windows.take().is_some());
        self.app_view.send_if_modified(|state| {
            state.window_catalogs.clear();
            if state.display.take().is_none() {
                return false;
            }
            state.end_reason = Reason::Disconnected;
            state.key_mapping = None;
            for view in state.views.values_mut() {
                if view.display.take().is_some() {
                    view.end_reason = Reason::Disconnected;
                    view.key_mapping = None;
                }
            }
            true
        });
    }

    /// Applies a window snapshot. Returns a corrected subscription to send, if any,
    /// and the window streams it newly selected.
    pub(super) fn update_app_windows(
        &self,
        mut snapshot: wire::AppViewWindows,
        stage_supported: bool,
    ) -> Result<(Option<Vec<u64>>, Vec<u64>)> {
        if !self
            .app_view_display(snapshot.app_view_id)
            .is_some_and(|display| display.seamless && display.id == snapshot.display_id)
        {
            return Err(Error::Protocol("invalid app view window snapshot display"));
        }
        let inventory = self.displays.borrow();
        let list = inventory
            .as_ref()
            .ok_or(Error::Protocol("missing app view inventory"))?;
        if snapshot.windows.len() > 256 {
            return Err(Error::Protocol("too many application windows"));
        }
        let stage = stage_id(&snapshot);
        if stage.is_some() && !stage_supported {
            return Err(Error::Protocol("unexpected shared app view stream"));
        }
        for (index, window) in snapshot.windows.iter().enumerate() {
            let parent = window.parent_window_id.and_then(|id| {
                snapshot.windows.iter().find(|candidate| {
                    candidate.window_id == id && candidate.parent_window_id.is_none()
                })
            });
            let child = matches!(
                window.kind(),
                wire::AppViewWindowKind::Popup | wire::AppViewWindowKind::Sheet
            );
            if window.window_id == 0
                || window.kind() == wire::AppViewWindowKind::Unspecified
                || window.title.len() > 1024
                || window.width_px == 0
                || window.height_px == 0
                || !window.width_points.is_finite()
                || window.width_points <= 0.0
                || !window.height_points.is_finite()
                || window.height_points <= 0.0
                || !window.x_points.is_finite()
                || !window.y_points.is_finite()
                || !window.corner_radius_points.is_finite()
                || window.corner_radius_points < 0.0
                || snapshot.windows[..index]
                    .iter()
                    .any(|previous| previous.window_id == window.window_id)
                || child != window.parent_window_id.is_some()
                || child
                    && parent.is_none_or(|parent| {
                        parent.stream_id != window.stream_id
                            || parent.stage_crop.is_some() != window.stage_crop.is_some()
                    })
                || window.stage_crop.as_ref().is_some_and(|crop| {
                    stage != window.stream_id.map(|id| (id, crop.layout_generation))
                        || crop.layout_generation == 0
                        || crop.width == 0
                        || crop.height == 0
                        || !list.displays.iter().any(|display| {
                            Some(display.id) == window.stream_id
                                && display.kind() == wire::DisplayKind::AppViewWindow
                                && display.width <= 4096
                                && display.height <= 2304
                                && crop
                                    .x
                                    .checked_add(crop.width)
                                    .is_some_and(|right| right <= display.width)
                                && crop
                                    .y
                                    .checked_add(crop.height)
                                    .is_some_and(|bottom| bottom <= display.height)
                        })
                })
                || window.stage_crop.is_none()
                    && stage.is_some_and(|(id, _)| window.stream_id == Some(id))
                || !child
                    && window.stage_crop.is_none()
                    && window.stream_id.is_some_and(|id| {
                        !list.displays.iter().any(|display| {
                            display.id == id
                                && display.kind() == wire::DisplayKind::AppViewWindow
                                && (display.width, display.height)
                                    == (window.capture_width_px, window.capture_height_px)
                        }) || snapshot.windows[..index].iter().any(|previous| {
                            previous.parent_window_id.is_none() && previous.stream_id == Some(id)
                        })
                    })
            {
                return Err(Error::Protocol("invalid app view window metadata"));
            }
        }
        let mut replacement = None;
        let mut added_window_streams = Vec::new();
        if let Some(subscription) = snapshot.subscription.take() {
            let mut ids = subscription.display_ids;
            if !super::super::media::valid_display_subscription(&ids, |id| {
                is_window_display(Some(list), id)
            }) || !ids
                .iter()
                .all(|id| list.displays.iter().any(|display| display.id == *id))
            {
                return Err(Error::Protocol("invalid app view window subscription"));
            }
            let len = ids.len();
            let selected = self.selected.borrow();
            ids.retain(|&id| {
                is_app_view_subscription(Some(list), id)
                    || selected
                        .as_ref()
                        .is_some_and(|current| current.contains(&id))
            });
            added_window_streams.extend(ids.iter().copied().filter(|&id| {
                is_window_display(Some(list), id)
                    && stage.is_none_or(|(stage_id, _)| id != stage_id)
                    && selected
                        .as_ref()
                        .is_none_or(|current| !current.contains(&id))
            }));
            let primary_changed = selected.as_ref().and_then(|ids| ids.first()) != ids.first();
            drop(selected);
            if ids.len() != len {
                replacement = Some(ids.clone());
            }
            if primary_changed {
                self.frames.send_replace(None);
            }
            self.set_selected(ids);
        }
        if stage_supported {
            let previous = self.app_window_lists.borrow();
            let before = previous.get(&snapshot.app_view_id);
            let selected = self.selected.borrow();
            for id in snapshot
                .windows
                .iter()
                .filter(|window| window.parent_window_id.is_none() && window.stage_crop.is_none())
                .filter_map(|window| window.stream_id)
            {
                if selected.as_ref().is_some_and(|ids| ids.contains(&id))
                    && before.is_none_or(|list| {
                        !list
                            .windows
                            .iter()
                            .any(|window| window.stream_id == Some(id))
                    })
                    && !added_window_streams.contains(&id)
                {
                    added_window_streams.push(id);
                }
            }
        }
        self.app_window_lists.send_modify(|all| {
            if snapshot.icon_png.is_empty()
                && let Some(previous) = all.get(&snapshot.app_view_id)
            {
                snapshot.icon_png.clone_from(&previous.icon_png);
            }
            all.insert(snapshot.app_view_id, snapshot);
        });
        let primary = self.app_window_lists.borrow().values().next().cloned();
        self.app_windows.send_if_modified(|current| {
            if *current == primary {
                return false;
            }
            *current = primary;
            true
        });
        Ok((replacement, added_window_streams))
    }
}

fn stage_id(snapshot: &wire::AppViewWindows) -> Option<(u64, u64)> {
    snapshot.windows.iter().find_map(|window| {
        Some((
            window.stream_id?,
            window.stage_crop.as_ref()?.layout_generation,
        ))
    })
}

/// Window crops associated with one presentation of a shared application stream.
pub struct AppViewStageLayout {
    /// Code carried by matching video frames.
    pub generation: u64,
    /// Stage-local physical crop rectangles, keyed by native window ID.
    pub crops: BTreeMap<u64, wire::AppViewStageRect>,
}

#[derive(Default)]
pub(super) struct StageFrames {
    layouts: BTreeMap<u64, Arc<AppViewStageLayout>>,
    pending: BTreeMap<u64, Arc<PresentationFrame>>,
}

impl StageFrames {
    pub(super) fn retain(&mut self, present: impl Fn(u64) -> bool) {
        self.layouts.retain(|&id, _| present(id));
        self.pending.retain(|&id, _| present(id));
    }

    pub(super) fn update<'a>(
        &mut self,
        snapshots: impl Iterator<Item = &'a wire::AppViewWindows>,
    ) -> (Option<u64>, Option<Arc<PresentationFrame>>) {
        let mut new = None;
        for snapshot in snapshots {
            let Some((id, generation)) = stage_id(snapshot) else {
                continue;
            };
            if self
                .layouts
                .get(&id)
                .is_some_and(|layout| layout.generation >= generation)
            {
                continue;
            }
            let crops = snapshot
                .windows
                .iter()
                .filter_map(|window| Some((window.window_id, window.stage_crop?)))
                .collect();
            self.layouts
                .insert(id, Arc::new(AppViewStageLayout { generation, crops }));
            new = Some(id);
        }
        let pending = new
            .and_then(|id| self.pending.remove(&id))
            .and_then(|frame| self.admit(frame));
        (new, pending)
    }

    pub(super) fn admit(
        &mut self,
        frame: Arc<PresentationFrame>,
    ) -> Option<Arc<PresentationFrame>> {
        let id = frame.display_id;
        let layout = self.layouts.get(&id);
        if frame.layout_generation == 0 {
            return layout.is_none().then_some(frame);
        }
        if let Some(layout) = layout
            && frame.layout_generation <= layout.generation
        {
            if frame.layout_generation < layout.generation
                || !layout.crops.values().all(|rect| {
                    rect.x
                        .checked_add(rect.width)
                        .is_some_and(|right| right <= frame.width)
                        && rect
                            .y
                            .checked_add(rect.height)
                            .is_some_and(|bottom| bottom <= frame.height)
                })
            {
                return None;
            }
            let _ = frame.stage_layout.set(layout.clone());
            return Some(frame);
        }
        // Control and video arrive independently. Keep one future frame and leave
        // the last matching frame available to every window until control catches up.
        self.pending.insert(id, frame);
        None
    }
}

pub(super) fn validate_app_window_catalog(catalog: &mut wire::AppViewWindowCatalog) -> Result<()> {
    if catalog.windows.len() > MAX_APP_WINDOW_CHOICES
        || !unique_window_ids(catalog.windows.iter().map(|window| window.window_id))
        || catalog
            .windows
            .iter()
            .filter(|window| window.frontmost)
            .count()
            > 1
        || catalog
            .windows
            .iter()
            .any(|window| window.title.len() > 1024)
    {
        return Err(Error::Protocol("invalid app view window catalog"));
    }
    for window in &mut catalog.windows {
        let png = &window.thumbnail_png;
        if !png.is_empty()
            && (png.len() > 240 * 240 * 4 + 4096
                || !png.starts_with(b"\x89PNG\r\n\x1a\n\x00\x00\x00\x0dIHDR")
                || !png.get(16..24).is_some_and(|size| {
                    size.chunks_exact(4).all(|axis| {
                        (1..=240)
                            .contains(&u32::from_be_bytes([axis[0], axis[1], axis[2], axis[3]]))
                    })
                }))
        {
            window.thumbnail_png.clear();
        }
    }
    Ok(())
}

fn is_app_view_subscription(list: Option<&wire::DisplayList>, id: u64) -> bool {
    list.is_some_and(|list| {
        list.displays.iter().any(|display| {
            display.id == id
                && matches!(
                    display.kind(),
                    wire::DisplayKind::AppView
                        | wire::DisplayKind::AppViewWindow
                        | wire::DisplayKind::WindowMatch
                )
        })
    })
}
