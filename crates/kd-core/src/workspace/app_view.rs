use std::{fs::File, sync::mpsc, thread, time::Instant};

use async_trait::async_trait;
use kd_a11y::PermissionStatus;
use kd_capture::{
    CaptureError, DesktopApplication, DesktopWindow, DisplayArrangement, MatchRecoveryControls,
    Rect, VirtualDisplay,
};
use kd_session::runtime::{
    AppViewBackend, AppViewDisplay, AppViewLease, AppViewReservation, AppViewStatus, AppViewTarget,
    MatchWindowSize,
};
use tokio::sync::watch;

use super::{
    journal::AppViewPlacement,
    recovery::{RESTORE_TIMEOUT, Recovery, exit_for_recovery},
    *,
};
use crate::HostSecuritySettings;

mod windows;

type Outcome<T> = Result<T, AppViewStatus>;
use AppViewStatus as Code;

const WINDOW_WAIT: Duration = Duration::from_secs(10);
const POLL: Duration = Duration::from_millis(300);
const RELEASE_WAIT: Duration = Duration::from_secs(3);

pub(crate) struct Backend {
    catalog: Arc<Mutex<Desktop>>,
    registry: Arc<Registry>,
    session: String,
    events: broadcast::Sender<HostEvent>,
    security: watch::Receiver<HostSecuritySettings>,
}

impl Backend {
    pub(crate) fn supported() -> bool {
        kd_capture::macos_virtual_display_supported() && windows::supported()
    }

    pub(crate) fn new(
        registry: Arc<Registry>,
        session: String,
        events: broadcast::Sender<HostEvent>,
        security: watch::Receiver<HostSecuritySettings>,
    ) -> Self {
        Self {
            catalog: Arc::new(Mutex::new(Desktop::new(
                registry.clone(),
                session.clone(),
                None,
            ))),
            registry,
            session,
            events,
            security,
        }
    }
}

fn availability(security: &watch::Receiver<HostSecuritySettings>) -> Code {
    if !security.borrow().allow_remote_virtual_displays {
        Code::Disabled
    } else if kd_capture::permission_status() != kd_capture::PermissionStatus::Granted {
        Code::ScreenRecordingDenied
    } else if kd_a11y::permissions().accessibility != PermissionStatus::Granted {
        Code::AccessibilityDenied
    } else {
        Code::Success
    }
}

#[async_trait(?Send)]
impl AppViewBackend for Backend {
    fn availability(&self) -> Code {
        availability(&self.security)
    }

    async fn list(&self) -> Outcome<Vec<wire::WorkspaceApp>> {
        let catalog = self.catalog.clone();
        tokio::task::spawn_blocking(move || {
            kd_capture::with_platform_context(|| {
                let mut catalog = catalog.lock().expect("app view catalog");
                let (ids, _) = catalog.refresh_apps(&[]);
                catalog.app_summaries(ids)
            })
        })
        .await
        .map_err(worker_error)
    }

    fn knows_app(&self, id: u64) -> bool {
        self.catalog
            .lock()
            .expect("app view catalog")
            .apps
            .contains_key(&id)
    }

    async fn start(
        &self,
        app_id: u64,
        size: MatchWindowSize,
        reservation: AppViewReservation,
    ) -> Outcome<Box<dyn AppViewLease>> {
        let catalog = self.catalog.clone();
        let registry = self.registry.clone();
        let security = self.security.clone();
        tokio::task::spawn_blocking(move || {
            kd_capture::with_platform_context(|| {
                let status = availability(&security);
                if status != Code::Success {
                    return Err(status);
                }
                // Coordinate host instances in the same desktop login, even if they use different journals.
                let directory = crate::default_data_dir(false).map_err(worker_error)?;
                std::fs::create_dir_all(&directory).map_err(worker_error)?;
                let lock = match_window::lock_desktop(&directory.join("app-view.lock")).map_err(
                    |status| {
                        if status == wire::VirtualDisplayStatus::Occupied {
                            Code::Occupied
                        } else {
                            Code::CreationFailed
                        }
                    },
                )?;
                let (key, path, name, map_keys, mut process, launch) = {
                    let mut catalog = catalog.lock().expect("app view catalog");
                    catalog.refresh_apps(&[]);
                    let app = catalog.apps.get(&app_id).ok_or(Code::AppNotFound)?;
                    (
                        app.key(),
                        app.path.clone(),
                        app.name.clone(),
                        default_key_mapping(app.identifier.as_deref()),
                        app.running.first().copied(),
                        catalog.launch,
                    )
                };
                let was_running = process.is_some();
                if !was_running {
                    if !path.is_absolute() {
                        return Err(Code::AppNotFound);
                    }
                    launch(&path).map_err(|error| {
                        tracing::warn!(%error, "could not launch app view application");
                        Code::LaunchFailed
                    })?;
                }
                let initial = wait_for_windows(was_running, &mut process, &key, &security)?;
                let process = process.ok_or(Code::AppNotFound)?;
                let mut desktop = DesktopApp {
                    registry,
                    _desktop_lock: lock,
                    reservation,
                    process,
                    name,
                    display: None,
                    replacement: None,
                    windows: HashMap::new(),
                };
                desktop.activate(size, initial, &security)?;
                let primary = physical_primary(&desktop.registry)
                    .map(|(id, _)| id)
                    .or_else(|_| {
                        DisplayArrangement::capture()
                            .map(|layout| layout.displays()[0].0)
                            .map_err(display_error)
                    })?;
                Ok(Box::new(Lease::new(desktop, primary, map_keys)?) as Box<dyn AppViewLease>)
            })
        })
        .await
        .map_err(worker_error)?
    }

    fn changed(&self, display: Option<AppViewDisplay>) {
        let _ = self.events.send(HostEvent::AppView {
            session_id: self.session.clone(),
            display,
        });
    }

    fn desktop_windows(&self) -> kd_capture::Result<Vec<DesktopWindow>> {
        kd_capture::with_platform_context(kd_capture::macos_desktop_windows)
    }

    fn foreground(&self) -> Option<DesktopApplication> {
        kd_capture::with_platform_context(kd_capture::macos_foreground_application)
    }

    fn activate(&self, pid: u32) -> bool {
        kd_capture::with_platform_context(|| kd_capture::macos_activate_application(pid))
    }

    fn activate_target(&self, target: &AppViewTarget) -> bool {
        kd_capture::with_platform_context(|| {
            if !kd_capture::macos_activate_application(target.pid) {
                return false;
            }
            if let Ok(process) = native::process(target.pid)
                && let Ok(windows) = windows::standard(process)
                && let Some(&window) = windows.first()
                && let Err(error) = native::activate(window, true)
            {
                tracing::debug!(%error, "could not raise the app view window");
            }
            true
        })
    }

    fn window_display(&self, window: &DesktopWindow) -> Option<String> {
        kd_capture::with_platform_context(|| kd_capture::macos_window_display(window))
    }
}

fn default_key_mapping(identifier: Option<&str>) -> bool {
    const TERMINALS: &[&str] = &[
        "com.apple.Terminal",
        "com.googlecode.iterm2",
        "com.mitchellh.ghostty",
        "net.kovidgoyal.kitty",
        "org.alacritty",
        "dev.warp.Warp-Stable",
        "com.github.wez.wezterm",
    ];
    !identifier.is_some_and(|id| {
        TERMINALS
            .iter()
            .any(|terminal| terminal.eq_ignore_ascii_case(id))
    })
}

fn wait_for_windows(
    was_running: bool,
    process: &mut Option<Process>,
    key: &Path,
    security: &watch::Receiver<HostSecuritySettings>,
) -> Outcome<Vec<Window>> {
    let deadline = Instant::now() + WINDOW_WAIT;
    let mut requested_window = false;
    loop {
        let status = availability(security);
        if status != Code::Success {
            return Err(status);
        }
        if process.is_none() {
            *process = native::running_apps(&[], &[])
                .into_iter()
                .find(|app| native::application_key(&app.path) == key)
                .map(|app| app.process);
        }
        if let Some(owner) = *process {
            if !running(owner) {
                return Err(Code::NoWindow);
            }
            match windows::standard(owner) {
                Ok(windows) if !windows.is_empty() => return Ok(windows),
                Ok(_) if was_running && !requested_window => {
                    requested_window = true;
                    if let Err(error) = native::new_window(owner, None) {
                        tracing::debug!(%error, "app view is waiting for a new window");
                    }
                }
                Err(error @ kd_a11y::Error::PermissionDenied(_)) => {
                    return Err(window_error(error));
                }
                Err(error) => {
                    tracing::debug!(%error, "app view is waiting for accessibility windows")
                }
                Ok(_) => {}
            }
        }
        let remaining = deadline.saturating_duration_since(Instant::now());
        if remaining.is_zero() {
            return Err(Code::NoWindow);
        }
        thread::sleep(remaining.min(POLL));
    }
}

fn running(process: Process) -> bool {
    native::process(process.pid).is_ok_and(|current| current == process)
}

struct Lease {
    desktop: Arc<Recovery<DesktopApp, MatchRecoveryControls, Code>>,
    target: AppViewTarget,
    map_keys: bool,
    stop: Option<mpsc::Sender<()>>,
    exited: watch::Receiver<bool>,
}

impl Lease {
    fn new(desktop: DesktopApp, primary: u32, map_keys: bool) -> Outcome<Self> {
        let target = desktop.target();
        let app_name = target.app_name.clone();
        let process = desktop.process;
        let desktop = Recovery::start(
            desktop,
            primary,
            move |primary, action| MatchRecoveryControls::show_app_view(primary, app_name, action),
            |mut desktop| kd_capture::with_platform_context(|| desktop.finish()),
            Code::NotActive,
            RESTORE_TIMEOUT,
            Arc::new(exit_for_recovery),
        );
        let observed = Arc::downgrade(&desktop);
        let (stop, stopped) = mpsc::channel::<()>();
        let (exited, app_exited) = watch::channel(false);
        thread::Builder::new()
            .name("app-view.windows".into())
            .spawn(move || {
                while matches!(
                    stopped.recv_timeout(POLL),
                    Err(mpsc::RecvTimeoutError::Timeout)
                ) {
                    let Some(desktop) = observed.upgrade() else {
                        break;
                    };
                    if !kd_capture::with_platform_context(|| running(process)) {
                        exited.send_replace(true);
                        break;
                    }
                    match desktop.with_desktop(|desktop| {
                        kd_capture::with_platform_context(|| desktop.check_windows(false))
                    }) {
                        Ok(()) => {}
                        Err(Code::NotActive) => break,
                        Err(status) => tracing::debug!(?status, "app view window scan will retry"),
                    }
                }
            })
            .map_err(|error| {
                let _ = desktop.restore();
                worker_error(error)
            })?;
        Ok(Self {
            desktop,
            target,
            map_keys,
            stop: Some(stop),
            exited: app_exited,
        })
    }
}

impl AppViewLease for Lease {
    fn target(&self) -> AppViewTarget {
        AppViewTarget {
            display: self.target.display,
            pid: self.target.pid,
            app_name: self.target.app_name.clone(),
        }
    }

    fn resize(&mut self, size: MatchWindowSize) -> Outcome<()> {
        self.target = self.desktop.with_desktop(|desktop| {
            kd_capture::with_platform_context(|| desktop.resize(size))?;
            Ok(desktop.target())
        })?;
        Ok(())
    }

    fn exited(&self) -> watch::Receiver<bool> {
        self.exited.clone()
    }

    fn restoration(&self) -> Option<watch::Receiver<bool>> {
        Some(self.desktop.subscribe())
    }

    fn restoring(&self) -> bool {
        self.desktop.started()
    }

    fn key_mapping_default(&self) -> bool {
        self.map_keys
    }

    fn restore(&mut self) -> Outcome<()> {
        self.stop.take();
        self.desktop.restore()
    }
}

impl Drop for Lease {
    fn drop(&mut self) {
        let _ = self.restore();
    }
}

struct DesktopApp {
    registry: Arc<Registry>,
    _desktop_lock: File,
    reservation: AppViewReservation,
    process: Process,
    name: String,
    display: Option<VirtualDisplay>,
    replacement: Option<VirtualDisplay>,
    windows: HashMap<Window, SavedWindow>,
}

pub(super) struct SavedWindow {
    original: Record,
    matched: Option<(Arc<MatchScreen>, Placement)>,
    pub(super) moved: bool,
    // Keep retrying a journaled window if its first move failed halfway through.
    placed: bool,
}

impl DesktopApp {
    fn target(&self) -> AppViewTarget {
        AppViewTarget {
            display: self.display.as_ref().expect("active app display").id(),
            pid: self.process.pid,
            app_name: self.name.clone(),
        }
    }

    fn activate(
        &mut self,
        size: MatchWindowSize,
        windows: Vec<Window>,
        security: &watch::Receiver<HostSecuritySettings>,
    ) -> Outcome<()> {
        let registry = self.registry.clone();
        let _changes = registry
            .window_moves
            .lock()
            .expect("window placement changes");
        let status = availability(security);
        if status != Code::Success {
            return Err(status);
        }
        let layout = DisplayArrangement::capture().map_err(display_error)?;
        for &window in &windows {
            match SavedWindow::save(
                &registry,
                window,
                layout.displays(),
                false,
                native::placement,
            ) {
                Ok(saved) => {
                    self.windows.insert(window, saved);
                }
                Err(Code::NotActive) => {}
                Err(error) => return Err(error),
            }
        }
        if self.windows.is_empty() {
            return Err(Code::NoWindow);
        }
        self.display = Some(new_display(size)?);
        let display = self.display.as_ref().expect("app display created");
        for saved in self.windows.values_mut() {
            saved.move_to(&registry, display)?;
        }
        let display_id = display.id();
        tracing::info!(
            display_id,
            pid = self.process.pid,
            windows = self.windows.len(),
            "app view display created"
        );
        Ok(())
    }

    fn check_windows(&mut self, retile: bool) -> Outcome<()> {
        let registry = self.registry.clone();
        let _changes = registry
            .window_moves
            .lock()
            .expect("window placement changes");
        DisplayArrangement::position_app_views().map_err(display_error)?;
        self.move_windows(retile)
    }

    fn move_windows(&mut self, retile: bool) -> Outcome<()> {
        let windows = windows::standard(self.process).map_err(window_error)?;
        let display = self
            .replacement
            .as_ref()
            .or(self.display.as_ref())
            .ok_or(Code::NotActive)?;
        let mut result = Ok(());
        for window in windows {
            let (saved, discovered) = match self.windows.entry(window) {
                std::collections::hash_map::Entry::Vacant(entry) => {
                    let layout = DisplayArrangement::capture().map_err(display_error)?;
                    match SavedWindow::save(
                        &self.registry,
                        window,
                        layout.displays(),
                        true,
                        native::placement,
                    ) {
                        Ok(saved) => (entry.insert(saved), true),
                        Err(Code::NotActive | Code::WindowBusy) => continue,
                        Err(error) => {
                            result = Err(error);
                            continue;
                        }
                    }
                }
                std::collections::hash_map::Entry::Occupied(entry)
                    if retile || !entry.get().placed =>
                {
                    (entry.into_mut(), false)
                }
                _ => continue,
            };
            if let Err(error) = saved.move_to(&self.registry, display) {
                result = Err(error);
            } else if discovered && saved.placed {
                tracing::info!(
                    window_id = window.id.0,
                    pid = self.process.pid,
                    "app view moved a new window"
                );
            }
        }
        result
    }

    fn resize(&mut self, size: MatchWindowSize) -> Outcome<()> {
        let registry = self.registry.clone();
        let _changes = registry
            .window_moves
            .lock()
            .expect("window placement changes");
        let display = self.display.as_mut().ok_or(Code::NotActive)?;
        let limit = display.maximum_size();
        let info = display.info().map_err(display_error)?;
        let in_place = (info.scale_factor == 2.0) == size.hi_dpi
            && size.width <= limit.0
            && size.height <= limit.1;
        if in_place {
            match display.resize_app_view((size.width, size.height)) {
                Ok(()) => {
                    DisplayArrangement::position_app_views().map_err(display_error)?;
                    self.move_windows(true)?;
                    tracing::info!(
                        width = size.width,
                        height = size.height,
                        "app view resized in place"
                    );
                    return Ok(());
                }
                Err(error) => {
                    tracing::info!(%error, "app view will rebuild after a mode change failed")
                }
            }
        }
        self.replacement = Some(new_display(size)?);
        self.move_windows(true)?;
        let old = self.display.take().expect("old app display");
        let old_id = old.id();
        self.display = self.replacement.take();
        old.release_and_wait(RELEASE_WAIT).map_err(display_error)?;
        DisplayArrangement::position_app_views().map_err(display_error)?;
        let id = self.display.as_ref().expect("replacement app display").id();
        tracing::info!(
            old_id,
            display_id = id,
            width = size.width,
            height = size.height,
            "app view display rebuilt"
        );
        Ok(())
    }

    fn finish(&mut self) -> Outcome<()> {
        let registry = self.registry.clone();
        let _changes = registry
            .window_moves
            .lock()
            .expect("window placement changes");
        let windows = std::mem::take(&mut self.windows);
        let mut clear = Vec::new();
        let mut restored = Ok(());
        let geometry = if windows.is_empty() {
            None
        } else {
            restore_geometry(&registry).ok()
        };
        for (_, saved) in windows {
            let record = saved.original;
            if let Some((layout, primary)) = &geometry {
                match saved.restore(
                    &registry,
                    layout.displays(),
                    *primary,
                    restore_app_view_native,
                ) {
                    Ok(Some(record)) => clear.push(record),
                    Ok(None) => {}
                    Err(error) => restored = Err(error),
                }
            } else {
                registry.release_app_view(record.window, None);
                restored = Err(Code::MoveFailed);
            }
        }
        let mut displays_released = true;
        for display in self
            .replacement
            .take()
            .into_iter()
            .chain(self.display.take())
        {
            if let Err(error) = display.release_and_wait(RELEASE_WAIT) {
                restored = Err(display_error(error));
                displays_released = false;
            }
        }
        // Keep the journal until both the windows and the temporary display have been restored.
        for mut record in clear {
            if displays_released && let Err(error) = record.clear_placement(&*registry.journal) {
                restored = Err(journal_error(error));
            }
            registry.release_app_view(record.window, None);
        }
        self.reservation
            .mark_restored(restored.err().unwrap_or(Code::Success));
        tracing::info!(pid = self.process.pid, result = ?restored, "app view desktop restored");
        restored
    }
}

impl Drop for DesktopApp {
    fn drop(&mut self) {
        if self.display.is_some() || self.replacement.is_some() || !self.windows.is_empty() {
            let _ = self.finish();
        }
    }
}

impl SavedWindow {
    pub(super) fn save(
        registry: &Registry,
        window: Window,
        layout: &[(u32, Rect)],
        new_window: bool,
        placement: impl FnOnce(Window) -> kd_a11y::Result<Placement>,
    ) -> Outcome<Self> {
        let matched = registry
            .claim_app_view(window)
            .map_err(|_| Code::WindowBusy)?;
        let saved = (|| {
            let current = placement(window).map_err(window_error)?;
            let (id, area) = window_display(current.bounds, layout)?;
            let mut original = registry
                .journal
                .load(window)
                .map_err(journal_error)?
                .unwrap_or_else(|| Record::new(window));
            let return_to = if let Some(screen) = &matched {
                let origin = original.display.ok_or(Code::MoveFailed)?;
                let placement = original.placement.ok_or(Code::MoveFailed)?;
                if original.app_view.is_none() {
                    original.placement = Some(relative(placement, origin.x, origin.y));
                    original.app_view = Some(AppViewPlacement::OriginalDisplay);
                }
                let target_area = layout
                    .iter()
                    .find(|(id, _)| *id == screen.display())
                    .map_or(area, |(_, area)| as_logical(*area));
                Some((
                    screen.clone(),
                    relative(current, target_area.x, target_area.y),
                ))
            } else {
                if original.placement.is_some() {
                    return Err(Code::WindowBusy);
                }
                original.display = Some(journal::OriginalDisplay {
                    id,
                    x: area.x,
                    y: area.y,
                });
                original.placement = Some(relative(current, area.x, area.y));
                original.app_view = Some(if new_window {
                    AppViewPlacement::NewWindow
                } else {
                    AppViewPlacement::OriginalDisplay
                });
                None
            };
            registry.journal.write(&original).map_err(journal_error)?;
            Ok(Self {
                original,
                matched: return_to,
                moved: false,
                placed: false,
            })
        })();
        if saved.is_err() {
            registry.release_app_view(window, matched);
        }
        saved
    }

    fn move_to(&mut self, registry: &Registry, display: &VirtualDisplay) -> Outcome<()> {
        let window = self.original.window;
        self.moved = true;
        self.placed = false;
        let result = self.place(registry, display);
        match result {
            Ok(()) => {
                self.placed = true;
                Ok(())
            }
            Err(Code::NotActive) => Ok(()),
            Err(error) => {
                tracing::warn!(
                    window_id = window.id.0,
                    ?error,
                    "could not move app view window"
                );
                Err(error)
            }
        }
    }

    fn place(&mut self, registry: &Registry, display: &VirtualDisplay) -> Outcome<()> {
        let window = self.original.window;
        let normal = native::exit_special(window).map_err(window_error)?;
        let mut original = self.original;
        let placement = original.placement.as_mut().expect("saved app placement");
        if placement.mode == WindowMode::Fullscreen
            && placement.normal_bounds.is_none()
            && self.matched.is_none()
        {
            let origin = original.display.expect("saved app display");
            let layout = DisplayArrangement::capture().map_err(display_error)?;
            let live = layout
                .displays()
                .iter()
                .find(|(id, _)| *id == origin.id)
                .map(|(_, area)| *area);
            let (x, y) = live.map_or((origin.x, origin.y), |area| {
                (f64::from(area.x), f64::from(area.y))
            });
            placement.normal_bounds = Some(LogicalRect {
                x: normal.x - x,
                y: normal.y - y,
                ..normal
            });
            registry.journal.write(&original).map_err(journal_error)?;
            self.original = original;
        }
        let area = as_logical(display.bounds().map_err(display_error)?);
        let (actual, _) = native::move_and_resize(window, area).map_err(window_error)?;
        // Some applications impose a minimum or maximum frame size. Require the window to land on the screen.
        let title_x = actual.x + actual.width.min(area.width) / 2.0;
        let title_y = actual.y + actual.height.min(24.0) / 2.0;
        if !(area.x..area.x + area.width).contains(&title_x)
            || !(area.y..area.y + area.height).contains(&title_y)
        {
            return Err(Code::MoveFailed);
        }
        if !same_rect(actual, area) {
            tracing::debug!(
                window_id = window.id.0,
                ?actual,
                ?area,
                "app view window constrained its frame"
            );
        }
        Ok(())
    }

    pub(super) fn restore(
        self,
        registry: &Registry,
        layout: &[(u32, Rect)],
        primary: Rect,
        restore: impl FnOnce(Window, Placement) -> kd_a11y::Result<()>,
    ) -> Outcome<Option<Record>> {
        let mut record = self.original;
        let matched = self.matched.and_then(|(screen, placement)| {
            let rect = layout.iter().find(|(id, _)| *id == screen.display())?.1;
            Some((screen, place_on_display(placement, as_logical(rect), true)))
        });
        let destination = matched
            .as_ref()
            .map(|(_, placement)| *placement)
            .unwrap_or_else(|| {
                app_view_restore_placement(
                    record,
                    record.placement.expect("saved app placement"),
                    layout,
                    primary,
                )
            });
        let result = if self.moved {
            restore(record.window, destination)
        } else {
            Ok(())
        };
        let (owner, outcome) = match result {
            Ok(()) if matched.is_some() => (matched.map(|(screen, _)| screen), Ok(None)),
            Ok(()) => (None, Ok(Some(record))),
            Err(kd_a11y::Error::WindowNotFound) => {
                record.zoom = 0;
                (None, Ok(Some(record)))
            }
            Err(error) => (None, Err(window_error(error))),
        };
        // Retain ownership for records the caller still has to clear after display teardown.
        if !matches!(outcome, Ok(Some(_))) {
            registry.release_app_view(record.window, owner);
        }
        outcome
    }
}

fn window_display(bounds: LogicalRect, layout: &[(u32, Rect)]) -> Outcome<(u32, LogicalRect)> {
    let area = containing_area(bounds, layout.iter().map(|(_, rect)| as_logical(*rect)))
        .ok_or(Code::MoveFailed)?;
    let (id, _) = layout
        .iter()
        .find(|(_, rect)| same_rect(area, as_logical(*rect)))
        .ok_or(Code::MoveFailed)?;
    Ok((*id, area))
}

fn relative(placement: Placement, x: f64, y: f64) -> Placement {
    map_placement(placement, |rect| LogicalRect {
        x: rect.x - x,
        y: rect.y - y,
        ..rect
    })
}

fn restore_geometry(registry: &Registry) -> Outcome<(DisplayArrangement, Rect)> {
    let layout = DisplayArrangement::capture().map_err(display_error)?;
    Ok((layout, physical_primary(registry)?.1))
}

fn physical_primary(registry: &Registry) -> Outcome<(u32, Rect)> {
    let physical = kd_capture::macos_physical_bounds().map_err(display_error)?;
    let matched = registry
        .match_screen
        .lock()
        .expect("match screen")
        .upgrade()
        .filter(|screen| screen.display() != 0);
    matched
        .and_then(|screen| {
            physical
                .iter()
                .find(|(id, _)| *id == screen.original_primary)
        })
        .or_else(|| physical.first())
        .copied()
        .ok_or(Code::MoveFailed)
}

fn new_display(size: MatchWindowSize) -> Outcome<VirtualDisplay> {
    let display = VirtualDisplay::new_app_view(
        (size.width, size.height),
        (size.max_width, size.max_height),
        size.hi_dpi,
    )
    .map_err(display_error)?;
    DisplayArrangement::position_app_views().map_err(display_error)?;
    Ok(display)
}

fn window_error(error: kd_a11y::Error) -> Code {
    tracing::debug!(%error, "app view accessibility operation failed");
    match error {
        kd_a11y::Error::WindowNotFound | kd_a11y::Error::StaleElement => Code::NotActive,
        kd_a11y::Error::PermissionDenied(_) => Code::AccessibilityDenied,
        _ => Code::MoveFailed,
    }
}

fn worker_error(error: impl std::fmt::Display) -> Code {
    tracing::warn!(%error, "app view desktop operation failed");
    Code::CreationFailed
}

fn display_error(error: CaptureError) -> Code {
    tracing::warn!(%error, "app view display operation failed");
    match error {
        CaptureError::Unsupported => Code::Unsupported,
        CaptureError::PermissionDenied => Code::ScreenRecordingDenied,
        _ => Code::CreationFailed,
    }
}

fn journal_error(error: journal::Error) -> Code {
    tracing::warn!(%error, "app view placement journal operation failed");
    Code::MoveFailed
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn terminal_bundle_identifiers_disable_shortcut_mapping_by_default() {
        for identifier in [
            "com.apple.Terminal",
            "com.googlecode.iterm2",
            "com.mitchellh.ghostty",
            "net.kovidgoyal.kitty",
            "org.alacritty",
            "dev.warp.Warp-Stable",
            "com.github.wez.wezterm",
            "dev.warp.warp-stable",
        ] {
            assert!(!default_key_mapping(Some(identifier)), "{identifier}");
        }
        assert!(default_key_mapping(Some("com.example.browser")));
        assert!(default_key_mapping(None));
    }
    use kd_a11y::WindowId;

    const SCREEN: Rect = Rect {
        x: -1400,
        y: 50,
        width: 1400,
        height: 900,
    };
    const MOVED: Rect = Rect {
        x: 1400,
        y: 300,
        ..SCREEN
    };
    const PRIMARY: Rect = Rect {
        x: 0,
        y: 0,
        width: 1200,
        height: 800,
    };
    const FRAME: LogicalRect = LogicalRect {
        x: -1300.0,
        y: 110.0,
        width: 1000.0,
        height: 720.0,
    };

    fn window(id: u64) -> Window {
        Window {
            id: WindowId(id),
            owner: Process {
                pid: 85,
                started: 123,
            },
        }
    }

    fn placement() -> Placement {
        Placement {
            bounds: FRAME,
            normal_bounds: Some(FRAME),
            mode: WindowMode::Fullscreen,
        }
    }

    #[test]
    fn writes_relative_placements_before_moving_and_clears_after_restoration() {
        let root = tempfile::tempdir().unwrap();
        let journal = Arc::new(journal::Journal::new(root.path().into()));
        let registry = Registry::new(journal.clone());
        let mut saved = SavedWindow::save(&registry, window(1), &[(7, SCREEN)], false, |_| {
            Ok(placement())
        })
        .unwrap();
        let record = journal.load(window(1)).unwrap().unwrap();
        assert_eq!(record.app_view, Some(AppViewPlacement::OriginalDisplay));
        assert_eq!(record.display.unwrap().id, 7);
        assert_eq!(record.placement.unwrap().bounds.x, 100.0);
        assert_eq!(record.placement.unwrap().bounds.y, 60.0);
        saved.moved = true;
        let mut restored = saved
            .restore(&registry, &[(7, MOVED)], PRIMARY, |window, actual| {
                assert!(journal.load(window).unwrap().is_some());
                assert_eq!(actual.mode, WindowMode::Fullscreen);
                assert_eq!(
                    actual.bounds,
                    LogicalRect {
                        x: 1500.0,
                        y: 360.0,
                        ..FRAME
                    }
                );
                Ok(())
            })
            .unwrap()
            .unwrap();
        restored.clear_placement(&*journal).unwrap();
        registry.release_app_view(restored.window, None);
        assert!(journal.load(window(1)).unwrap().is_none());
    }

    #[test]
    fn startup_uses_the_saved_screen_or_physical_primary_and_retains_failed_records() {
        let root = tempfile::tempdir().unwrap();
        {
            let registry = Registry::new(Arc::new(journal::Journal::new(root.path().into())));
            for (id, screen, is_new) in [(1, 7, false), (2, 8, false), (3, 7, true), (4, 7, true)] {
                SavedWindow::save(&registry, window(id), &[(screen, SCREEN)], is_new, |_| {
                    Ok(placement())
                })
                .unwrap();
            }
        }
        // Reopening only the durable store simulates losing all in-memory leases.
        let journal = journal::Journal::new(root.path().into());
        assert_eq!(
            journal.load(window(3)).unwrap().unwrap().app_view,
            Some(AppViewPlacement::NewWindow)
        );
        journal::recover(
            &journal,
            |record, placement| {
                let chosen = app_view_restore_placement(record, placement, &[(7, MOVED)], PRIMARY);
                let expected = if record.window == window(1) {
                    (1500.0, 360.0)
                } else {
                    (100.0, 60.0)
                };
                assert_eq!((chosen.bounds.x, chosen.bounds.y), expected);
                assert_eq!(chosen.mode, WindowMode::Fullscreen);
                if record.window == window(4) {
                    Err(kd_a11y::Error::PermissionDenied("macOS accessibility"))
                } else {
                    Ok(())
                }
            },
            |_| Ok(()),
        )
        .unwrap();
        let remaining = journal.records().unwrap();
        assert_eq!(remaining.len(), 1);
        assert_eq!(remaining[0].window, window(4));
    }
}
