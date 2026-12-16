use async_trait::async_trait;
use kd_capture::VirtualDisplayKind;
use kd_proto::v1::{self as wire, Feature, Permission, Platform, VirtualDisplayStatus as Status};
use wire::session_message::Payload;

use super::{Capture, DisplayMap, HashMap, HostSession, VideoOutput, message};
use crate::Result;

/// The current remote virtual display shown on the local host panel.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[cfg_attr(feature = "screen", derive(serde::Deserialize, serde::Serialize))]
pub struct RemoteVirtualDisplay {
    /// Display ID in the owning connection's inventory.
    pub id: u64,
    /// Width in physical pixels.
    pub width: u32,
    /// Height in physical pixels.
    pub height: u32,
}

/// Keeps a virtual display alive and destroys it when dropped.
#[async_trait(?Send)]
pub trait VirtualDisplayLease {
    /// Identifier in the capturer's native display inventory.
    fn native_id(&self) -> &str;
    /// Releases the display before refreshing the inventory.
    async fn release(self: Box<Self>) {}
}

/// Platform creation and local settings for remote virtual displays.
#[async_trait(?Send)]
pub trait VirtualDisplayBackend {
    /// The effective host setting and runtime support.
    fn availability(&self) -> Status;
    /// Creates an extended display, with the host-wide limit enforced by the backend.
    async fn create(
        &self,
        width: u32,
        height: u32,
    ) -> std::result::Result<Box<dyn VirtualDisplayLease>, Status>;
    /// Publishes the active display, or its removal, to the local host panel.
    fn changed(&self, display: Option<RemoteVirtualDisplay>);
}

pub(super) struct OwnedVirtualDisplay {
    pub id: u64,
    lease: Box<dyn VirtualDisplayLease>,
}

impl HostSession {
    /// Attaches the backend and local panel notification for this session.
    pub fn with_virtual_displays(mut self, backend: Box<dyn VirtualDisplayBackend>) -> Self {
        self.virtual_display_backend = Some(backend);
        self
    }

    pub(super) fn virtual_display_negotiated(&self) -> bool {
        let ready = self.session.ready().expect("authenticated");
        ready.negotiated.features.contains(&Feature::VirtualDisplay)
            && matches!(
                ready.peer_platform,
                Platform::Windows | Platform::Macos | Platform::Linux
            )
    }

    pub(super) fn control_required_status(&self) -> Status {
        let ready = self.session.ready().expect("authenticated constructor");
        if crate::runtime::collaboration::negotiated(&ready.negotiated) {
            Status::ControlRequired
        } else {
            Status::PermissionDenied
        }
    }

    pub(super) fn virtual_display_status(&self, grants: &[Permission]) -> Status {
        if !self.virtual_display_negotiated() {
            return Status::Unspecified;
        }
        if !grants.contains(&Permission::Input) || !grants.contains(&Permission::View) {
            return Status::PermissionDenied;
        }
        self.virtual_display_backend
            .as_ref()
            .map_or(Status::Unsupported, |backend| backend.availability())
    }

    pub(super) async fn display_list(&self, grants: &[Permission]) -> wire::DisplayList {
        let mut list = self.displays.display_list();
        let status = match self.virtual_display_status(grants) {
            Status::Success if self.remote_display.is_some() => Status::SessionLimit,
            status => status,
        };
        list.virtual_display_status = status as i32;
        let match_window = self.report_match_window_status(grants).await;
        list.match_window_status = match_window.status as i32;
        list.match_window_occupant_participant_id = match_window.occupant;
        let app_view = self.app_view_availability(grants).await;
        self.reported_app_view_status.set(app_view);
        list.app_view_status = app_view.status as i32;
        list.app_view_occupant_participant_id = app_view.occupant;
        if !grants.contains(&Permission::View) {
            list.displays.retain(|display| {
                !matches!(
                    display.kind(),
                    wire::DisplayKind::AppView | wire::DisplayKind::AppViewWindow
                )
            });
        }
        list
    }

    pub(super) async fn refresh_display_inventory(&mut self) -> Result<bool> {
        self.refresh_display_inventory_with_remote(None).await
    }

    async fn refresh_display_inventory_with_remote(
        &mut self,
        new_remote: Option<&str>,
    ) -> Result<bool> {
        let mut next = self.displays.clone();
        let (mut displays, virtual_kinds) =
            crate::runtime::media::read_capture_inventory(&*self.resources.capturer).await?;
        let app_view_ids: Vec<_> = self
            .published_app_views()
            .into_iter()
            .map(|app| {
                let info = app.info(&*self.resources.capturer).unwrap_or_else(|error| {
                    tracing::debug!(%error, "app view display geometry unavailable");
                    app.snapshot.clone()
                });
                displays.retain(|display| display.id != info.id);
                let id = info.id.clone();
                displays.push(info);
                id
            })
            .collect();
        let matched_id = if let Some(active) = &self.matched_display {
            let matched = active
                .display_info()
                .map_err(crate::Error::VirtualDisplay)?;
            let id = matched.id.clone();
            if let Some(display) = displays.iter_mut().find(|display| display.id == matched.id) {
                *display = matched;
            } else {
                displays.push(matched);
            }
            Some(id)
        } else {
            None
        };
        let remote_id = new_remote.or_else(|| {
            self.remote_display
                .as_ref()
                .map(|display| display.lease.native_id())
        });
        let windows = self.app_window_displays();
        let window_ids: Vec<_> = windows.iter().map(|window| window.id.clone()).collect();
        displays.extend(windows);
        let changed = next.update(displays)?;
        let kinds_changed = next.classify_virtual_displays(|id| {
            if app_view_ids.iter().any(|app| app == id) {
                Some(VirtualDisplayKind::AppView)
            } else if window_ids.iter().any(|window| window == id) {
                Some(VirtualDisplayKind::AppViewWindow)
            } else if matched_id.as_deref() == Some(id) {
                Some(VirtualDisplayKind::WindowMatch)
            } else if remote_id == Some(id) {
                Some(VirtualDisplayKind::Remote)
            } else {
                virtual_kinds.get(id).copied()
            }
        });
        if !changed && !kinds_changed {
            return Ok(false);
        }
        let multi_app = self.app_view_multi();
        let desktop_display = |map: &DisplayMap, id| {
            !map.is_app_view_window(id) && (!multi_app || !map.is_app_view(id))
        };
        let desktop_changed = !next
            .entries()
            .iter()
            .filter(|(id, _)| desktop_display(&next, *id))
            .eq(self
                .displays
                .entries()
                .iter()
                .filter(|(id, _)| desktop_display(&self.displays, *id)));
        if desktop_changed {
            self.release_input()?;
            *self.resources.input.borrow_mut() =
                (self.resources.rebuild_input)(next.input_geometries())?;
            if let Some(features) = &self.features {
                features.annotation_displays(&next);
            }
        }
        self.displays = next;
        if changed {
            self.refresh_collaboration_displays();
        }
        Ok(true)
    }

    pub(super) async fn add_virtual_display(
        &mut self,
        request: wire::AddVirtualDisplay,
        grants: &[Permission],
    ) -> Result<()> {
        let added = self
            .create_virtual_display(request.width, request.height, grants)
            .await;
        if added.is_ok() {
            self.collaboration()
                .peer()
                .announce(wire::SharedAction::VirtualDisplay);
            self.session
                .control_sender()
                .send(message(Payload::DisplayList(
                    self.display_list(grants).await,
                )))
                .await?;
        }
        self.send_virtual_display_result(request.request_id, added)
            .await
    }

    async fn create_virtual_display(
        &mut self,
        width: u32,
        height: u32,
        grants: &[Permission],
    ) -> std::result::Result<u64, Status> {
        if self.collaboration().peer().shared_action().is_err() {
            return Err(self.control_required_status());
        }
        let status = self.virtual_display_status(grants);
        if status != Status::Success {
            return Err(status);
        }
        if self.remote_display.is_some() {
            return Err(Status::SessionLimit);
        }
        if width == 0
            || height == 0
            || width > 16383
            || height > 16383
            || u64::from(width) * u64::from(height) > 33_554_432
        {
            return Err(Status::InvalidSize);
        }
        let backend = self
            .virtual_display_backend
            .as_ref()
            .expect("available backend");
        let lease = backend.create(width, height).await?;
        if self.collaboration().peer().shared_action().is_err() {
            return Err(self.control_required_status());
        }
        let status = backend.availability();
        if status != Status::Success {
            return Err(status);
        }
        if let Err(error) = self
            .refresh_display_inventory_with_remote(Some(lease.native_id()))
            .await
        {
            tracing::warn!(%error, "could not refresh displays after virtual display creation");
            return Err(Status::CreationFailed);
        }
        let Some((id, info)) = self
            .displays
            .entries()
            .iter()
            .find(|(_, info)| info.is_virtual && info.id == lease.native_id())
        else {
            return Err(Status::CreationFailed);
        };
        let id = *id;
        self.remote_display = Some(OwnedVirtualDisplay { id, lease });
        self.virtual_display_backend
            .as_ref()
            .expect("available backend")
            .changed(Some(RemoteVirtualDisplay {
                id,
                width: info.width,
                height: info.height,
            }));
        Ok(id)
    }

    pub(super) async fn send_virtual_display_result(
        &self,
        request_id: u64,
        result: std::result::Result<u64, Status>,
    ) -> Result<()> {
        let (display_id, status) = match result {
            Ok(id) => (id, Status::Success),
            Err(status) => (0, status),
        };
        self.session
            .control_sender()
            .send(message(Payload::VirtualDisplayResult(
                wire::VirtualDisplayResult {
                    request_id,
                    display_id,
                    status: status as i32,
                },
            )))
            .await
    }

    pub(super) fn take_virtual_display(&mut self) -> Option<OwnedVirtualDisplay> {
        let display = self.remote_display.take();
        if display.is_some() {
            self.virtual_display_backend
                .as_ref()
                .expect("active display backend")
                .changed(None);
        }
        display
    }

    pub(super) async fn destroy_virtual_display(&mut self) {
        if let Some(display) = self.take_virtual_display() {
            display.lease.release().await;
        }
    }

    pub(super) async fn remove_virtual_display(
        &mut self,
        id: u64,
        single: &mut Option<Capture>,
        concurrent: &mut Vec<Capture>,
        outputs: &mut HashMap<u64, VideoOutput>,
    ) -> bool {
        if self
            .remote_display
            .as_ref()
            .is_none_or(|display| display.id != id)
        {
            return false;
        }
        if single.as_ref().is_some_and(|capture| capture.id == id) {
            *single = None;
            if let Err(error) = self.resources.capturer.stop() {
                tracing::warn!(%error, "could not stop virtual display capture");
            }
        }
        concurrent.retain(|capture| capture.id != id);
        outputs.remove(&id);
        self.display_codecs.remove(&id);
        self.destroy_virtual_display().await;
        if let Err(error) = self.refresh_display_inventory().await {
            tracing::warn!(%error, "could not refresh displays after virtual display removal");
        }
        true
    }
}
