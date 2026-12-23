use std::{collections::HashMap, rc::Rc, sync::Arc, time::Duration};

use kd_proto::v1::{self as wire, CloseReason, Permission, session_message::Payload};
use tokio::sync::watch;

use crate::runtime::{
    HostResources, WindowsLoginState, WindowsSessionHost, WindowsSessionPhase as Phase,
    WindowsSessionSelection as Selection, default_windows_session, message, windows_login_state,
    windows_session_selectable,
    windows_sessions::{
        HostWindowsEvent as Event, HostWindowsSessions, WindowsFeatures, validate_inventory,
    },
};
use crate::{Error, Result};

use super::{Capture, HostSession, VideoOutput, has_display_access};

pub(super) async fn next(windows: &mut Option<HostWindowsSessions>) -> Event {
    match windows {
        Some(windows) => windows.next().await,
        None => std::future::pending().await,
    }
}

fn observed_status(
    mut status: wire::WindowsSessionStatus,
    inventory: Option<&[wire::WindowsSessionCandidate]>,
    desktop_failed: bool,
) -> Option<wire::WindowsSessionStatus> {
    if let Some(current) = &status.current {
        if let Some(inventory) = inventory {
            let observed = inventory
                .iter()
                .find(|item| item.id == current.id && item.key == current.key)?;
            let phase = if !windows_session_selectable(observed) {
                Phase::Disconnected
            } else if status.phase() == Phase::Active
                && observed.kind == current.kind
                && !desktop_failed
            {
                Phase::Active
            } else {
                Phase::Unavailable
            };
            status.phase = phase as i32;
            status.current = Some(observed.clone());
        } else if status.phase() == Phase::Active {
            status.phase = Phase::Unavailable as i32;
        }
    }
    Some(status)
}

impl HostSession {
    /// Attaches per-connection Windows desktop selection after authentication.
    pub fn with_windows_sessions(mut self, backend: Rc<dyn WindowsSessionHost>) -> Self {
        let negotiated = self
            .session
            .ready()
            .expect("authenticated constructor")
            .negotiated
            .features
            .contains(&wire::Feature::WindowsSessions);
        self.windows_sessions = Some(HostWindowsSessions::new(backend, negotiated));
        self
    }

    pub(super) fn windows_ready(&self) -> bool {
        self.windows_sessions
            .as_ref()
            .is_none_or(HostWindowsSessions::active)
    }

    pub(super) fn windows_input_epoch(&self) -> Option<u64> {
        self.windows_sessions
            .as_ref()
            .filter(|windows| windows.negotiated)
            .map(|windows| windows.status.input_epoch)
    }

    pub(super) async fn select_windows_session(
        &mut self,
        request: wire::SelectWindowsSession,
        permissions: &[Permission],
    ) -> Result<()> {
        let windows = self
            .windows_sessions
            .as_mut()
            .filter(|windows| windows.negotiated)
            .ok_or(crate::Error::Protocol(
                "Windows session selection was not negotiated",
            ))?;
        if request.request_id == 0 || request.id == 0 || request.key == 0 {
            return Err(crate::Error::Protocol("invalid Windows session selection"));
        }
        let selection = match windows
            .inventory
            .iter()
            .find(|entry| entry.id == request.id && entry.key == request.key)
        {
            _ if windows.preparing() => Selection::Busy,
            None => Selection::Stale,
            Some(candidate) if !windows_session_selectable(candidate) => Selection::Disconnected,
            Some(candidate)
                if windows.active() && windows.status.current.as_ref() == Some(candidate) =>
            {
                Selection::Selected
            }
            Some(candidate) => {
                windows.prepare(request.request_id, candidate.clone(), permissions.to_vec());
                return Ok(());
            }
        };
        self.windows_result(request.request_id, selection).await
    }

    async fn windows_result(&self, id: u64, selection: Selection) -> Result<()> {
        if id == 0 {
            return Ok(());
        }
        self.session
            .control_sender()
            .send(message(Payload::WindowsSessionResult(
                wire::WindowsSessionResult {
                    request_id: id,
                    selection: selection as i32,
                },
            )))
            .await
    }

    pub(super) async fn windows_event(
        &mut self,
        event: Event,
        permissions: &[Permission],
        capture: &mut Option<Capture>,
        outputs: &mut HashMap<u64, VideoOutput>,
    ) -> Result<()> {
        let mut windows = self.windows_sessions.take().expect("Windows session event");
        let result = self
            .windows_event_inner(&mut windows, event, permissions, capture, outputs)
            .await;
        self.windows_sessions = Some(windows);
        result
    }

    async fn windows_event_inner(
        &mut self,
        windows: &mut HostWindowsSessions,
        event: Event,
        permissions: &[Permission],
        capture: &mut Option<Capture>,
        outputs: &mut HashMap<u64, VideoOutput>,
    ) -> Result<()> {
        let sender = self.session.control_sender();
        let inventory = match windows.backend.candidates() {
            Ok(inventory) => {
                validate_inventory(&inventory)?;
                Some(inventory)
            }
            Err(error) => {
                tracing::debug!(%error, "could not enumerate Windows desktops");
                None
            }
        };
        let desktop_failed = matches!(event, Event::DesktopFailed);
        let Some(mut status) =
            observed_status(windows.status.clone(), inventory.as_deref(), desktop_failed)
        else {
            if let Some(features) = &self.features {
                features.annotation_ended();
            }
            let _ = windows.retire();
            windows.backend.current_desktop(None);
            #[cfg(feature = "assist")]
            windows.backend.current_system(None);
            self.session.close(CloseReason::WindowsSessionEnded).await?;
            return Ok(());
        };
        let inventory_known = inventory.is_some();
        if let Some(inventory) = inventory
            && inventory != windows.inventory
        {
            let publish = windows.negotiated
                && (inventory.len() > 1
                    || windows.announced
                    || inventory
                        .first()
                        .is_some_and(|candidate| !windows_session_selectable(candidate)));
            windows.inventory = inventory;
            if publish {
                sender
                    .send(message(Payload::WindowsSessionList(
                        wire::WindowsSessionList {
                            candidates: windows.inventory.clone(),
                        },
                    )))
                    .await?;
            }
        }
        if desktop_failed {
            windows.retry_at = tokio::time::Instant::now() + Duration::from_secs(1);
        }

        if let Event::Activated(id, candidate, desktop) = event {
            let activation = match inventory_known
                .then(|| windows_login_state(&candidate, &windows.inventory))
            {
                Some(WindowsLoginState::Active) => *desktop,
                Some(WindowsLoginState::Disconnected) => Err(Selection::Disconnected),
                Some(WindowsLoginState::Ended) => Err(Selection::Stale),
                None => Err(Selection::Unavailable),
            };
            match activation {
                Ok(desktop) => match self
                    .prepare_windows_desktop(desktop.resources, permissions)
                    .await
                {
                    Ok((resources, displays, codec)) => {
                        let replacing = windows.status.current.is_some();
                        self.retire_windows_desktop(windows, capture, outputs).await;
                        #[cfg(feature = "workspace")]
                        let mut screenshot = None;
                        #[cfg(feature = "workspace")]
                        if let Some(workspace) = desktop.workspace {
                            match self.install_workspace(
                                workspace.desktop,
                                workspace.capture,
                                None,
                                Some(workspace.available),
                            ) {
                                Ok(()) => screenshot = Some(workspace.screenshot),
                                Err(error) => {
                                    tracing::warn!(%error, "could not start Windows workspace")
                                }
                            }
                        }
                        self.displays = displays;
                        self.video_codec = codec;
                        self.display_codecs.clear();
                        windows.inactive_resources =
                            Some(std::mem::replace(&mut self.resources, resources.into()));
                        self.attach_collaboration(candidate.key, permissions, desktop.local_input);
                        let epoch = if replacing {
                            windows.status.input_epoch + 1
                        } else {
                            1
                        };
                        #[cfg(feature = "assist")]
                        windows.backend.current_system(Some(desktop.system.clone()));
                        windows
                            .features
                            .send_replace(Some(Arc::new(WindowsFeatures {
                                epoch,
                                available: watch::channel(true).0,
                                user: desktop.user,
                                #[cfg(feature = "audio")]
                                console_user: crate::runtime::windows_console_user(&candidate),
                                #[cfg(feature = "audio")]
                                audio: desktop.audio,
                                #[cfg(feature = "assist")]
                                system: desktop.system,
                                #[cfg(feature = "workspace")]
                                screenshot,
                            })));
                        status = wire::WindowsSessionStatus {
                            phase: Phase::Active as i32,
                            current: Some(candidate.clone()),
                            input_epoch: epoch,
                            ..Default::default()
                        };
                        windows.backend.current_desktop(Some(&candidate));
                        self.windows_status(windows, status).await?;
                        if has_display_access(permissions) {
                            sender
                                .send_wait(message(Payload::DisplayList(
                                    self.displays.display_list(),
                                )))
                                .await?;
                        }
                        if let Some(features) = &self.features
                            && let Some(overlay) = desktop.annotation
                        {
                            features.attach_annotation_desktop(
                                candidate.key,
                                overlay,
                                &self.displays,
                            );
                        }
                        return self.windows_result(id, Selection::Selected).await;
                    }
                    Err(error) => {
                        tracing::warn!(%error, session = candidate.id, "could not open Windows desktop");
                        self.windows_result(id, Selection::Unavailable).await?;
                        if id == 0 {
                            status.phase = Phase::Unavailable as i32;
                            status.current = Some(candidate);
                        }
                    }
                },
                Err(selection) => {
                    self.windows_result(id, selection).await?;
                    if id == 0 && selection == Selection::Denied {
                        self.session.close(CloseReason::PermissionDenied).await?;
                        return Ok(());
                    }
                    if id == 0 && selection == Selection::Unavailable {
                        status.phase = Phase::Unavailable as i32;
                        status.current = Some(candidate);
                    }
                }
            }
            windows.retry_at = tokio::time::Instant::now() + Duration::from_secs(1);
        }

        let retire = windows.active() && status.phase() != Phase::Active;
        // A single initial candidate attaches without a selection prompt.
        let automatic = inventory_known
            && !windows.preparing()
            && status.phase() != Phase::Active
            && tokio::time::Instant::now() >= windows.retry_at;
        if automatic {
            let choice = status
                .current
                .as_ref()
                .filter(|item| windows_session_selectable(item))
                .or_else(|| {
                    (status.current.is_none()
                        && (!windows.negotiated || windows.inventory.len() == 1))
                        .then(|| default_windows_session(&windows.inventory))
                        .flatten()
                });
            if let Some(candidate) = choice {
                windows.prepare(0, candidate.clone(), permissions.to_vec());
            }
        }
        // A working singleton has no initial inventory or choosing event.
        if windows.announced || !windows.preparing() || windows.inventory.len() != 1 {
            self.windows_status(windows, status).await?;
        }
        if retire {
            if !windows.negotiated {
                self.session.close(CloseReason::Normal).await?;
                return Ok(());
            }
            self.retire_windows_desktop(windows, capture, outputs).await;
        }
        Ok(())
    }

    async fn windows_status(
        &self,
        windows: &mut HostWindowsSessions,
        status: wire::WindowsSessionStatus,
    ) -> Result<()> {
        if status.phase() != Phase::Active {
            if let Some(features) = &self.features {
                features.detach_annotation_desktop();
            }
            windows.backend.current_desktop(None);
        }
        if windows.negotiated && (!windows.announced || status != windows.status) {
            self.session
                .control_sender()
                .send_wait(message(Payload::WindowsSessionStatus(status.clone())))
                .await?;
        }
        windows.status = status;
        windows.announced = true;
        Ok(())
    }

    pub(super) async fn windows_capture_failed(
        &mut self,
        capture: &mut Option<Capture>,
        outputs: &mut HashMap<u64, VideoOutput>,
    ) -> Result<()> {
        if self.windows_input_epoch().is_none() {
            return self.session.close(CloseReason::InternalError).await;
        }
        self.windows_event(
            Event::DesktopFailed,
            &self.session.permissions(),
            capture,
            outputs,
        )
        .await
    }

    pub(super) async fn desktop_error(
        &mut self,
        error: Error,
        capture: &mut Option<Capture>,
        outputs: &mut HashMap<u64, VideoOutput>,
    ) -> Result<()> {
        if self.windows_sessions.is_none()
            || !matches!(error, Error::Capture(_) | Error::Codec(_) | Error::Input(_))
        {
            return Err(error);
        }
        tracing::warn!(%error, "Windows desktop operation failed");
        self.windows_capture_failed(capture, outputs).await
    }

    async fn prepare_windows_desktop(
        &self,
        mut resources: HostResources,
        permissions: &[Permission],
    ) -> Result<(
        HostResources,
        crate::runtime::DisplayMap,
        Option<wire::Codec>,
    )> {
        let codec = self
            .video_codec
            .map(|preferred| {
                let ready = self.session.ready().expect("authenticated constructor");
                desktop_codec(
                    preferred,
                    &ready.video_codecs,
                    resources.encoders.available(),
                )
                .ok_or(Error::Unavailable)
            })
            .transpose()?;
        let (inventory, _) =
            crate::runtime::media::read_capture_inventory(&*resources.capturer).await?;
        let displays = self.displays.replace(inventory)?;
        if permissions.contains(&Permission::Input) {
            resources.input = (resources.rebuild_input)(displays.input_geometries())?;
        }
        Ok((resources, displays, codec))
    }

    async fn retire_windows_desktop(
        &mut self,
        windows: &mut HostWindowsSessions,
        capture: &mut Option<Capture>,
        outputs: &mut HashMap<u64, VideoOutput>,
    ) {
        if let Some(features) = &self.features {
            features.detach_annotation_desktop();
        }
        self.collaboration
            .as_mut()
            .expect("collaboration initialized")
            .detach();
        // The retired scope keeps the original user worker alive for window restoration.
        let _retired = windows.retire();
        windows.backend.current_desktop(None);
        #[cfg(feature = "assist")]
        {
            windows.backend.current_system(None);
            if let Some(features) = &self.features {
                features.clear_privacy().await;
            }
        }
        *capture = None;
        if let Err(error) = self.resources.input.borrow_mut().release_all() {
            tracing::debug!(%error, "could not release Windows desktop input");
        }
        if let Err(error) = self.resources.capturer.stop() {
            tracing::debug!(%error, "could not stop Windows desktop capture");
        }
        #[cfg(feature = "workspace")]
        if let Some(workspace) = &self.workspace {
            self.workspace_input_id = workspace.last_input_id();
            let _ = self
                .session
                .control_sender()
                .send(message(Payload::WorkspaceTargetUpdate(
                    wire::WorkspaceTargetUpdate { target: None },
                )))
                .await;
            self.restore_workspace().await;
        }
        #[cfg(feature = "workspace")]
        outputs.retain(|id, _| *id == super::super::features::workspace::VIDEO_ID);
        #[cfg(not(feature = "workspace"))]
        outputs.clear();
        if let Some(resources) = windows.inactive_resources.take() {
            self.resources = resources;
        }
    }
}

fn desktop_codec(
    preferred: wire::Codec,
    negotiated: &[wire::Codec],
    available: &[kd_codec::CodecKind],
) -> Option<wire::Codec> {
    negotiated
        .contains(&preferred)
        .then_some(preferred)
        .into_iter()
        .chain(negotiated.iter().copied())
        .find(|&codec| {
            crate::runtime::codec_kind(codec).is_ok_and(|kind| available.contains(&kind))
        })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::runtime::windows_sessions::tests::candidate;

    #[test]
    fn login_without_the_console_codec_uses_a_negotiated_fallback() {
        use kd_codec::CodecKind;
        use wire::Codec;
        let negotiated = [Codec::H265, Codec::Vp9, Codec::Vp8];
        assert_eq!(
            desktop_codec(Codec::H265, &negotiated, &[CodecKind::H265, CodecKind::Vp9]),
            Some(Codec::H265)
        );
        assert_eq!(
            desktop_codec(Codec::H265, &negotiated, &[CodecKind::Vp9, CodecKind::Av1]),
            Some(Codec::Vp9)
        );
        assert_eq!(
            desktop_codec(Codec::H265, &negotiated, &[CodecKind::Av1]),
            None
        );
    }

    fn rdp() -> wire::WindowsSessionCandidate {
        candidate(4, wire::WindowsSessionKind::Rdp, "EXAMPLE\\Remote")
    }

    fn status(phase: Phase, current: wire::WindowsSessionCandidate) -> wire::WindowsSessionStatus {
        wire::WindowsSessionStatus {
            phase: phase as i32,
            current: Some(current),
            input_epoch: 3,
            ..Default::default()
        }
    }

    #[test]
    fn disconnect_keeps_the_selected_rdp_login_when_capture_fails() {
        let active = rdp();
        let mut disconnected = active.clone();
        disconnected.connection = wire::WindowsSessionConnection::Disconnected as i32;
        let expected = status(Phase::Disconnected, disconnected.clone());
        assert_eq!(
            observed_status(status(Phase::Active, active), Some(&[disconnected]), true),
            Some(expected.clone())
        );
        assert_eq!(
            observed_status(expected.clone(), None, false),
            Some(expected)
        );
    }

    #[test]
    fn reconnect_keeps_the_login_and_requires_a_fresh_desktop() {
        let active = rdp();
        let mut disconnected = active.clone();
        disconnected.connection = wire::WindowsSessionConnection::Disconnected as i32;
        assert_eq!(
            observed_status(
                status(Phase::Disconnected, disconnected),
                Some(std::slice::from_ref(&active)),
                false
            ),
            Some(status(Phase::Unavailable, active))
        );
    }

    #[test]
    fn logoff_wins_over_capture_failure_and_session_id_reuse() {
        let active = rdp();
        let attached = status(Phase::Active, active.clone());
        assert_eq!(
            observed_status(attached.clone(), None, true),
            Some(status(Phase::Unavailable, active.clone()))
        );
        assert_eq!(observed_status(attached.clone(), Some(&[]), true), None);
        let mut reused = active;
        reused.key += 1;
        assert_eq!(observed_status(attached, Some(&[reused]), true), None);
    }
}
