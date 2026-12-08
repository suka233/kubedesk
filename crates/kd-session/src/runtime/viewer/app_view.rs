use wire::{AppViewAction as Action, AppViewEndReason as Reason, AppViewStatus as Status};

use super::*;
use crate::runtime::AppViewDisplay;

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
        })
    }
}

/// Negotiated availability and the current session's remote application state.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct AppViewState {
    /// Whether the peers negotiated remote applications.
    pub supported: bool,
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
}

impl AppViewControl {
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
        self.open(Action::TakeOver, app_id, size).await
    }

    async fn open(
        &self,
        action: Action,
        app_id: u64,
        size: wire::MatchWindowSize,
    ) -> Result<AppViewDisplay> {
        self.request(action, app_id, Some(size))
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

    /// Opens a catalog application and subscribes to its display.
    pub async fn start_app_view(
        &self,
        app_id: u64,
        size: wire::MatchWindowSize,
    ) -> Result<AppViewDisplay> {
        self.app_view_control
            .open(Action::Start, app_id, size)
            .await
    }

    /// Resizes the application's display, which may receive a new session-local ID.
    pub async fn resize_app_view(&self, size: wire::MatchWindowSize) -> Result<AppViewDisplay> {
        self.app_view_control.open(Action::Resize, 0, size).await
    }

    /// Restores the application's windows and releases the display.
    pub async fn end_app_view(&self) -> Result<()> {
        self.app_view_control
            .request(Action::End, 0, None)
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
        self.app_view_control
            .send_request(wire::AppViewRequest {
                action: Action::SetKeyMapping as i32,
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
}

impl ViewerSession {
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
        let previous = self.app_view.borrow().display.clone();
        let display = result.display.clone().map(AppViewDisplay::from);
        let list = self.displays.borrow().clone();
        let present = |id| {
            list.as_ref()
                .is_some_and(|list| list.displays.iter().any(|item| item.id == id))
        };
        if let Some(display) = &display
            && !list.as_ref().is_some_and(|list| {
                list.displays.iter().any(|item| {
                    item.id == display.id
                        && item.kind() == wire::DisplayKind::AppView
                        && item.width == display.width
                        && item.height == display.height
                        && item.name == display.app_name
                })
            })
        {
            return Err(Error::Protocol("invalid app view display"));
        }
        if let Some(subscription) = &result.subscription {
            let ids = &subscription.display_ids;
            if !super::super::media::valid_display_subscription(ids)
                || !ids.iter().copied().all(present)
            {
                return Err(Error::Protocol("invalid app view subscription"));
            }
            let current = self.selected.borrow().clone().unwrap_or_default();
            let mut selected = ids.clone();
            if result.request_id == 0
                && display.is_none()
                && let Some(old) = &previous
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
            for display_id in selected {
                sender
                    .send(message(Payload::KeyframeRequest(wire::KeyframeRequest {
                        display_id,
                    })))
                    .await?;
            }
        }
        self.app_view.send_if_modified(|state| {
            let mut next = state.clone();
            next.display = display;
            next.key_mapping = result.key_mapping.map(Into::into);
            next.failure = (status != Status::Success).then_some(status);
            if next.display.is_some() {
                next.end_reason = Reason::Unspecified;
                next.taken_over_by_participant_id = None;
            } else if reason != Reason::Unspecified {
                next.end_reason = reason;
                next.taken_over_by_participant_id =
                    result.taken_over_by_participant_id.filter(|&id| id != 0);
            }
            if status == Status::Occupied
                && let Some(id) = result.occupant_participant_id.filter(|&id| id != 0)
            {
                next.availability = status;
                next.occupant_participant_id = Some(id);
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
        self.app_view.send_if_modified(|state| {
            if state.display.take().is_none() {
                return false;
            }
            state.end_reason = Reason::Disconnected;
            state.key_mapping = None;
            true
        });
    }
}
