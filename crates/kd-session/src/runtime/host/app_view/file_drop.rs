use kd_clipboard::{LocalFiles, PreparedFilePaste, TemporaryFilePaste};
use kd_input::HidUsage;
use tokio::task::JoinHandle;
use wire::{AppViewFiles as Selection, AppViewFilesAction as Action};

use super::*;
use crate::runtime::{AppViewRemoteFiles, FeatureHandle, features::Features};

const PASTE_RESTORE_DELAY: Duration = Duration::from_secs(1);
const PASTE_FILE_GRACE: Duration = Duration::from_secs(60);

#[derive(Clone, Copy, PartialEq, Eq)]
pub(super) struct FilePress {
    pub(super) serial: u64,
    pub(super) display: u64,
    pub(super) window_id: u64,
    pub(super) baseline: u64,
}

struct Drag {
    id: u64,
    press: FilePress,
    handed_off: bool,
}

struct Upload {
    id: u64,
    display_id: u64,
    window_id: u64,
    instance: u64,
    work: JoinHandle<Result<(tempfile::TempDir, PreparedFilePaste)>>,
    source: AppViewRemoteFiles,
}

type DragScan = JoinHandle<Result<Option<LocalFiles>>>;

#[derive(Default)]
pub(in crate::runtime::host) struct AppFileDrops {
    drag: Option<Drag>,
    scan: Option<(FilePress, DragScan)>,
    scanned: Option<(u64, u64)>,
    upload: Option<Upload>,
    clipboard: Option<(Instant, TemporaryFilePaste)>,
    staged: Vec<(Instant, tempfile::TempDir)>,
}

impl Drop for AppFileDrops {
    fn drop(&mut self) {
        if let Some(upload) = self.upload.take() {
            upload.work.abort();
        }
        if let Some((_, scan)) = self.scan.take() {
            scan.abort();
        }
        clean_up(self.clipboard.take(), std::mem::take(&mut self.staged));
    }
}

impl HostSession {
    fn file_app(&self, display_id: u64, desktop_ready: bool) -> Option<Rc<PublishedAppView>> {
        let app = self.app_view_for_display(display_id)?;
        let active = self.app_views.get(&app.id)?;
        let features = self.features.as_ref()?;
        let peer = self.collaboration().peer();
        (desktop_ready
            && !self.macos_locked()
            && !features.input_suspended()
            && !active.lease.restoring()
            && app.owner == peer.id()
            && !app.paused.get()
            && peer.can_inject())
        .then_some(app)
    }

    fn file_target(
        &self,
        app: &PublishedAppView,
        display_id: u64,
        window_id: u64,
    ) -> Option<Option<u64>> {
        if app.seamless.is_some() {
            self.window_for_input(display_id, window_id)
                .filter(|(owner, _)| owner.id == app.id && owner.owner == app.owner)
                .map(|(_, native)| Some(native))
        } else {
            (self.displays.id(&app.snapshot.id) == Some(display_id)).then_some(None)
        }
    }

    fn upload_window(
        &self,
        app: &PublishedAppView,
        position: &wire::MouseMove,
        window_id: u64,
    ) -> Option<u64> {
        if let Some(window) = self.file_target(app, position.display_id, window_id)? {
            return if window_id == 0 {
                Some(window)
            } else {
                self.app_window_point(position, window_id).map(|_| window)
            };
        }
        let stage = app.live_info(&*self.resources.capturer).ok()?;
        if u32::try_from(position.x).ok()? >= stage.width
            || u32::try_from(position.y).ok()? >= stage.height
        {
            return None;
        }
        let point = stage.local_pixel_to_point(kd_capture::Point {
            x: position.x,
            y: position.y,
        });
        self.app_view_backend
            .as_ref()?
            .desktop_windows()
            .ok()?
            .into_iter()
            .find(|window| {
                window.owner.pid == app.target.pid && window.layer == 0 && window.contains(point)
            })
            .map(|window| window.id)
    }

    pub(in crate::runtime::host) async fn app_file_request(
        &self,
        state: &mut AppFileDrops,
        selection: Selection,
        desktop_ready: bool,
    ) -> Result<()> {
        let Some(features) = self.features.as_ref().map(Features::app_files) else {
            return Ok(());
        };
        let id = selection.id;
        let action = selection.action();
        if action == Action::Finish {
            if state.drag.as_ref().is_some_and(|drag| drag.id == id) {
                features.clear_host_drag(id);
                state.drag = None;
                tracing::info!(event = "app_file_host_drag", status = "finished");
            }
            return Ok(());
        }
        if !matches!(action, Action::Upload | Action::Take) {
            return Ok(());
        }
        let outcome = match self
            .file_app(selection.display_id, desktop_ready)
            .filter(|app| {
                if action == Action::Upload {
                    self.app_view_accepts_file_paste(app)
                } else {
                    self.app_view_has_focus(app)
                }
            })
            .filter(|app| {
                self.file_target(app, selection.display_id, selection.window_id)
                    .is_some()
            }) {
            Some(app)
                if action == Action::Upload
                    && state.upload.is_none()
                    && state.clipboard.is_none() =>
            {
                let Some(window) = selection
                    .drop_point
                    .as_ref()
                    .filter(|point| point.display_id == selection.display_id)
                    .and_then(|point| self.upload_window(&app, point, selection.window_id))
                else {
                    tracing::info!(event = "app_file_host_upload", status = "invalid_target");
                    return file_reply(&features, id, Action::Rejected).await;
                };
                match features.receive_app_file_upload(&selection) {
                    Ok(files) => {
                        tracing::info!(
                            event = "app_file_host_upload",
                            status = "staging",
                            count = selection.files.len(),
                        );
                        let receiving = files.clone();
                        state.upload = Some(Upload {
                            id,
                            display_id: selection.display_id,
                            window_id: window,
                            instance: app.id,
                            work: tokio::task::spawn_blocking(move || {
                                let directory = receiving.stage()?;
                                let paths = receiving
                                    .descriptors()
                                    .iter()
                                    .filter(|entry| !entry.path.contains('/'))
                                    .map(|entry| directory.path().join(&entry.path))
                                    .collect();
                                let backup = PreparedFilePaste::new(paths)?;
                                Ok((directory, backup))
                            }),
                            source: files,
                        });
                        return Ok(());
                    }
                    Err(error) => Err(error),
                }
            }
            Some(app) if action == Action::Take => {
                self.take_file_drag(state, &features, &app, id, selection.display_id)
            }
            _ => Err(Error::PermissionDenied),
        };
        let status = if outcome.is_ok() { "ready" } else { "rejected" };
        let event = if action == Action::Take {
            "app_file_host_drag"
        } else {
            "app_file_host_upload"
        };
        tracing::info!(event, status);
        file_reply(
            &features,
            id,
            if outcome.is_ok() {
                Action::Ready
            } else {
                Action::Rejected
            },
        )
        .await
    }

    fn take_file_drag(
        &self,
        state: &mut AppFileDrops,
        features: &FeatureHandle,
        app: &PublishedAppView,
        id: u64,
        display_id: u64,
    ) -> Result<()> {
        let mut input = self.app_view_input.borrow_mut();
        let drag = state
            .drag
            .as_mut()
            .filter(|drag| {
                !drag.handed_off
                    && drag.id == id
                    && drag.press.display == display_id
                    && input.file_press == Some(drag.press)
            })
            .ok_or(Error::PermissionDenied)?;
        if !features.app_view_file_permissions().1
            || self
                .app_view_backend
                .as_ref()
                .and_then(|backend| backend.foreground())
                .is_none_or(|owner| owner.pid != app.target.pid)
        {
            return Err(Error::PermissionDenied);
        }
        input.take_file_press(&mut **self.resources.input.borrow_mut(), app.target.pid)?;
        drop(input);
        self.observe_window_move(true);
        features.ready_host_drag(id, display_id)?;
        drag.handed_off = true;
        Ok(())
    }

    pub(in crate::runtime::host) async fn poll_app_files(
        &self,
        state: &mut AppFileDrops,
        desktop_ready: bool,
    ) -> Result<()> {
        if state
            .clipboard
            .as_ref()
            .is_some_and(|(restore, _)| Instant::now() >= *restore)
        {
            state.clipboard.take();
        }
        state
            .staged
            .retain(|(cleanup, _)| Instant::now() < *cleanup);
        let Some(features) = self.features.as_ref().map(Features::app_files) else {
            return Ok(());
        };
        if let Some(upload) = state.upload.as_ref() {
            let target = self
                .file_app(upload.display_id, desktop_ready)
                .filter(|app| app.id == upload.instance && self.app_view_accepts_file_paste(app))
                .filter(|app| {
                    self.file_target(app, upload.display_id, upload.window_id)
                        .is_some()
                });
            if target.is_none()
                || !features.app_view_file_permissions().0
                || !upload.source.available()
            {
                let upload = state.upload.take().expect("pending upload");
                upload.work.abort();
                tracing::info!(event = "app_file_host_upload", status = "cancelled");
                file_reply(&features, upload.id, Action::Rejected).await?;
            } else if upload.work.is_finished()
                && state.clipboard.is_none()
                && let Some(app) = target
            {
                let upload = state.upload.take().expect("finished upload");
                let result = match upload.work.await {
                    Ok(Ok(staged)) => self.paste_app_files(
                        state,
                        &upload.source,
                        &app,
                        (upload.display_id, upload.window_id),
                        staged,
                    ),
                    Ok(Err(error)) => Err(error),
                    Err(_) => Err(Error::Closed),
                };
                let status = if result.is_ok() { "pasted" } else { "failed" };
                tracing::info!(event = "app_file_host_upload", status);
                file_reply(
                    &features,
                    upload.id,
                    if result.is_ok() {
                        Action::Uploaded
                    } else {
                        Action::Rejected
                    },
                )
                .await?;
            }
        }
        let can_drag = features.app_view_file_permissions().1;
        let press = self.app_view_input.borrow().file_press.filter(|press| {
            can_drag
                && self
                    .file_app(press.display, desktop_ready)
                    .is_some_and(|app| {
                        self.file_target(&app, press.display, press.window_id)
                            .is_some()
                            && self
                                .app_view_backend
                                .as_ref()
                                .and_then(|backend| backend.foreground())
                                .is_some_and(|owner| owner.pid == app.target.pid)
                    })
        });
        if state.drag.as_ref().is_some_and(|drag| {
            !can_drag
                || self.file_app(drag.press.display, desktop_ready).is_none()
                || (!drag.handed_off && press != Some(drag.press))
                || (drag.handed_off && press.is_some())
        }) {
            let drag = state.drag.take().expect("active drag");
            features.clear_host_drag(drag.id);
            tracing::info!(event = "app_file_host_drag", status = "cancelled");
            file_reply(&features, drag.id, Action::Finish).await?;
        }
        if state
            .scan
            .as_ref()
            .is_some_and(|(scan, _)| press != Some(*scan))
            && let Some((_, scan)) = state.scan.take()
        {
            scan.abort();
        }
        if let Some(press) = press
            && state.drag.is_none()
        {
            if state
                .scan
                .as_ref()
                .is_some_and(|(_, scan)| scan.is_finished())
            {
                let (_, scan) = state.scan.take().expect("finished drag scan");
                match scan.await {
                    Ok(Ok(Some(files))) => {
                        if let Ok(offer) =
                            features.offer_host_drag(press.display, press.window_id, files)
                        {
                            let count = offer.files.len();
                            state.drag = Some(Drag {
                                id: offer.id,
                                press,
                                handed_off: false,
                            });
                            features.send_app_files(offer).await?;
                            tracing::info!(event = "app_file_host_drag", status = "offered", count);
                        } else {
                            tracing::info!(event = "app_file_host_drag", status = "offer_rejected");
                        }
                    }
                    Ok(Ok(None)) => {
                        tracing::info!(event = "app_file_host_drag", status = "empty", count = 0);
                    }
                    _ => {
                        tracing::info!(event = "app_file_host_drag", status = "scan_failed");
                    }
                }
            } else if state.scan.is_none() {
                let generation = kd_clipboard::drag_change_count();
                if press.baseline != generation && state.scanned != Some((press.serial, generation))
                {
                    tracing::info!(event = "app_file_host_drag", status = "scanning");
                    state.scanned = Some((press.serial, generation));
                    state.scan = Some((
                        press,
                        tokio::task::spawn_blocking(move || {
                            kd_clipboard::drag_file_paths(press.baseline)
                                .filter(|(_, paths)| !paths.is_empty())
                                .map(|(_, paths)| features.collect_host_drag(paths))
                                .transpose()
                        }),
                    ));
                }
            }
        }
        Ok(())
    }

    fn paste_app_files(
        &self,
        state: &mut AppFileDrops,
        source: &AppViewRemoteFiles,
        app: &PublishedAppView,
        (display, window): (u64, u64),
        (directory, backup): (tempfile::TempDir, PreparedFilePaste),
    ) -> Result<()> {
        let backend = self.app_view_backend.as_ref().ok_or(Error::Unavailable)?;
        if !source.available() || self.file_app(display, true).is_none() {
            return Err(Error::PermissionDenied);
        }
        let paste = backup.publish()?;
        let deadline = Instant::now() + Duration::from_millis(300);
        let activated = backend.raise_app_window(&app.target, window, deadline);
        if !activated {
            return Err(Error::Unavailable);
        }
        if !source.available()
            || self.file_app(display, true).is_none()
            || backend
                .foreground()
                .is_none_or(|owner| owner.pid != app.target.pid)
        {
            return Err(Error::PermissionDenied);
        }
        let mut injector = self.resources.input.borrow_mut();
        self.app_view_input.borrow_mut().release(&mut **injector)?;
        let command = HidUsage::keyboard(0xe3);
        let v = HidUsage::keyboard(0x19);
        let result = injector
            .key(command, true)
            .and_then(|_| injector.key(v, true));
        let key_up = injector.key(v, false);
        let modifier_up = injector.key(command, false);
        let now = Instant::now();
        state.clipboard = Some((now + PASTE_RESTORE_DELAY, paste));
        state.staged.push((now + PASTE_FILE_GRACE, directory));
        result.and(key_up).and(modifier_up)?;
        Ok(())
    }
}

fn clean_up(
    clipboard: Option<(Instant, TemporaryFilePaste)>,
    dirs: Vec<(Instant, tempfile::TempDir)>,
) {
    if clipboard.is_none() && dirs.is_empty() {
        return;
    }
    let _ = std::thread::Builder::new()
        .name("app-file-cleanup".into())
        .spawn(move || {
            if let Some((restore, clipboard)) = clipboard {
                std::thread::sleep(restore.saturating_duration_since(Instant::now()));
                drop(clipboard);
            }
            for (cleanup, directory) in dirs {
                std::thread::sleep(cleanup.saturating_duration_since(Instant::now()));
                drop(directory);
            }
        });
}

async fn file_reply(features: &FeatureHandle, id: u64, action: Action) -> Result<()> {
    features
        .send_app_files(Selection {
            id,
            action: action as i32,
            ..Default::default()
        })
        .await
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ending_the_session_leaves_pasted_files_until_the_sixty_second_deadline() {
        let directory = tempfile::tempdir().unwrap();
        let root = directory.path().to_owned();
        let path = root.join("example.txt");
        std::fs::write(&path, b"available to the paste recipient").unwrap();
        let now = Instant::now();
        // The session ends after 59 of the 60 seconds have already elapsed.
        let pasted = now - Duration::from_secs(59);
        let deadline = pasted + PASTE_FILE_GRACE;
        assert_eq!(deadline, now + Duration::from_secs(1));
        let mut drops = AppFileDrops::default();
        drops.staged.push((deadline, directory));
        drop(drops);

        assert_eq!(
            std::fs::read(&path).unwrap(),
            b"available to the paste recipient"
        );
        while root.try_exists().unwrap() {
            assert!(
                Instant::now() < deadline + Duration::from_secs(5),
                "staging was not cleaned up"
            );
            std::thread::sleep(Duration::from_millis(10));
        }
        assert!(
            Instant::now() >= deadline,
            "pasted files were removed early"
        );
    }
}
