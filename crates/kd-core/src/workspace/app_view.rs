use std::{
    fs::File,
    sync::{
        Weak,
        atomic::{AtomicBool, Ordering},
        mpsc,
    },
    thread,
    time::Instant,
};

use async_trait::async_trait;
use kd_a11y::{PermissionStatus, WindowId};
use kd_capture::{
    CaptureError, DesktopApplication, DesktopWindow, DisplayArrangement, DisplayInfo, LogicalPoint,
    MatchRecoveryControls, Rect, VirtualDisplay, WindowTarget,
};
use kd_session::runtime::{
    AppViewBackend, AppViewDisplay, AppViewLease, AppViewReservation, AppViewStartWindows,
    AppViewStatus, AppViewTarget, MatchWindowSize,
};
use tokio::sync::watch;

use super::{
    journal::AppViewPlacement,
    recovery::{EXIT_TIMEOUT, Recovery, exit_for_recovery},
    *,
};
use crate::HostSecuritySettings;

mod activity;
mod choices;
mod stage;
mod windows;

type Outcome<T> = Result<T, AppViewStatus>;
use AppViewStatus as Code;

const WINDOW_WAIT: Duration = Duration::from_secs(10);
const POLL: Duration = Duration::from_millis(300);
const WINDOW_POLL: Duration = Duration::from_millis(20);
const WINDOW_SETTLE: Duration = Duration::from_millis(400);
const AX_RETRY_WAIT: Duration = Duration::from_secs(3);
const AX_RETRY_INTERVAL: Duration = Duration::from_millis(100);
const INITIAL_WORK_AREA_WAIT: Duration = Duration::from_millis(80);
const DEFAULT_STAGE_TOP_INSET: f64 = 32.0;
const MAX_GROWN_SIDE: u32 = 4096;
const RELEASE_WAIT: Duration = Duration::from_secs(3);

pub(crate) struct Backend {
    catalog: Arc<Mutex<Desktop>>,
    desktop_lock: Arc<Mutex<Weak<File>>>,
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
            desktop_lock: Arc::default(),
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

    async fn availability_async(&self) -> Code {
        let security = self.security.clone();
        tokio::task::spawn_blocking(move || availability(&security))
            .await
            .unwrap_or(Code::CreationFailed)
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

    async fn knows_app_async(&self, id: u64) -> bool {
        let catalog = self.catalog.clone();
        tokio::task::spawn_blocking(move || {
            catalog
                .lock()
                .expect("app view catalog")
                .apps
                .contains_key(&id)
        })
        .await
        .unwrap_or(false)
    }

    async fn list_windows(&self, app_id: u64) -> Outcome<wire::AppViewWindowCatalog> {
        let catalog = self.catalog.clone();
        let security = self.security.clone();
        tokio::task::spawn_blocking(move || {
            kd_capture::with_platform_context(|| {
                let status = availability(&security);
                if status != Code::Success {
                    return Err(status);
                }
                let owner = {
                    let mut catalog = catalog.lock().expect("app view catalog");
                    catalog.refresh_apps(&[]);
                    let app = catalog.apps.get(&app_id).ok_or(Code::AppNotFound)?;
                    app.running.first().copied()
                };
                let Some(owner) = owner else {
                    return Ok(wire::AppViewWindowCatalog::default());
                };
                let windows =
                    windows::selectable(owner, &mut windows::WindowClassification::default())?;
                let mut catalog = choices::catalog(
                    owner,
                    &windows,
                    native::can_open_app_window(owner).unwrap_or(false),
                    |_| false,
                );
                choices::add_previews(owner, &mut catalog);
                Ok(catalog)
            })
        })
        .await
        .map_err(worker_error)?
    }

    async fn start(
        &self,
        app_id: u64,
        size: MatchWindowSize,
        seamless: bool,
        selection: AppViewStartWindows,
        stage_limit: Option<(u32, u32)>,
        reservation: AppViewReservation,
    ) -> Outcome<Box<dyn AppViewLease>> {
        let catalog = self.catalog.clone();
        let registry = self.registry.clone();
        let security = self.security.clone();
        let desktop_lock = self.desktop_lock.clone();
        tokio::task::spawn_blocking(move || {
            kd_capture::with_platform_context(|| {
                let started = Instant::now();
                let status = availability(&security);
                if status != Code::Success {
                    return Err(status);
                }
                // Keep the cross-process lock until the last lease of this session is restored.
                let lock = {
                    let mut held = desktop_lock.lock().expect("app view desktop lock");
                    if let Some(lock) = held.upgrade() {
                        lock
                    } else {
                        let directory = crate::default_data_dir(false).map_err(worker_error)?;
                        std::fs::create_dir_all(&directory).map_err(worker_error)?;
                        let lock = match_window::lock_desktop(&directory.join("app-view.lock"))
                            .map_err(|status| match status {
                                wire::VirtualDisplayStatus::Occupied => Code::Occupied,
                                _ => Code::CreationFailed,
                            })?;
                        let lock = Arc::new(lock);
                        *held = Arc::downgrade(&lock);
                        lock
                    }
                };
                let (key, path, fallback_name, map_keys, launch, icon) = {
                    let catalog = catalog.lock().expect("app view catalog");
                    let app = catalog.apps.get(&app_id).ok_or(Code::AppNotFound)?;
                    (
                        app.key(),
                        app.path.clone(),
                        app.name.clone(),
                        default_key_mapping(app.identifier.as_deref()),
                        catalog.launch,
                        if seamless {
                            registry.icon(&app.path, app.executable.as_deref())
                        } else {
                            Vec::new()
                        },
                    )
                };
                let running_app = native::running_app_at(&key);
                let mut process = running_app.as_ref().map(|app| app.process);
                let name = running_app.map_or(fallback_name, |app| bounded(app.name));
                let was_running = process.is_some();
                if !was_running {
                    if matches!(selection, AppViewStartWindows::Existing(_)) {
                        return Err(Code::WindowNotFound);
                    }
                    if !path.is_absolute() || !path.is_dir() {
                        return Err(Code::AppNotFound);
                    }
                    launch(&path).map_err(|error| {
                        tracing::warn!(%error, "could not launch app view application");
                        Code::LaunchFailed
                    })?;
                }
                let selection = match selection {
                    AppViewStartWindows::New if !was_running => AppViewStartWindows::Frontmost,
                    selection => selection,
                };
                let selective = !matches!(selection, AppViewStartWindows::WholeApplication);
                let new_window = matches!(selection, AppViewStartWindows::New);
                let app_ready = Instant::now();
                let mut window_classification = windows::WindowClassification::default();
                let initial = if new_window {
                    Vec::new()
                } else {
                    wait_for_windows(
                        was_running,
                        &mut process,
                        &key,
                        &security,
                        seamless,
                        &mut window_classification,
                        &selection,
                    )?
                };
                let windows_ready = Instant::now();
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
                    window_updates: seamless.then(Arc::default),
                    stage: stage_limit.map(stage::Placement::new),
                    growth: StageGrowth::default(),
                    choices: selective.then(choices::WindowChoices::new),
                    ax_windows: Vec::new(),
                    window_classification,
                };
                desktop.activate(size, initial, selection, &security)?;
                let activated = Instant::now();
                let primary = physical_primary(&desktop.registry)
                    .map(|(id, _)| id)
                    .or_else(|_| {
                        DisplayArrangement::capture()
                            .map(|layout| layout.displays()[0].0)
                            .map_err(display_error)
                    })?;
                let display_id = desktop.target().display;
                let lease = Lease::new(desktop, primary, map_keys, icon)?;
                tracing::debug!(
                    display_id,
                    pid = process.pid,
                    app_ms = (app_ready - started).as_millis(),
                    enumerate_ms = (windows_ready - app_ready).as_millis(),
                    activate_ms = (activated - windows_ready).as_millis(),
                    lease_ms = activated.elapsed().as_millis(),
                    "prepared application view desktop"
                );
                Ok(Box::new(lease) as Box<dyn AppViewLease>)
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

    fn initial_desktop_windows(&self) -> kd_capture::Result<Vec<DesktopWindow>> {
        kd_capture::with_platform_context(kd_capture::macos_all_desktop_windows)
    }

    async fn app_view_window_baseline(&self) -> kd_capture::Result<Vec<DesktopWindow>> {
        tokio::task::spawn_blocking(|| {
            kd_capture::with_platform_context(kd_capture::macos_all_desktop_windows)
        })
        .await
        .map_err(|error| kd_capture::CaptureError::Platform(error.to_string()))?
    }

    fn application_at_position(&self, point: LogicalPoint) -> Option<DesktopApplication> {
        let (pid, name) = native::application_at_position(point.x, point.y)?;
        Some(DesktopApplication { pid, name })
    }

    fn foreground(&self) -> Option<DesktopApplication> {
        kd_capture::with_platform_context(kd_capture::macos_foreground_application)
    }

    fn keyboard_focus(&self) -> Option<DesktopApplication> {
        let (pid, name) = native::keyboard_focus_application()?;
        Some(DesktopApplication { pid, name })
    }

    fn activate(&self, pid: u32) -> bool {
        kd_capture::with_platform_context(|| kd_capture::macos_activate_application(pid))
    }

    fn activate_target(&self, target: &AppViewTarget, deadline: Instant) -> bool {
        app_process(target).is_some_and(|process| {
            kd_capture::with_platform_context(|| {
                native::activate_application(process, None, deadline).is_ok()
            })
        })
    }

    fn window_display(&self, window: &DesktopWindow) -> Option<String> {
        kd_capture::with_platform_context(|| kd_capture::macos_window_display(window))
    }

    fn window_frame(&self, target: &AppViewTarget, id: u64) -> Option<(LogicalPoint, (f64, f64))> {
        kd_capture::with_platform_context(|| {
            let frame = native::rect(app_window(target, id)?).ok()?;
            Some((
                LogicalPoint {
                    x: frame.x,
                    y: frame.y,
                },
                (frame.width, frame.height),
            ))
        })
    }

    fn restore_window_origin(&self, target: &AppViewTarget, id: u64, origin: LogicalPoint) {
        if let Some(window) = app_window(target, id)
            && let Err(error) = kd_capture::with_platform_context(|| {
                native::move_window(window, origin.x, origin.y)
            })
        {
            tracing::warn!(%error, window_id = id, "could not reset app view window origin");
        }
    }

    fn native_drag(&self, target: &AppViewTarget, id: u64, point: LogicalPoint) -> bool {
        app_window(target, id)
            .is_some_and(|window| native::native_titlebar(window, point.x, point.y))
    }

    fn raise_app_window(&self, target: &AppViewTarget, id: u64, deadline: Instant) -> bool {
        app_window(target, id).is_some_and(|window| {
            kd_capture::with_platform_context(|| {
                native::activate_application(window.owner, Some(window.id), deadline).is_ok()
            })
        })
    }
}

fn app_process(target: &AppViewTarget) -> Option<Process> {
    Some(Process {
        pid: target.pid,
        started: target.process_started?,
    })
}

fn app_window(target: &AppViewTarget, id: u64) -> Option<Window> {
    Some(Window {
        id: WindowId(id),
        owner: app_process(target)?,
    })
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
    seamless: bool,
    window_classification: &mut windows::WindowClassification,
    selection: &AppViewStartWindows,
) -> Outcome<Vec<native::AppWindow>> {
    let deadline = Instant::now() + WINDOW_WAIT;
    let mut requested_window = false;
    loop {
        let status = availability(security);
        if status != Code::Success {
            return Err(status);
        }
        if process.is_none() {
            *process = native::running_app_at(key).map(|app| app.process);
        }
        if let Some(owner) = *process {
            if !running(owner) {
                return Err(Code::NoWindow);
            }
            let windows = if matches!(selection, AppViewStartWindows::WholeApplication) {
                windows::top_level(owner, seamless, window_classification, None)
            } else {
                windows::selectable(owner, window_classification)
            };
            match windows {
                Ok(windows) if !windows.is_empty() => return Ok(windows),
                Ok(_) if matches!(selection, AppViewStartWindows::Existing(_)) => {
                    return Err(Code::WindowNotFound);
                }
                Ok(_) if was_running && !requested_window => {
                    requested_window = true;
                    if let Err(error) = native::new_window(owner, None) {
                        tracing::debug!(%error, "app view is waiting for a new window");
                    }
                }
                Err(Code::AccessibilityDenied) => return Err(Code::AccessibilityDenied),
                Err(status) => {
                    tracing::debug!(?status, "app view is waiting for top-level windows")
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
    match native::process(process.pid) {
        Ok(current) => current == process,
        // AppKit can briefly miss a live process under load; only a vanished pid ends the view.
        Err(_) => pid_exists(process.pid),
    }
}

fn pid_exists(pid: u32) -> bool {
    let Ok(pid) = libc::pid_t::try_from(pid) else {
        return false;
    };
    // SAFETY: Signal 0 only checks whether the process exists; nothing is delivered.
    let status = unsafe { libc::kill(pid, 0) };
    status == 0 || std::io::Error::last_os_error().raw_os_error() == Some(libc::EPERM)
}

struct Lease {
    desktop: Arc<Recovery<DesktopApp, MatchRecoveryControls, Code>>,
    target: AppViewTarget,
    map_keys: bool,
    stop: Option<mpsc::Sender<()>>,
    exited: watch::Receiver<bool>,
    windows: Option<Arc<windows::WindowUpdates>>,
    growth: watch::Receiver<Option<MatchWindowSize>>,
    window_catalog: Option<watch::Receiver<wire::AppViewWindowCatalog>>,
    discovery: Option<Arc<choices::WindowDiscovery>>,
    popup_wake: Option<mpsc::SyncSender<()>>,
    icon: Vec<u8>,
    caret_dirty: Arc<AtomicBool>,
}

impl Lease {
    fn new(desktop: DesktopApp, primary: u32, map_keys: bool, icon: Vec<u8>) -> Outcome<Self> {
        let target = desktop.target();
        let app_name = target.app_name.clone();
        let process = desktop.process;
        let windows = desktop.window_updates.clone();
        let growth = desktop.growth.pending.subscribe();
        let window_catalog = desktop
            .choices
            .as_ref()
            .map(|choices| choices.catalog.subscribe());
        let discovery = desktop
            .choices
            .as_ref()
            .map(|choices| choices.discovery.clone());
        let selective = discovery.is_some();
        let seamless = windows.is_some();
        let desktop = Recovery::start(
            desktop,
            primary,
            move |primary, action| MatchRecoveryControls::show_app_view(primary, app_name, action),
            |mut desktop| kd_capture::with_platform_context(|| desktop.finish()),
            Code::NotActive,
            EXIT_TIMEOUT,
            Arc::new(exit_for_recovery),
        );
        let popup_wake = windows
            .as_ref()
            .map(|updates| updates.start_probe(process.pid))
            .transpose()
            .map_err(|error| {
                let _ = desktop.restore();
                worker_error(error)
            })?;
        let observed = Arc::downgrade(&desktop);
        let (stop, stopped) = mpsc::channel::<()>();
        let caret_dirty = Arc::new(AtomicBool::new(true));
        let observed_caret = caret_dirty.clone();
        let (exited, app_exited) = watch::channel(false);
        thread::Builder::new()
            .name("app-view.windows".into())
            .spawn(move || {
                let hardware_input = selective.then(kd_a11y::InputMonitor::start)
                    .and_then(Result::ok);
                let mut observer = {
                    match native::AppWindowObserver::with_caret(process, Some(observed_caret)) {
                        Ok(observer) => Some(observer),
                        Err(error) => {
                            tracing::info!(pid = process.pid, %error, "app view AX observer failed");
                            tracing::info!(pid = process.pid, "app view is polling for window changes");
                            None
                        }
                    }
                };
                // The initial inventory has just been published. Let native notifications
                // drive changes until the first periodic recheck.
                let initial_recheck = Instant::now() + POLL;
                let mut next_ax = initial_recheck;
                let mut next_offscreen = next_ax;
                loop {
                    let notified = if let Some(watcher) = &observer {
                        match watcher.wait(WINDOW_POLL) {
                            Ok(notified) => notified,
                            Err(_) => {
                                observer = None;
                                tracing::info!(pid = process.pid, "app view is polling for window changes");
                                false
                            }
                        }
                    } else {
                        let interval = if seamless { WINDOW_POLL } else { POLL };
                        if !matches!(
                            stopped.recv_timeout(interval),
                            Err(mpsc::RecvTimeoutError::Timeout)
                        ) {
                            break;
                        }
                        false
                    };
                    if !matches!(stopped.try_recv(), Err(mpsc::TryRecvError::Empty)) {
                        break;
                    }
                    let Some(desktop) = observed.upgrade() else {
                        break;
                    };
                    if kd_capture::macos_screen_locked() == Some(true) {
                        next_ax = Instant::now();
                        continue;
                    }
                    let now = Instant::now();
                    if !notified && now < initial_recheck {
                        continue;
                    }
                    let refresh_ax = notified || now >= next_ax;
                    let recheck_offscreen = now >= next_offscreen;
                    if refresh_ax && !kd_capture::with_platform_context(|| running(process)) {
                        exited.send_replace(true);
                        break;
                    }
                    if refresh_ax {
                        next_ax = Instant::now() + POLL;
                    }
                    if recheck_offscreen {
                        next_offscreen = now + POLL;
                    }
                    match desktop.with_desktop(|desktop| {
                        kd_capture::with_platform_context(|| {
                            if refresh_ax && let Some(observer) = &observer {
                                observer.invalidate_chrome(&mut desktop.window_classification.accessibility);
                            }
                            if seamless || selective {
                                desktop.scan_windows(refresh_ax, recheck_offscreen, hardware_input.as_ref())
                            } else if refresh_ax {
                                desktop.check_windows(false)
                            } else {
                                Ok(())
                            }
                        })
                    }) {
                        Ok(()) => {}
                        Err(Code::NotActive) if desktop.started() => break,
                        Err(status) => tracing::debug!(?status, "app view window scan will retry"),
                    }
                    if refresh_ax && let Some(observer) = &observer {
                        observer.sync();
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
            windows,
            growth,
            window_catalog,
            discovery,
            popup_wake,
            icon,
            caret_dirty,
        })
    }
}

impl AppViewLease for Lease {
    fn activity_reader(&self) -> Option<kd_session::runtime::AppViewActivityRead> {
        activity::activity_reader(self)
    }

    fn caret_reader(&self, force: bool) -> Option<kd_session::runtime::AppViewCaretRead> {
        if !self.caret_dirty.swap(false, Ordering::AcqRel) && !force {
            return None;
        }
        let owner = app_process(&self.target)?;
        Some(Box::new(move || {
            let caret = native::app_caret(owner)?;
            Some(kd_session::runtime::AppViewScreenCaret {
                window_id: caret.window_id,
                origin: LogicalPoint {
                    x: caret.bounds.x,
                    y: caret.bounds.y,
                },
                size: (caret.bounds.width, caret.bounds.height),
            })
        }))
    }

    fn target(&self) -> AppViewTarget {
        AppViewTarget {
            display: self.target.display,
            pid: self.target.pid,
            process_started: self.target.process_started,
            app_name: self.target.app_name.clone(),
        }
    }

    fn resize(&mut self, size: MatchWindowSize) -> Outcome<()> {
        self.target = self.desktop.with_desktop(|desktop| {
            kd_capture::with_platform_context(|| desktop.resize(size))?;
            Ok(desktop.target())
        })?;
        self.caret_dirty.store(true, Ordering::Release);
        Ok(())
    }

    fn pending_stage_growth(&self) -> Option<MatchWindowSize> {
        *self.growth.borrow()
    }

    fn recover_stage_growth(&mut self, size: MatchWindowSize) -> Outcome<()> {
        self.target = self.desktop.with_desktop(|desktop| {
            kd_capture::with_platform_context(|| desktop.recover_stage_growth(size))?;
            Ok(desktop.target())
        })?;
        self.caret_dirty.store(true, Ordering::Release);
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

    fn window_changes(&self) -> Option<watch::Receiver<Vec<wire::AppViewWindow>>> {
        Some(self.windows.as_ref()?.windows.subscribe())
    }

    fn window_catalog_changes(&self) -> Option<watch::Receiver<wire::AppViewWindowCatalog>> {
        self.window_catalog.clone()
    }

    fn open_windows(&mut self, windows: AppViewStartWindows) -> Outcome<()> {
        self.desktop.with_desktop(|desktop| {
            kd_capture::with_platform_context(|| desktop.open_windows(windows))
        })
    }

    fn remote_window_input(&self) {
        if let Some(discovery) = &self.discovery
            && let Some(owner) = app_process(&self.target)
        {
            kd_capture::with_platform_context(|| discovery.record(owner));
        }
    }

    fn window_clicked(
        &self,
        window_id: u64,
        stage: &kd_capture::DisplayInfo,
        injected_at: Instant,
    ) {
        if let Some(updates) = &self.windows
            && let Some(wake) = &self.popup_wake
        {
            updates.clicked(window_id, stage, injected_at);
            let _ = wake.try_send(());
        }
    }

    fn icon_png(&self) -> Vec<u8> {
        self.icon.clone()
    }

    fn operate_window(&mut self, operation: wire::AppViewWindowOperation) -> Outcome<()> {
        self.desktop.with_desktop(|desktop| {
            kd_capture::with_platform_context(|| desktop.operate_window(operation))
        })
    }

    fn restore(&mut self) -> Outcome<()> {
        self.stop.take();
        self.popup_wake.take();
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
    _desktop_lock: Arc<File>,
    reservation: AppViewReservation,
    process: Process,
    name: String,
    display: Option<VirtualDisplay>,
    replacement: Option<VirtualDisplay>,
    windows: HashMap<Window, SavedWindow>,
    window_updates: Option<Arc<windows::WindowUpdates>>,
    stage: Option<stage::Placement>,
    growth: StageGrowth,
    choices: Option<choices::WindowChoices>,
    ax_windows: Vec<native::AppWindow>,
    window_classification: windows::WindowClassification,
}

#[derive(Default)]
struct StageGrowth {
    pending: watch::Sender<Option<MatchWindowSize>>,
    failed: Option<MatchWindowSize>,
}

#[derive(Clone, Copy)]
struct PlacementArea {
    bounds: LogicalRect,
    usable: Option<LogicalRect>,
    /// Resize windows to the usable area instead of keeping their own size inside it.
    fill: bool,
}

impl PlacementArea {
    fn read(display: &VirtualDisplay, seamless: bool) -> Outcome<Self> {
        Self::read_with_work_area(display, seamless, |display, _| display.work_area())
    }

    /// The usable area of a single display, below its menu bar.
    fn fill(display: &VirtualDisplay) -> Outcome<Self> {
        Ok(Self {
            fill: true,
            ..Self::read(display, true)?
        })
    }

    fn read_with_work_area(
        display: &VirtualDisplay,
        seamless: bool,
        work_area: impl FnOnce(&VirtualDisplay, LogicalRect) -> kd_capture::Result<Option<Rect>>,
    ) -> Outcome<Self> {
        let bounds = as_logical(display.bounds().map_err(display_error)?);
        if !seamless {
            return Ok(Self {
                bounds,
                usable: None,
                fill: true,
            });
        }
        let display_id = display.id();
        let usable = match work_area(display, bounds) {
            Ok(area) => area.map(as_logical),
            Err(error) => {
                tracing::debug!(display_id, %error, "app view could not read stage work area");
                None
            }
        };
        Ok(Self::seamless(bounds, usable))
    }

    fn seamless(bounds: LogicalRect, usable: Option<LogicalRect>) -> Self {
        let usable = usable
            .filter(|&area| windows::frame_fits(area, bounds))
            .unwrap_or_else(|| {
                // AppKit may not list the new display until its screen inventory updates.
                let inset = DEFAULT_STAGE_TOP_INSET.min((bounds.height - 1.0).max(0.0));
                LogicalRect {
                    y: bounds.y + inset,
                    height: bounds.height - inset,
                    ..bounds
                }
            });
        Self {
            bounds,
            usable: Some(usable),
            fill: false,
        }
    }

    fn work_area(self) -> LogicalRect {
        self.usable.unwrap_or(self.bounds)
    }

    fn pixels_for_content(self, (width, height): (f64, f64), scale: f64) -> (u32, u32) {
        let usable = self.work_area();
        (
            window_pixels(width + self.bounds.width - usable.width, scale),
            window_pixels(height + self.bounds.height - usable.height, scale),
        )
    }

    /// Pixels needed to fit `content`, keeping the shape the controller chose for the display.
    fn grown_pixels(self, content: (f64, f64), scale: f64) -> Option<(u32, u32)> {
        let usable = self.work_area();
        // Applications round their frames to whole points.
        if content.0 <= usable.width + 1.0 && content.1 <= usable.height + 1.0 {
            return None;
        }
        let width = content.0 + self.bounds.width - usable.width;
        let height = content.1 + self.bounds.height - usable.height;
        let factor = (width / self.bounds.width).max(height / self.bounds.height);
        let grown = |points: f64| window_pixels(points * factor, scale).min(MAX_GROWN_SIDE);
        Some((grown(self.bounds.width), grown(self.bounds.height)))
    }
}

pub(super) struct RestoreGeometry {
    pub(super) displays: Vec<(u32, Rect)>,
    pub(super) physical: Vec<(u32, Rect)>,
}

pub(super) struct SavedWindow {
    original: Record,
    matched: Option<(Arc<MatchScreen>, Placement)>,
    pub(super) moved: bool,
    minimized: bool,
    // Keep retrying a journaled window if its first move failed halfway through.
    placed: bool,
}

impl DesktopApp {
    fn target(&self) -> AppViewTarget {
        AppViewTarget {
            display: self.display.as_ref().expect("active app display").id(),
            pid: self.process.pid,
            process_started: Some(self.process.started),
            app_name: self.name.clone(),
        }
    }

    fn activate(
        &mut self,
        mut size: MatchWindowSize,
        windows: Vec<native::AppWindow>,
        selection: AppViewStartWindows,
        security: &watch::Receiver<HostSecuritySettings>,
    ) -> Outcome<()> {
        let started = Instant::now();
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
        let seamless = self.window_updates.is_some();
        let create = matches!(selection, AppViewStartWindows::New);
        let explicit = matches!(selection, AppViewStartWindows::Existing(_));
        let windows = if create {
            windows::selectable(self.process, &mut self.window_classification).unwrap_or_else(
                |status| {
                    tracing::debug!(
                        ?status,
                        "could not snapshot existing windows before opening a new one"
                    );
                    Vec::new()
                },
            )
        } else {
            windows
        };
        let existing = windows
            .iter()
            .filter(|item| !item.minimized)
            .map(|item| item.window.id.0)
            .collect::<Vec<_>>();
        let selectable = (self.choices.is_some() && !create).then(|| windows.clone());
        let initial = choices::initial(windows, selection)?;
        let unselected: Vec<_> = existing
            .into_iter()
            .filter(|&id| !initial.iter().any(|item| item.window.id.0 == id))
            .collect();
        let originals: Vec<_> = if unselected.is_empty() {
            Vec::new()
        } else {
            kd_capture::macos_desktop_windows()
                .map_err(display_error)?
                .into_iter()
                .filter(|window| {
                    window.owner.pid == self.process.pid && unselected.contains(&window.id)
                })
                .map(|window| (window.id, windows::frame(&window)))
                .collect()
        };
        let retry_until = seamless.then(|| Instant::now() + AX_RETRY_WAIT);
        let mut initial_geometry = Vec::new();
        for item in &initial {
            let window = item.window;
            match SavedWindow::save(
                &registry,
                window,
                layout.displays(),
                false,
                item.minimized,
                |window| {
                    retry_ax(retry_until, || {
                        let geometry = native::WindowGeometry::resolve(window)?;
                        let placement = geometry.placement()?;
                        if seamless && !item.minimized && placement.mode == WindowMode::Normal {
                            initial_geometry.push((window, geometry, placement.bounds));
                        }
                        Ok(placement)
                    }).inspect_err(|error| {
                    if !matches!(error, kd_a11y::Error::WindowNotFound | kd_a11y::Error::StaleElement) {
                        tracing::warn!(window_id = window.id.0, pid = window.owner.pid, %error, "could not save app view window before placement");
                    }
                })
                },
            ) {
                Ok(saved) => {
                    self.windows.insert(window, saved);
                }
                Err(Code::NotActive) if !explicit => {}
                Err(error) => return Err(error),
            }
        }
        if self.windows.is_empty() && !create {
            return Err(Code::NoWindow);
        }
        if let Some(stage) = &self.stage {
            stage.limit_mode(&mut size);
        }
        let mut largest = (0.0_f64, 0.0_f64);
        if seamless {
            let scale = if size.hi_dpi { 2.0 } else { 1.0 };
            for frame in self
                .windows
                .values()
                .filter_map(|saved| saved.original.placement)
            {
                largest.0 = largest.0.max(frame.bounds.width);
                largest.1 = largest.1.max(frame.bounds.height);
            }
            size.width = size
                .width
                .max(window_pixels(largest.0, scale))
                .min(size.max_width & !1);
            size.height = size
                .height
                .max(window_pixels(largest.1, scale))
                .min(size.max_height & !1);
        }
        let saved = Instant::now();
        self.display = Some(new_display(&registry, size)?);
        let created = Instant::now();
        let single = self.single_display();
        let display = self.display.as_mut().expect("app display created");
        if self.choices.is_some() {
            display.select_app_view_windows(self.windows.keys().map(|window| window.id.0));
        }
        display.prepare_app_view_capture();
        let capture_prepared = Instant::now();
        let tiled = self.stage.is_some();
        let mut area =
            PlacementArea::read_with_work_area(display, seamless || single, |display, bounds| {
                let safe = PlacementArea::seamless(bounds, None).work_area();
                // A normal window with room on its own stage can be moved using the
                // Quartz bounds immediately. Tiling and near-full-size windows need the
                // measured work area to account for the menu bar and Dock.
                if !tiled
                    && initial_geometry.len() == 1
                    && largest.0 <= safe.width
                    && largest.1 <= safe.height
                {
                    Ok(None)
                } else {
                    display.work_area_with_timeout(INITIAL_WORK_AREA_WAIT)
                }
            })?;
        area.fill |= single;
        let area = if seamless {
            grow_stage_display(display, area, largest, &mut self.growth)?
        } else {
            area
        };
        let display_id = display.id();
        let scale = display.scale_factor();
        let area_read = Instant::now();
        let placed = self.place_initial_windows(area, scale, initial_geometry)?;
        if create {
            let window = self.create_window()?;
            self.add_windows(vec![window], true)?;
        }
        self.grow_to_content()?;
        if explicit && self.windows.values().any(|saved| !saved.placed) {
            return Err(Code::WindowNotFound);
        }
        if (seamless || self.choices.is_some()) && !self.windows.values().any(|saved| saved.placed)
        {
            return Err(Code::NoWindow);
        }
        tracing::info!(
            display_id,
            pid = self.process.pid,
            windows = self.windows.len(),
            stage = ?area.bounds,
            work_area = ?area.usable,
            save_ms = (saved - started).as_millis(),
            create_ms = (created - saved).as_millis(),
            area_ms = (area_read - created).as_millis(),
            work_area_ms = (area_read - capture_prepared).as_millis(),
            prefetch_ms = (capture_prepared - created).as_millis(),
            place_ms = area_read.elapsed().as_millis(),
            "app view display created"
        );
        self.ax_windows = initial;
        if seamless || self.choices.is_some() {
            let (mut quartz, started, mut observed) = if let Some(placed) = placed {
                placed
            } else {
                let started = Instant::now();
                let quartz = kd_capture::macos_desktop_windows().map_err(display_error)?;
                (quartz, started, Instant::now())
            };
            if !originals.is_empty()
                && self.restore_unselected_after_creation(&originals, &quartz)?
            {
                quartz = kd_capture::macos_desktop_windows().map_err(display_error)?;
                observed = Instant::now();
            }
            if self.choices.is_some() {
                self.window_classification.live_windows(
                    None,
                    &quartz,
                    self.process.pid,
                    true,
                    windows::all_windows,
                )?;
                // Existing windows were already enumerated through AX before the move.
                // Match that inventory against current Quartz frames while the app redraws.
                self.ax_windows = if let Some(selectable) = selectable {
                    self.window_classification.selectable_from_snapshot(
                        self.process,
                        selectable,
                        &quartz,
                    )
                } else {
                    self.window_classification.selectable(
                        self.process,
                        &quartz,
                        Some(Instant::now() + AX_RETRY_WAIT),
                    )?
                };
                // Publish the known windows before querying the application's menu.
                // The observer refreshes the menu capability with the next catalog scan.
                self.publish_choices(false);
            }
            if seamless {
                self.publish_window_frames(&quartz, true, (started, observed))?;
            }
            tracing::debug!(
                display_id,
                quartz_ms = (observed - started).as_millis(),
                publish_ms = observed.elapsed().as_millis(),
                "published initial application view window inventory"
            );
        }
        Ok(())
    }

    fn place_initial_windows(
        &mut self,
        area: PlacementArea,
        scale: f64,
        geometry: Vec<(Window, native::WindowGeometry, LogicalRect)>,
    ) -> Outcome<Option<(Vec<DesktopWindow>, Instant, Instant)>> {
        let deadline = Instant::now() + AX_RETRY_WAIT;
        let tiled = self.stage.is_some();
        let single = self.windows.len() == 1 && !tiled;
        if let Some(usable) = area.usable {
            let fitting = geometry
                .into_iter()
                .filter(|(_, _, frame)| {
                    frame.width <= usable.width && frame.height <= usable.height
                })
                .collect::<Vec<_>>();
            let tiles = self.stage.as_ref().map(|_| {
                stage::initial_tiles(
                    usable,
                    scale,
                    fitting
                        .iter()
                        .map(|(window, _, frame)| (window.id.0, *frame)),
                )
            });
            let mut pending = fitting
                .into_iter()
                .map(|(window, geometry, frame)| {
                    let (x, y) = tiles
                        .as_ref()
                        .and_then(|tiles| tiles.get(&window.id.0).copied())
                        .unwrap_or((usable.x, usable.y));
                    self.windows
                        .get_mut(&window)
                        .expect("saved app window")
                        .moved = true;
                    (window, geometry, LogicalRect { x, y, ..frame }, None)
                })
                .collect::<Vec<_>>();
            // When WindowServer has not moved a normal window yet, try again with
            // its resolved AX element before rereading fullscreen state and geometry.
            for attempt in 1..=2 {
                if pending.is_empty() || Instant::now() >= deadline {
                    break;
                }
                let sending = Instant::now();
                pending.retain_mut(|(window, geometry, wanted, previous)| {
                    *previous = None;
                    match geometry.request_frame(*wanted, true) {
                        Ok(()) | Err(kd_a11y::Error::CannotComplete) => true,
                        Err(error) => {
                            tracing::debug!(window_id = window.id.0, %error, "initial app view move needs a fresh window element");
                            false
                        }
                    }
                });
                tracing::debug!(
                    attempt,
                    requested = pending.len(),
                    send_ms = sending.elapsed().as_millis(),
                    "requested initial app view window positions"
                );
                let check_until = (Instant::now() + AX_RETRY_INTERVAL).min(deadline);
                while !pending.is_empty() {
                    if single && let Some((window, _, _, previous)) = pending.first_mut() {
                        // Confirm the window by ID before reading the whole desktop for publication.
                        // A target moving across displays can stay outside the stage for several polls.
                        let target = WindowTarget {
                            id: window.id.0,
                            owner_pid: window.owner.pid,
                        };
                        if let Ok(actual) = kd_capture::macos_visible_window(target) {
                            *previous = actual.as_ref().map(windows::frame);
                            let fits = previous
                                .is_some_and(|frame| windows::frame_fits(frame, area.bounds));
                            let remaining = check_until.saturating_duration_since(Instant::now());
                            if !fits && !remaining.is_zero() {
                                thread::sleep(remaining.min(WINDOW_POLL));
                                continue;
                            }
                        }
                    }
                    let observed_from = Instant::now();
                    let quartz = kd_capture::macos_desktop_windows().map_err(display_error)?;
                    let now = Instant::now();
                    pending.retain_mut(|(window, _, wanted, previous)| {
                        let actual = quartz
                            .iter()
                            .find(|surface| surface.id == window.id.0 && surface.owner.pid == window.owner.pid)
                            .map(windows::frame);
                        let fits = actual.is_some_and(|frame| windows::frame_fits(frame, area.bounds));
                        let settled = actual == *previous
                            && (!tiled || actual.is_some_and(|frame| same_rect(frame, *wanted)));
                        if fits && (settled || now >= check_until) {
                            self.windows.get_mut(window).expect("saved app window").placed = true;
                            tracing::debug!(window_id = window.id.0, ?actual, ?wanted, stage = ?area.bounds, "app view window is ready for capture");
                            return false;
                        }
                        *previous = actual;
                        true
                    });
                    if pending.is_empty() && self.windows.values().all(|saved| saved.placed) {
                        return Ok(Some((quartz, observed_from, now)));
                    }
                    if now >= check_until || pending.is_empty() {
                        break;
                    }
                    thread::sleep((check_until - now).min(WINDOW_POLL));
                }
            }
        }
        for saved in self.windows.values_mut().filter(|saved| !saved.placed) {
            saved.move_to(&self.registry, area, Some(deadline))?;
        }
        Ok(None)
    }

    fn restore_unselected_after_creation(
        &self,
        originals: &[(u64, LogicalRect)],
        quartz: &[DesktopWindow],
    ) -> Outcome<bool> {
        let stage = as_logical(
            self.display
                .as_ref()
                .ok_or(Code::NotActive)?
                .bounds()
                .map_err(display_error)?,
        );
        let mut moved = false;
        let deadline = Some(Instant::now() + AX_RETRY_WAIT);
        for &(id, original) in originals {
            let Some(actual) = quartz
                .iter()
                .find(|window| window.id == id && window.owner.pid == self.process.pid)
                .map(windows::frame)
            else {
                continue;
            };
            if !windows::frame_fits(actual, stage) || windows::frame_fits(original, stage) {
                continue;
            }
            // Reconnecting a display can make WindowServer move windows back to it,
            // even when the controller selected other windows or requested a new one.
            let window = Window {
                id: WindowId(id),
                owner: self.process,
            };
            let restored = retry_ax(deadline, || {
                if (actual.width, actual.height) == (original.width, original.height) {
                    native::move_window(window, original.x, original.y)
                } else {
                    native::move_and_resize(window, original).map(|_| ())
                }
            });
            match restored {
                Ok(()) => {
                    moved = true;
                    tracing::info!(
                        window_id = id,
                        "returned an unselected window displaced during stage creation"
                    );
                }
                Err(kd_a11y::Error::WindowNotFound | kd_a11y::Error::StaleElement) => {}
                Err(error) => return Err(window_error(error)),
            }
        }
        Ok(moved)
    }

    fn create_window(&mut self) -> Outcome<Window> {
        let mut before: std::collections::HashSet<_> = windows::all_windows()?
            .into_iter()
            .filter(|window| window.owner.pid == self.process.pid)
            .map(|window| window.id)
            .collect();
        let deadline = Instant::now() + AX_RETRY_WAIT;
        let existing =
            native::press_app_new_window(self.process, deadline).map_err(|error| match error {
                kd_a11y::Error::Unsupported(_) => Code::Unsupported,
                error => window_error(error),
            })?;
        before.extend(existing.into_iter().map(|window| window.0));
        loop {
            let windows = windows::top_level(
                self.process,
                true,
                &mut self.window_classification,
                Some(deadline),
            )?;
            if let Some(window) = windows
                .iter()
                .find(|item| !item.dialog && !before.contains(&item.window.id.0))
            {
                return Ok(window.window);
            }
            let remaining = deadline.saturating_duration_since(Instant::now());
            if remaining.is_zero() {
                return Err(Code::NoWindow);
            }
            thread::sleep(remaining.min(WINDOW_POLL));
        }
    }

    /// Whether chosen windows fill one display instead of streaming separately.
    fn single_display(&self) -> bool {
        self.choices.is_some() && self.window_updates.is_none()
    }

    /// Display size needed when an application keeps a window larger than its area.
    fn content_growth(&self) -> Outcome<Option<MatchWindowSize>> {
        if !self.single_display() {
            return Ok(None);
        }
        let display = self.display.as_ref().ok_or(Code::NotActive)?;
        let scale = display.scale_factor();
        let area = PlacementArea::fill(display)?;
        let content = kd_capture::macos_desktop_windows()
            .map_err(display_error)?
            .iter()
            .filter(|surface| {
                let window = Window {
                    id: WindowId(surface.id),
                    owner: self.process,
                };
                surface.owner.pid == self.process.pid
                    && self.windows.get(&window).is_some_and(|saved| saved.placed)
            })
            .map(windows::frame)
            .fold((0.0_f64, 0.0_f64), |(width, height), frame| {
                (width.max(frame.width), height.max(frame.height))
            });
        let limit = display.maximum_size();
        Ok(area
            .grown_pixels(content, scale)
            .filter(|&size| size != display.requested_size())
            .map(|(width, height)| MatchWindowSize {
                width,
                height,
                hi_dpi: scale == 2.0,
                max_width: limit.0.max(width),
                max_height: limit.1.max(height),
            }))
    }

    /// Enlarges the display for its windows while capture is stopped.
    fn grow_to_content(&mut self) -> Outcome<()> {
        match self.content_growth() {
            Ok(size) => {
                self.growth.pending.send_replace(None);
                size.map_or(Ok(()), |size| self.grow(size))
            }
            Err(status) => {
                tracing::warn!(?status, "could not measure the app view windows");
                Ok(())
            }
        }
    }

    /// A clipped window stays usable if the display cannot grow. Only a replacement that failed
    /// halfway ends the view, as its windows may be on either display.
    fn grow(&mut self, size: MatchWindowSize) -> Outcome<()> {
        let before = self.display.as_ref().map(VirtualDisplay::id);
        let Err(status) = self.change_mode(size) else {
            return Ok(());
        };
        let kept = self.display.as_ref().map(VirtualDisplay::id) == before;
        if self.replacement.is_some() || !kept {
            return Err(status);
        }
        tracing::warn!(
            ?status,
            "could not enlarge the app view display for its windows"
        );
        Ok(())
    }

    fn open_windows(&mut self, selection: AppViewStartWindows) -> Outcome<()> {
        if self.choices.is_none() {
            return Err(Code::Unsupported);
        }
        let registry = self.registry.clone();
        let _changes = registry
            .window_moves
            .lock()
            .expect("window placement changes");
        let shown;
        match selection {
            AppViewStartWindows::New => {
                let window = self.create_window()?;
                self.add_windows(vec![window], true)?;
                shown = Some(window);
            }
            AppViewStartWindows::Existing(ids) => {
                shown = ids.last().map(|&id| Window {
                    id: WindowId(id),
                    owner: self.process,
                });
                let ids: Vec<_> = ids
                    .into_iter()
                    .filter(|id| {
                        !self.windows.contains_key(&Window {
                            id: WindowId(*id),
                            owner: self.process,
                        })
                    })
                    .collect();
                let windows = windows::selectable(self.process, &mut self.window_classification)?;
                let selected = choices::initial(windows, AppViewStartWindows::Existing(ids))?;
                self.add_windows(
                    selected.into_iter().map(|item| item.window).collect(),
                    false,
                )?;
            }
            _ => return Err(Code::InvalidRequest),
        }
        // Windows on one display cover each other, so opening one also brings it to the front.
        if self.single_display()
            && let Some(window) = shown
        {
            self.raise_window(window)?;
        }
        self.ax_windows = windows::selectable(self.process, &mut self.window_classification)?;
        self.publish_choices(true);
        self.publish_windows(true)
    }

    fn add_windows(&mut self, mut windows: Vec<Window>, created: bool) -> Outcome<()> {
        windows.retain(|window| !self.windows.contains_key(window));
        if windows.is_empty() {
            return Ok(());
        }
        let registry = self.registry.clone();
        let layout = DisplayArrangement::capture().map_err(display_error)?;
        let mut additions = Vec::new();
        let seamless = self.window_updates.is_some();
        let result = (|| {
            let retry_until = Some(Instant::now() + AX_RETRY_WAIT);
            for window in windows {
                let minimized = !created
                    && retry_ax(retry_until, || native::window_minimized(window))
                        .map_err(window_error)?;
                additions.push(SavedWindow::save(
                    &registry,
                    window,
                    layout.displays(),
                    created,
                    minimized,
                    |window| retry_ax(retry_until, || native::placement(window)),
                )?);
            }
            let area = if seamless {
                let mut largest = (0.0_f64, 0.0_f64);
                for saved in &additions {
                    let frame = saved
                        .original
                        .placement
                        .expect("saved app placement")
                        .bounds;
                    largest.0 = largest.0.max(frame.width);
                    largest.1 = largest.1.max(frame.height);
                }
                self.grow_stage(largest)?
            } else {
                PlacementArea::fill(self.display.as_ref().ok_or(Code::NotActive)?)?
            };
            let retry_until = Some(Instant::now() + AX_RETRY_WAIT);
            for saved in &mut additions {
                saved.move_to(&registry, area, retry_until)?;
                if !saved.placed {
                    return Err(Code::WindowNotFound);
                }
            }
            Ok(())
        })();
        if let Err(status) = result {
            finish_windows(
                &registry,
                additions,
                || restore_geometry(&registry),
                restore_app_view_native,
                || Ok(()),
            )?;
            return Err(status);
        }
        self.windows.extend(
            additions
                .into_iter()
                .map(|saved| (saved.original.window, saved)),
        );
        // Capture is running, so the session has to stop it before the display can grow.
        match self.content_growth() {
            Ok(None) => {}
            Ok(size) => {
                self.growth.pending.send_replace(size);
            }
            Err(status) => tracing::debug!(?status, "could not measure added app view windows"),
        }
        Ok(())
    }

    fn raise_window(&self, window: Window) -> Outcome<()> {
        let deadline = Instant::now() + Duration::from_secs(1);
        retry_ax(Some(deadline), || {
            native::activate_application(
                window.owner,
                Some(window.id),
                deadline.min(Instant::now() + Duration::from_millis(300)),
            )
        })
        .inspect_err(|error| {
            let actual = kd_capture::macos_visible_window(WindowTarget {
                id: window.id.0,
                owner_pid: window.owner.pid,
            }).ok().flatten().as_ref().map(windows::frame);
            let stage = self.display.as_ref().and_then(|display| display.bounds().ok());
            tracing::warn!(window_id = window.id.0, ?actual, ?stage, %error, "could not activate app view window");
        })
        .map_err(window_error)
    }

    fn publish_choices(&mut self, refresh_menu: bool) {
        if let Some(choices) = &mut self.choices {
            if let Some(display) = &self.display {
                let roots = self
                    .windows
                    .iter()
                    .filter(|(_, saved)| saved.placed)
                    .map(|(window, _)| window.id.0);
                let sheets = self
                    .ax_windows
                    .iter()
                    .filter(|item| {
                        self.windows
                            .get(&item.window)
                            .is_some_and(|saved| saved.placed)
                    })
                    .flat_map(|item| item.sheets.iter().copied());
                display.select_app_view_windows(roots.chain(sheets));
            }
            if refresh_menu {
                choices.refresh_menu(self.process);
            }
            choices.publish(self.process, &self.ax_windows, |window| {
                self.windows.contains_key(&window)
            });
        }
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

    fn scan_windows(
        &mut self,
        refresh_ax: bool,
        recheck_offscreen: bool,
        hardware_input: Option<&kd_a11y::InputMonitor>,
    ) -> Outcome<()> {
        let placement = if refresh_ax {
            let result = self.refresh_window_placement(hardware_input);
            self.window_classification.placement_failed = result.is_err();
            result
        } else {
            Ok(())
        };
        let registry = self.registry.clone();
        let _changes = self.stage.as_ref().map(|_| {
            registry
                .window_moves
                .lock()
                .expect("window placement changes")
        });
        let publication = self.publish_windows(recheck_offscreen);
        placement.and(publication)
    }

    fn refresh_window_placement(
        &mut self,
        hardware_input: Option<&kd_a11y::InputMonitor>,
    ) -> Outcome<()> {
        let registry = self.registry.clone();
        let _changes = registry
            .window_moves
            .lock()
            .expect("window placement changes");
        let scanned_at = Instant::now();
        DisplayArrangement::position_app_views().map_err(display_error)?;
        let quartz = kd_capture::macos_desktop_windows().map_err(display_error)?;
        self.recheck_displaced_windows(&quartz)?;
        self.ax_windows = if self.choices.is_some() {
            self.window_classification
                .selectable(self.process, &quartz, None)?
        } else {
            self.window_classification
                .top_level(self.process, true, &quartz)?
        };
        if let Some(choices) = &self.choices {
            if let Some(monitor) = hardware_input.filter(|monitor| monitor.is_active()) {
                let discovered = choices.discovery.discovered(
                    &self.ax_windows,
                    monitor.statistics().last_input,
                    scanned_at,
                );
                if let Err(status) = self.add_windows(discovered, true) {
                    tracing::debug!(
                        ?status,
                        "could not add windows discovered after app view input"
                    );
                }
            }
            let result = self.move_windows(false);
            self.publish_choices(true);
            return result;
        }
        let largest = self
            .ax_windows
            .iter()
            .filter(|item| !self.windows.contains_key(&item.window))
            .filter_map(|item| native::rect(item.window).ok())
            .fold((0.0_f64, 0.0_f64), |(width, height), frame| {
                (width.max(frame.width), height.max(frame.height))
            });
        if largest.0 > 0.0 && largest.1 > 0.0 {
            self.grow_stage(largest)?;
        }
        self.move_windows(false)
    }

    fn recheck_displaced_windows(&mut self, quartz: &[DesktopWindow]) -> Outcome<()> {
        let display = self.display.as_ref().ok_or(Code::NotActive)?;
        let others = display.other_app_view_bounds();
        if others.is_empty() {
            return Ok(());
        }
        let stage = as_logical(display.bounds().map_err(display_error)?);
        for surface in quartz
            .iter()
            .filter(|surface| surface.owner.pid == self.process.pid)
        {
            let window = Window {
                id: WindowId(surface.id),
                owner: self.process,
            };
            let Some(saved) = self.windows.get_mut(&window).filter(|saved| saved.placed) else {
                continue;
            };
            let actual = windows::frame(surface);
            if displaced_to_other_stage(actual, stage, &others) {
                // WindowServer can relocate a window when another virtual display comes online.
                tracing::debug!(
                    window_id = window.id.0,
                    ?actual,
                    ?stage,
                    "app view window displaced to another stage"
                );
                saved.placed = false;
                if let Some(placement) = &mut self.stage {
                    placement.invalidate();
                }
            }
        }
        Ok(())
    }

    fn publish_windows(&mut self, recheck_offscreen: bool) -> Outcome<()> {
        if self.window_updates.is_none() {
            return Ok(());
        }
        let started = Instant::now();
        let quartz = kd_capture::macos_desktop_windows().map_err(display_error)?;
        self.publish_window_frames(&quartz, recheck_offscreen, (started, Instant::now()))
    }

    fn publish_window_frames(
        &mut self,
        quartz: &[DesktopWindow],
        recheck_offscreen: bool,
        observed: (Instant, Instant),
    ) -> Outcome<()> {
        let Some(updates) = &self.window_updates else {
            return Ok(());
        };
        let live = self.window_classification.live_windows(
            Some(updates),
            quartz,
            self.process.pid,
            recheck_offscreen,
            windows::all_windows,
        )?;
        self.window_classification.publish(
            updates,
            &live,
            self.process.pid,
            observed,
            |classification| {
                let display = self.display.as_mut().ok_or(Code::NotActive)?;
                let info = display.info().map_err(display_error)?;
                let foreground = kd_capture::macos_foreground_application()
                    .is_some_and(|app| app.pid == self.process.pid);
                let mut inventory = |quartz: &[DesktopWindow], info: &DisplayInfo| {
                    windows::inventory(
                        &self.ax_windows,
                        quartz,
                        info,
                        self.process.pid,
                        foreground,
                        |window| self.windows.get(&window).is_some_and(|saved| saved.placed),
                        classification,
                    )
                };
                let observed_windows = inventory(quartz, &info);
                if let Some(stage) = &mut self.stage
                    && stage.arrange(
                        display,
                        &info,
                        self.process,
                        &observed_windows,
                        &mut self.growth,
                    )?
                {
                    let quartz = kd_capture::macos_desktop_windows().map_err(display_error)?;
                    return Ok(inventory(&quartz, &display.info().map_err(display_error)?));
                }
                Ok(observed_windows)
            },
        )
    }

    fn grow_stage(&mut self, content: (f64, f64)) -> Outcome<PlacementArea> {
        let display = self.display.as_mut().ok_or(Code::NotActive)?;
        let area = PlacementArea::read(display, true)?;
        grow_stage_display(display, area, content, &mut self.growth)
    }

    fn operate_window(&mut self, operation: wire::AppViewWindowOperation) -> Outcome<()> {
        use wire::AppViewWindowAction as Action;
        let window = Window {
            id: WindowId(operation.window_id),
            owner: self.process,
        };
        if !self.windows.get(&window).is_some_and(|saved| saved.placed) {
            return Err(Code::WindowNotFound);
        }
        let registry = self.registry.clone();
        let _changes = registry
            .window_moves
            .lock()
            .expect("window placement changes");
        let resized = match operation.action() {
            Action::Resize | Action::Zoom => {
                let display = self.display.as_ref().ok_or(Code::NotActive)?;
                let scale = display.info().map_err(display_error)?.scale_factor;
                let content = (
                    f64::from(operation.width_px) / scale,
                    f64::from(operation.height_px) / scale,
                );
                let area = self.grow_stage(content)?.work_area();
                let desired = (content.0.min(area.width), content.1.min(area.height));
                if let Err(error) = native::resize_window(window, desired.0, desired.1) {
                    tracing::debug!(%error, window_id = window.id.0, "app view window constrained its size");
                    // An application can reject a size outright. A live frame still gives the controller its actual size.
                    native::rect(window).map_err(window_error)?;
                    if matches!(error, kd_a11y::Error::PermissionDenied(_)) {
                        return Err(window_error(error));
                    }
                }
                let frame = native::placement(window)
                    .map(|placement| placement.bounds)
                    .or_else(|_| native::rect(window))
                    .map_err(window_error)?;
                let max_x = area.x + (area.width - frame.width).max(0.0);
                let max_y = area.y + (area.height - frame.height).max(0.0);
                let x = frame.x.clamp(area.x, max_x);
                let y = frame.y.clamp(area.y, max_y);
                if x != frame.x || y != frame.y {
                    native::move_window(window, x, y).map_err(window_error)?;
                }
                Some((window.id, LogicalRect { x, y, ..frame }))
            }
            Action::Activate => {
                self.raise_window(window)?;
                None
            }
            Action::Close => {
                native::close(window).map_err(window_error)?;
                None
            }
            _ => return Err(Code::InvalidRequest),
        };
        let started = Instant::now();
        let mut quartz = kd_capture::macos_desktop_windows().map_err(display_error)?;
        let observed = Instant::now();
        if let Some((id, frame)) = resized
            && let Some(window) = quartz
                .iter_mut()
                .find(|window| window.id == id.0 && window.owner.pid == self.process.pid)
        {
            window.origin = LogicalPoint {
                x: frame.x,
                y: frame.y,
            };
            window.size = (frame.width, frame.height);
        }
        match self
            .window_classification
            .top_level(self.process, true, &quartz)
        {
            Ok(windows) => {
                self.ax_windows = windows;
                self.window_classification.placement_failed = false;
            }
            Err(status) => {
                // The native command has already taken effect. Retain the last AX
                // inventory until the observer can read the application's windows again.
                let actual = quartz
                    .iter()
                    .find(|surface| {
                        surface.id == window.id.0 && surface.owner.pid == window.owner.pid
                    })
                    .map(windows::frame);
                let stage = self
                    .display
                    .as_ref()
                    .and_then(|display| display.bounds().ok());
                tracing::debug!(window_id = window.id.0, action = ?operation.action(), ?actual, ?stage, ?status, "app view window command completed before the accessibility inventory refreshed");
            }
        }
        self.publish_window_frames(&quartz, true, (started, observed))
    }

    fn move_windows(&mut self, retile: bool) -> Outcome<()> {
        let seamless = self.window_updates.is_some();
        let selective = self.choices.is_some();
        let single = self.single_display();
        if (seamless || selective) && retile {
            self.ax_windows =
                windows::top_level(self.process, true, &mut self.window_classification, None)?;
        }
        let windows = if seamless || selective {
            self.ax_windows.iter().map(|item| item.window).collect()
        } else {
            windows::top_level(self.process, false, &mut self.window_classification, None)?
                .into_iter()
                .map(|item| item.window)
                .collect::<Vec<_>>()
        };
        let display = self
            .replacement
            .as_ref()
            .or(self.display.as_ref())
            .ok_or(Code::NotActive)?;
        let mut area = None;
        let mut result = Ok(());
        for window in windows {
            let (saved, discovered) = match self.windows.entry(window) {
                std::collections::hash_map::Entry::Vacant(entry) if !selective => {
                    let layout = DisplayArrangement::capture().map_err(display_error)?;
                    match SavedWindow::save(
                        &self.registry,
                        window,
                        layout.displays(),
                        true,
                        false,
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
            let area = match area {
                Some(area) => area,
                None => *area.insert(if single {
                    PlacementArea::fill(display)?
                } else {
                    PlacementArea::read(display, seamless)?
                }),
            };
            if let Err(error) = saved.move_to(&self.registry, area, None) {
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

    fn resize(&mut self, mut size: MatchWindowSize) -> Outcome<()> {
        self.growth.pending.send_replace(None);
        self.growth.failed = None;
        if let Some(stage) = &mut self.stage {
            stage.limit_mode(&mut size);
            stage.invalidate();
        }
        let registry = self.registry.clone();
        let _changes = registry
            .window_moves
            .lock()
            .expect("window placement changes");
        self.change_mode(size)?;
        self.grow_to_content()
    }

    fn change_mode(&mut self, size: MatchWindowSize) -> Outcome<()> {
        let display = self.display.as_mut().ok_or(Code::NotActive)?;
        let limit = display.maximum_size();
        let info = display.info().map_err(display_error)?;
        let in_place = (info.scale_factor == 2.0) == size.hi_dpi
            && size.width <= limit.0
            && size.height <= limit.1;
        let replacement = if in_place {
            match display.resize_app_view((size.width, size.height)) {
                Ok(()) => {
                    self.move_windows(true)?;
                    self.publish_windows(true)?;
                    tracing::info!(
                        width = size.width,
                        height = size.height,
                        "app view resized in place"
                    );
                    return Ok(());
                }
                Err(error) => {
                    tracing::info!(%error, "app view will rebuild after a mode change failed");
                    rebuild_app_view(display, size).map_err(display_error)?
                }
            }
        } else {
            new_display(&self.registry, size)?
        };
        self.replace_stage(replacement, size)
    }

    fn recover_stage_growth(&mut self, requested: MatchWindowSize) -> Outcome<()> {
        let Some(size) = self.growth.pending.send_replace(None) else {
            return Ok(());
        };
        if size != requested {
            self.growth.pending.send_replace(Some(size));
            return Ok(());
        }
        let registry = self.registry.clone();
        let _changes = registry
            .window_moves
            .lock()
            .expect("window placement changes");
        if self.single_display() {
            return self.grow(size);
        }
        let display = self.display.as_ref().ok_or(Code::NotActive)?;
        let replacement = match rebuild_app_view(display, size) {
            Ok(replacement) => replacement,
            Err(error) => {
                tracing::warn!(%error, width = size.width, height = size.height,
                    "application stage replacement failed, retaining the current display");
                return Ok(());
            }
        };
        self.growth.failed = None;
        if let Some(stage) = &mut self.stage {
            stage.invalidate();
        }
        self.replace_stage(replacement, size)
    }

    fn replace_stage(&mut self, replacement: VirtualDisplay, size: MatchWindowSize) -> Outcome<()> {
        if self.choices.is_some() {
            replacement.select_app_view_windows(self.windows.keys().map(|window| window.id.0));
        }
        replacement.prepare_app_view_capture();
        self.replacement = Some(replacement);
        self.move_windows(true)?;
        let layout = DisplayArrangement::capture().map_err(display_error)?;
        let old = self.display.take().expect("old app display");
        let old_id = old.id();
        self.display = self.replacement.take();
        self.publish_choices(true);
        old.release_and_wait(RELEASE_WAIT).map_err(display_error)?;
        layout.restore_app_view_layout().map_err(display_error)?;
        let id = self.display.as_ref().expect("replacement app display").id();
        self.publish_windows(true)?;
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
        let layout = (self.display.is_some() || self.replacement.is_some())
            .then(DisplayArrangement::capture);
        let displays = self
            .replacement
            .take()
            .into_iter()
            .chain(self.display.take());
        let restored = finish_windows(
            &registry,
            std::mem::take(&mut self.windows).into_values(),
            || restore_geometry(&registry),
            restore_app_view_native,
            || {
                let mut result = Ok(());
                for display in displays {
                    let display_id = display.id();
                    if let Err(error) = display.release_and_wait(RELEASE_WAIT) {
                        tracing::warn!(display_id, %error, "could not remove app view display");
                        result = Err(display_error(error));
                    }
                }
                if let Some(layout) = layout
                    && let Err(error) = layout.and_then(|layout| layout.restore_app_view_layout())
                {
                    tracing::warn!(%error, "could not restore the display layout after app view removal");
                    result = Err(display_error(error));
                }
                result
            },
        );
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

pub(super) fn finish_windows(
    registry: &Registry,
    windows: impl IntoIterator<Item = SavedWindow>,
    geometry: impl Fn() -> kd_capture::Result<RestoreGeometry>,
    mut restore: impl FnMut(Window, Placement, Rect) -> kd_a11y::Result<()>,
    release_displays: impl FnOnce() -> Outcome<()>,
) -> Outcome<()> {
    let mut pending: Vec<_> = windows.into_iter().collect();
    let mut clear = Vec::new();
    let mut restore_pending = |pending: &mut Vec<SavedWindow>| {
        if pending.is_empty() {
            return Ok(());
        }
        let geometry = geometry();
        let mut result = Ok(());
        pending.retain(|saved| {
            let window = saved.original.window;
            let restored = match &geometry {
                Ok(geometry) => saved.restore(registry, geometry, &mut restore),
                Err(error) => {
                    tracing::warn!(
                        window_id = window.id.0, pid = window.owner.pid, stage = "display_geometry",
                        %error, "could not restore app view window"
                    );
                    Err(Code::MoveFailed)
                }
            };
            match restored {
                Ok(record) => {
                    clear.extend(record);
                    false
                }
                Err(error) => {
                    result = Err(error);
                    true
                }
            }
        });
        result
    };

    let _ = restore_pending(&mut pending);
    // Removing the app display can release a window the OS would not move while it existed.
    let released = release_displays();
    let mut result = released.and_then(|()| restore_pending(&mut pending));
    for saved in pending {
        // Matching still has a physical placement for this window and can retry when it ends.
        let matched = saved
            .matched
            .map(|(screen, _)| screen)
            .filter(|screen| screen.display() != 0);
        registry.release_app_view(saved.original.window, matched);
    }
    // Keep the journal until both the windows and the temporary display have been restored.
    for mut record in clear {
        let window = record.window;
        if let Err(error) = released {
            tracing::warn!(
                window_id = window.id.0,
                pid = window.owner.pid,
                stage = "display_removal",
                ?error,
                "app view window record remains pending"
            );
        } else if let Err(error) = record.clear_placement(&*registry.journal) {
            tracing::warn!(
                window_id = window.id.0, pid = window.owner.pid, stage = "journal",
                %error, "app view window record remains pending"
            );
            result = Err(Code::MoveFailed);
        }
        registry.release_app_view(window, None);
    }
    result
}

impl SavedWindow {
    pub(super) fn save(
        registry: &Registry,
        window: Window,
        layout: &[(u32, Rect)],
        new_window: bool,
        minimized: bool,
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
                if original.display.is_none() || original.placement.is_none() {
                    return Err(Code::MoveFailed);
                }
                // Matching already saved the physical placement. Keep that record through the loan.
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
                original.app_view_minimized = minimized;
                registry.journal.write(&original).map_err(journal_error)?;
                None
            };
            Ok(Self {
                original,
                matched: return_to,
                moved: false,
                minimized,
                placed: false,
            })
        })();
        if saved.is_err() {
            registry.release_app_view(window, matched);
        }
        saved
    }

    fn move_to(
        &mut self,
        registry: &Registry,
        area: PlacementArea,
        retry_until: Option<Instant>,
    ) -> Outcome<()> {
        self.moved = true;
        self.placed = false;
        if self.minimized {
            native::set_window_minimized(self.original.window, false).map_err(window_error)?;
        }
        match self.place(registry, area, retry_until) {
            Ok(()) => {
                self.placed = true;
                Ok(())
            }
            Err(Code::NotActive) => Ok(()),
            Err(error) => Err(error),
        }
    }

    fn place(
        &mut self,
        registry: &Registry,
        area: PlacementArea,
        retry_until: Option<Instant>,
    ) -> Outcome<()> {
        let window = self.original.window;
        let report_ax = |step, error| {
            if !matches!(
                error,
                kd_a11y::Error::WindowNotFound | kd_a11y::Error::StaleElement
            ) {
                placement_warning(
                    window,
                    area.bounds,
                    None,
                    format_args!("{step} failed ({error})"),
                );
            }
            window_error(error)
        };
        let (geometry, normal) = retry_ax(retry_until, || {
            let geometry = native::WindowGeometry::resolve(window)?;
            let normal = geometry.exit_fullscreen()?;
            Ok((geometry, normal))
        })
        .map_err(|error| report_ax("read the normal window frame", error))?;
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
        let wanted = area
            .usable
            .filter(|_| !area.fill)
            .map_or(area.work_area(), |usable| LogicalRect {
                width: normal.width.min(usable.width),
                height: normal.height.min(usable.height),
                ..usable
            });
        let preserve_size =
            !area.fill && (wanted.width, wanted.height) == (normal.width, normal.height);
        let accepts = |actual: LogicalRect| {
            if !area.fill {
                return windows::frame_fits(actual, area.bounds);
            }
            // Single-window capture can clip an oversized window if its title bar is on the display.
            let title_x = actual.x + actual.width.min(wanted.width) / 2.0;
            let title_y = actual.y + actual.height.min(24.0) / 2.0;
            (wanted.x..wanted.x + wanted.width).contains(&title_x)
                && (wanted.y..wanted.y + wanted.height).contains(&title_y)
        };
        let target = WindowTarget {
            id: window.id.0,
            owner_pid: window.owner.pid,
        };
        let deadline = retry_until.unwrap_or_else(|| Instant::now() + WINDOW_SETTLE);
        let visible = settle_window_placement(
            deadline,
            wanted,
            accepts,
            |attempt, actual| {
                if attempt > 1 {
                    tracing::debug!(
                        window_id = window.id.0, attempt, ?actual, ?wanted, stage = ?area.bounds,
                        ax_frame = ?native::rect(window).ok(),
                        "app view is retrying window placement outside the stage"
                    );
                }
                let result = if attempt == 1 {
                    geometry.request_frame(wanted, preserve_size)
                } else {
                    native::WindowGeometry::resolve(window)
                        .and_then(|geometry| geometry.request_frame(wanted, preserve_size))
                };
                match result {
                    Err(
                        error @ (kd_a11y::Error::CannotComplete | kd_a11y::Error::StaleElement),
                    ) => {
                        tracing::debug!(
                            window_id = window.id.0,
                            attempt,
                            %error,
                            "accessibility could not complete app view window placement"
                        );
                        Ok(())
                    }
                    result => result.map_err(|error| report_ax("set the window frame", error)),
                }
            },
            || {
                kd_capture::macos_visible_window(target)
                    .map(|window| window.as_ref().map(windows::frame))
                    .map_err(display_error)
            },
            Instant::now,
            thread::sleep,
        )?;
        let Some(actual) = visible else {
            // A window can close while AppKit and Quartz are updating its position.
            let actual = native::rect(window)
                .map_err(|error| report_ax("read the window frame for capture", error))?;
            placement_warning(
                window,
                area.bounds,
                Some(actual),
                "window is not visible for capture",
            );
            return Err(Code::MoveFailed);
        };
        if !accepts(actual) {
            let reason = if !area.fill {
                "window is not fully inside the stage"
            } else {
                "window title bar is outside the display"
            };
            placement_warning(window, area.bounds, Some(actual), reason);
            return Err(Code::MoveFailed);
        }
        if !same_rect(actual, wanted) {
            tracing::debug!(
                window_id = window.id.0,
                ?actual,
                ?wanted,
                stage = ?area.bounds,
                "app view window constrained its frame"
            );
        }
        if !area.fill {
            tracing::debug!(window_id = window.id.0, ?actual, stage = ?area.bounds, "app view window is ready for capture");
        }
        Ok(())
    }

    fn restore(
        &self,
        registry: &Registry,
        geometry: &RestoreGeometry,
        restore: impl FnOnce(Window, Placement, Rect) -> kd_a11y::Result<()>,
    ) -> Outcome<Option<Record>> {
        let mut record = self.original;
        let window = record.window;
        let matched = self.matched.as_ref().and_then(|(screen, placement)| {
            let &(id, area) = geometry
                .displays
                .iter()
                .find(|(id, _)| *id == screen.display())?;
            Some((
                screen,
                (id, area),
                place_on_display(*placement, as_logical(area), true),
            ))
        });
        let ((display_id, area), destination) = match matched {
            Some((_, display, placement)) => (display, placement),
            None => virtual_restore_placement(
                record,
                record.placement.expect("saved app placement"),
                &geometry.physical,
            )
            .map_err(|error| {
                tracing::warn!(
                    window_id = window.id.0, pid = window.owner.pid, stage = "destination_display",
                    %error, "could not restore app view window"
                );
                window_error(error)
            })?,
        };
        let result = if self.moved {
            restore(window, destination, area).and_then(|()| {
                if self.minimized {
                    native::set_window_minimized(window, true)?;
                }
                Ok(())
            })
        } else {
            Ok(())
        };
        match result {
            Ok(()) => {
                if let Some((owner, _, _)) = matched {
                    registry.release_app_view(window, Some(owner.clone()));
                    Ok(None)
                } else {
                    Ok(Some(record))
                }
            }
            Err(kd_a11y::Error::WindowNotFound) => {
                record.zoom = 0;
                Ok(Some(record))
            }
            Err(error) => {
                tracing::warn!(
                    window_id = window.id.0, pid = window.owner.pid, stage = "window_placement",
                    display_id, matched = matched.is_some(), requested = ?destination.bounds, %error,
                    "could not restore app view window"
                );
                Err(window_error(error))
            }
        }
    }
}

fn grow_stage_display(
    display: &mut VirtualDisplay,
    area: PlacementArea,
    content: (f64, f64),
    growth: &mut StageGrowth,
) -> Outcome<PlacementArea> {
    let display_id = display.id();
    let scale = display.scale_factor();
    let current = (
        (area.bounds.width * scale).round() as u32,
        (area.bounds.height * scale).round() as u32,
    );
    let (width, height) = area.pixels_for_content(content, scale);
    let limit = display.maximum_size();
    let width = current.0.max(width.min(limit.0 & !1));
    let height = current.1.max(height.min(limit.1 & !1));
    if (width, height) != current {
        let size = MatchWindowSize {
            width,
            height,
            hi_dpi: scale == 2.0,
            max_width: limit.0,
            max_height: limit.1,
        };
        if growth.failed == Some(size) {
            return Ok(area);
        }
        match display.resize_app_view((width, height)) {
            Ok(()) => {
                growth.pending.send_replace(None);
                growth.failed = None;
                tracing::info!(
                    display_id,
                    width,
                    height,
                    "app view display grew to fit window"
                );
            }
            Err(error) => {
                growth.failed = Some(size);
                growth.pending.send_replace(Some(size));
                tracing::info!(display_id, width, height, %error, "application stage needs a replacement to grow");
            }
        }
        return PlacementArea::read(display, true);
    }
    Ok(area)
}

fn rebuild_app_view(
    display: &VirtualDisplay,
    size: MatchWindowSize,
) -> kd_capture::Result<VirtualDisplay> {
    display.rebuild_app_view(
        (size.width, size.height),
        (size.max_width, size.max_height),
        size.hi_dpi,
    )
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

fn restore_geometry(registry: &Registry) -> kd_capture::Result<RestoreGeometry> {
    Ok(RestoreGeometry {
        displays: DisplayArrangement::capture()?.displays().to_vec(),
        physical: physical_displays(registry)?,
    })
}

fn physical_primary(registry: &Registry) -> Outcome<(u32, Rect)> {
    physical_displays(registry)
        .map_err(display_error)?
        .first()
        .copied()
        .ok_or(Code::MoveFailed)
}

fn physical_displays(registry: &Registry) -> kd_capture::Result<Vec<(u32, Rect)>> {
    let mut physical = kd_capture::macos_physical_bounds()?;
    let matched = registry
        .match_screen
        .lock()
        .expect("match screen")
        .upgrade()
        .filter(|screen| screen.display() != 0);
    if let Some(screen) = matched {
        physical.sort_by_key(|&(id, _)| id != screen.original_primary);
    }
    Ok(physical)
}

fn new_display(registry: &Registry, size: MatchWindowSize) -> Outcome<VirtualDisplay> {
    let scope = registry.display_scope().map_err(display_error)?;
    scope
        .app_view(
            (size.width, size.height),
            (size.max_width, size.max_height),
            size.hi_dpi,
        )
        .map_err(display_error)
}

fn window_pixels(points: f64, scale: f64) -> u32 {
    ((points * scale).ceil().clamp(0.0, 16382.0) as u32 + 1) & !1
}

fn settle_window_placement(
    deadline: Instant,
    wanted: LogicalRect,
    accepts: impl Fn(LogicalRect) -> bool,
    mut request: impl FnMut(usize, Option<LogicalRect>) -> Outcome<()>,
    mut read: impl FnMut() -> Outcome<Option<LogicalRect>>,
    mut now: impl FnMut() -> Instant,
    mut sleep: impl FnMut(Duration),
) -> Outcome<Option<LogicalRect>> {
    let mut attempt = 1;
    let mut actual = None;
    loop {
        if attempt > 1 && now() >= deadline {
            return Ok(actual);
        }
        request(attempt, actual)?;
        let check_until = (now() + AX_RETRY_INTERVAL).min(deadline);
        let mut previous = None;
        loop {
            actual = read()?;
            let observed_at = now();
            let fits = actual.is_some_and(&accepts);
            // AX can acknowledge the write before Quartz publishes the new frame.
            if fits && actual == previous && actual.is_some_and(|frame| same_rect(frame, wanted)) {
                return Ok(actual);
            }
            if observed_at >= check_until {
                if fits || observed_at >= deadline {
                    return Ok(actual);
                }
                break;
            }
            previous = actual;
            sleep((check_until - observed_at).min(WINDOW_POLL));
        }
        attempt += 1;
    }
}

fn placement_warning(
    window: Window,
    stage: LogicalRect,
    actual: Option<LogicalRect>,
    reason: impl std::fmt::Display,
) {
    let actual = actual.or_else(|| native::rect(window).ok());
    tracing::warn!(window_id = window.id.0, pid = window.owner.pid, ?actual, ?stage, %reason, "could not move app view window");
}

fn displaced_to_other_stage(frame: LogicalRect, stage: LogicalRect, others: &[Rect]) -> bool {
    !windows::frame_fits(frame, stage)
        && others
            .iter()
            .any(|&other| windows::frame_fits(frame, as_logical(other)))
}

fn retry_ax<T>(
    deadline: Option<Instant>,
    mut operation: impl FnMut() -> kd_a11y::Result<T>,
) -> kd_a11y::Result<T> {
    loop {
        let result = operation();
        let remaining = deadline.map_or(Duration::ZERO, |deadline| {
            deadline.saturating_duration_since(Instant::now())
        });
        if !matches!(result, Err(kd_a11y::Error::CannotComplete)) || remaining <= AX_RETRY_INTERVAL
        {
            return result;
        }
        tracing::debug!("app view is retrying an accessibility operation after CannotComplete");
        thread::sleep(AX_RETRY_INTERVAL);
        if deadline.is_some_and(|deadline| Instant::now() >= deadline) {
            return result;
        }
    }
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
    use std::cell::{Cell, RefCell};

    use kd_a11y::WindowId;

    use super::*;

    const STAGE: LogicalRect = LogicalRect {
        x: 2400.0,
        y: -100.0,
        width: 1280.0,
        height: 800.0,
    };
    const BELOW_MENU: LogicalRect = LogicalRect {
        y: STAGE.y + 30.0,
        height: STAGE.height - 30.0,
        ..STAGE
    };

    #[test]
    fn process_check_distinguishes_live_and_reaped_pids() {
        assert!(pid_exists(std::process::id()));
        let mut child = std::process::Command::new("/usr/bin/true").spawn().unwrap();
        let pid = child.id();
        child.wait().unwrap();
        assert!(!pid_exists(pid));
    }

    #[test]
    fn seamless_placement_accepts_a_menu_offset_and_requires_the_entire_window() {
        assert!(windows::frame_fits(BELOW_MENU, STAGE));
        assert!(!windows::frame_fits(
            LogicalRect {
                height: STAGE.height,
                ..BELOW_MENU
            },
            STAGE
        ));
        assert!(!windows::frame_fits(
            LogicalRect {
                x: STAGE.x + 1.0,
                ..BELOW_MENU
            },
            STAGE
        ));
        assert!(!windows::frame_fits(
            LogicalRect {
                width: 0.0,
                ..BELOW_MENU
            },
            STAGE
        ));
    }

    #[test]
    fn recheck_returns_windows_from_another_app_stage() {
        let other = Rect {
            x: 0,
            y: 0,
            width: 1280,
            height: 800,
        };
        let displaced = LogicalRect {
            x: 0.0,
            y: 32.0,
            width: 680.0,
            height: 512.0,
        };
        assert!(displaced_to_other_stage(displaced, STAGE, &[other]));
        assert!(!displaced_to_other_stage(BELOW_MENU, STAGE, &[other]));
        assert!(!displaced_to_other_stage(displaced, STAGE, &[]));
        let on_desktop = LogicalRect {
            x: 1400.0,
            ..displaced
        };
        assert!(!displaced_to_other_stage(on_desktop, STAGE, &[other]));
    }

    #[test]
    fn seamless_stage_sizes_include_menu_bar_in_points_at_each_scale() {
        let measured = PlacementArea::seamless(STAGE, Some(BELOW_MENU));
        assert!(same_rect(measured.work_area(), BELOW_MENU));
        assert_eq!(
            measured.pixels_for_content((1280.0, 800.0), 1.0),
            (1280, 830)
        );
        assert_eq!(
            measured.pixels_for_content((1280.0, 800.0), 2.0),
            (2560, 1660)
        );

        let fallback = PlacementArea::seamless(STAGE, None);
        assert_eq!(fallback.work_area().y, STAGE.y + DEFAULT_STAGE_TOP_INSET);
        assert_eq!(
            fallback.pixels_for_content((1280.0, 800.0), 1.0),
            (1280, 832)
        );
    }

    #[test]
    fn a_single_display_grows_in_its_own_shape_for_a_wide_application() {
        let upright = LogicalRect {
            x: 1280.0,
            y: 0.0,
            width: 540.0,
            height: 960.0,
        };
        let area = PlacementArea {
            fill: true,
            ..PlacementArea::seamless(
                upright,
                Some(LogicalRect {
                    y: 30.0,
                    height: 930.0,
                    ..upright
                }),
            )
        };
        assert_eq!(area.grown_pixels((540.0, 930.0), 2.0), None);
        assert_eq!(area.grown_pixels((400.0, 931.0), 2.0), None);
        assert_eq!(area.grown_pixels((810.0, 600.0), 2.0), Some((1620, 2880)));
        assert_eq!(area.grown_pixels((540.0, 1410.0), 2.0), Some((1620, 2880)));
        assert_eq!(area.grown_pixels((810.0, 600.0), 1.0), Some((810, 1440)));
        assert_eq!(
            area.grown_pixels((1620.0, 600.0), 2.0),
            Some((3240, MAX_GROWN_SIDE))
        );
    }

    #[test]
    fn seamless_placement_waits_for_the_visible_frame_to_arrive() {
        let old = LogicalRect {
            x: 10.0,
            ..BELOW_MENU
        };
        let fitted = LogicalRect {
            width: 680.0,
            height: 512.0,
            ..BELOW_MENU
        };
        let centered = LogicalRect {
            x: STAGE.x + 300.0,
            ..fitted
        };
        let mut frames = [Some(old), None, Some(centered), Some(fitted), Some(fitted)].into_iter();
        let started = Instant::now();
        let clock = Cell::new(started);
        let actual = settle_window_placement(
            started + Duration::from_secs(1),
            fitted,
            |frame| windows::frame_fits(frame, STAGE),
            |attempt, _| {
                assert_eq!(attempt, 1);
                Ok(())
            },
            || Ok(frames.next().expect("window became visible on the stage")),
            || clock.get(),
            |delay| clock.set(clock.get() + delay),
        )
        .unwrap();
        assert_eq!(actual, Some(fitted));
        assert_eq!(clock.get() - started, 4 * WINDOW_POLL);
        let invisible = settle_window_placement(
            clock.get(),
            fitted,
            |frame| windows::frame_fits(frame, STAGE),
            |_, _| Ok(()),
            || Ok(None),
            || clock.get(),
            |_| panic!("placement already reached its deadline"),
        )
        .unwrap();
        assert_eq!(invisible, None);
    }

    #[test]
    fn seamless_placement_uses_the_observed_frame_when_the_requested_frame_is_unavailable() {
        let wanted = LogicalRect {
            width: 440.0,
            height: 260.0,
            ..BELOW_MENU
        };
        let constrained = LogicalRect {
            x: wanted.x + 420.0,
            y: wanted.y + 128.0,
            ..wanted
        };
        let started = Instant::now();
        let clock = Cell::new(started);
        let actual = settle_window_placement(
            started + WINDOW_POLL,
            wanted,
            |frame| windows::frame_fits(frame, STAGE),
            |_, _| Ok(()),
            || Ok(Some(constrained)),
            || clock.get(),
            |delay| clock.set(clock.get() + delay),
        )
        .unwrap();
        assert_eq!(actual, Some(constrained));
        assert_eq!(clock.get() - started, WINDOW_POLL);
    }

    #[test]
    fn placement_reissues_an_acknowledged_move_if_the_window_stays_outside() {
        let wanted = LogicalRect {
            width: 900.0,
            height: 600.0,
            ..BELOW_MENU
        };
        let outside = LogicalRect {
            x: STAGE.x + STAGE.width + 27.0,
            ..wanted
        };
        let attempts = Cell::new(0);
        let started = Instant::now();
        let clock = Cell::new(started);
        let actual = settle_window_placement(
            started + Duration::from_secs(1),
            wanted,
            |frame| windows::frame_fits(frame, STAGE),
            |attempt, previous| {
                attempts.set(attempt);
                if attempt > 1 {
                    assert_eq!(previous, Some(outside));
                }
                Ok(())
            },
            || Ok(Some(if attempts.get() == 1 { outside } else { wanted })),
            || clock.get(),
            |delay| clock.set(clock.get() + delay),
        )
        .unwrap();
        assert_eq!(attempts.get(), 2);
        assert_eq!(actual, Some(wanted));
        assert_eq!(clock.get() - started, AX_RETRY_INTERVAL + WINDOW_POLL);
    }

    #[test]
    fn placement_stops_at_its_deadline_with_the_last_observed_frame() {
        let wanted = LogicalRect {
            width: 900.0,
            height: 600.0,
            ..BELOW_MENU
        };
        let outside = LogicalRect {
            x: STAGE.x + STAGE.width + 27.0,
            ..wanted
        };
        let deadline = Instant::now();
        let actual = settle_window_placement(
            deadline,
            wanted,
            |frame| windows::frame_fits(frame, STAGE),
            |attempt, _| {
                assert_eq!(attempt, 1);
                Ok(())
            },
            || Ok(Some(outside)),
            || deadline,
            |_| panic!("placement already reached its deadline"),
        )
        .unwrap();
        assert_eq!(actual, Some(outside));
    }

    #[test]
    fn startup_retries_cannot_complete_within_the_deadline() {
        let mut attempts = [Err(kd_a11y::Error::CannotComplete), Ok(42)].into_iter();
        let result = retry_ax(Some(Instant::now() + Duration::from_secs(5)), || {
            attempts.next().expect("no extra accessibility requests")
        });
        assert_eq!(result.unwrap(), 42);

        let calls = Cell::new(0);
        let result = retry_ax(Some(Instant::now()), || {
            calls.set(calls.get() + 1);
            Err::<(), _>(kd_a11y::Error::CannotComplete)
        });
        assert!(matches!(result, Err(kd_a11y::Error::CannotComplete)));
        assert_eq!(calls.get(), 1);
    }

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
        let mut saved =
            SavedWindow::save(&registry, window(1), &[(7, SCREEN)], false, false, |_| {
                Ok(placement())
            })
            .unwrap();
        let record = journal.load(window(1)).unwrap().unwrap();
        assert_eq!(record.app_view, Some(AppViewPlacement::OriginalDisplay));
        assert_eq!(record.display.unwrap().id, 7);
        assert_eq!(record.placement.unwrap().bounds.x, 100.0);
        assert_eq!(record.placement.unwrap().bounds.y, 60.0);
        saved.moved = true;
        finish_windows(
            &registry,
            [saved],
            || {
                Ok(RestoreGeometry {
                    displays: vec![(7, MOVED)],
                    physical: vec![(1, PRIMARY), (7, MOVED)],
                })
            },
            |window, actual, area| {
                assert!(journal.load(window).unwrap().is_some());
                assert_eq!(area, MOVED);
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
            },
            || {
                assert!(journal.load(window(1)).unwrap().is_some());
                Ok(())
            },
        )
        .unwrap();
        assert!(journal.load(window(1)).unwrap().is_none());
    }

    #[test]
    fn startup_rechecks_app_view_frames_and_keeps_usable_match_positions() {
        let root = tempfile::tempdir().unwrap();
        {
            let registry = Registry::new(Arc::new(journal::Journal::new(root.path().into())));
            for (id, screen, is_new) in [
                (1, 7, false),
                (2, 8, false),
                (3, 7, true),
                (4, 7, true),
                (5, 7, false),
            ] {
                SavedWindow::save(
                    &registry,
                    window(id),
                    &[(screen, SCREEN)],
                    is_new,
                    false,
                    |_| Ok(placement()),
                )
                .unwrap();
            }
            for id in [6, 7] {
                registry
                    .journal
                    .write(&Record {
                        window: window(id),
                        placement: Some(placement()),
                        display: Some(journal::OriginalDisplay {
                            id: 7,
                            x: f64::from(SCREEN.x),
                            y: f64::from(SCREEN.y),
                        }),
                        ..Record::new(window(id))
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
        let restored = RefCell::new(Vec::new());
        let physical = [(1, PRIMARY), (7, MOVED)];
        journal::recover(
            &journal,
            |record, placement| {
                recover_virtual_placement(
                    record,
                    placement,
                    &physical,
                    |window| {
                        let x = match window.id.0 {
                            6 => 1550.0,  // Usable on a physical display.
                            7 => FRAME.x, // Still off the physical displays.
                            _ => panic!("app view recovery requires a frame restore"),
                        };
                        Ok(LogicalRect {
                            x,
                            y: 380.0,
                            ..FRAME
                        })
                    },
                    |record, placement| {
                        let id = record.window.id.0;
                        let (_, chosen) = virtual_restore_placement(record, placement, &physical)?;
                        let expected = if matches!(id, 1 | 5 | 7) {
                            (1500.0, 360.0)
                        } else {
                            (100.0, 60.0)
                        };
                        assert_eq!((chosen.bounds.x, chosen.bounds.y), expected);
                        assert_eq!(chosen.mode, WindowMode::Fullscreen);
                        restored.borrow_mut().push(id);
                        if id == 4 {
                            Err(kd_a11y::Error::PermissionDenied("macOS accessibility"))
                        } else {
                            Ok(())
                        }
                    },
                )
            },
            |_| Ok(()),
        )
        .unwrap();
        let remaining = journal.records().unwrap();
        assert_eq!(remaining.len(), 1);
        assert_eq!(remaining[0].window, window(4));
        let mut restored = restored.into_inner();
        restored.sort_unstable();
        assert_eq!(restored, [1, 2, 3, 4, 5, 7]);
    }

    #[test]
    fn retries_failed_restoration_after_removing_the_display() {
        let root = tempfile::tempdir().unwrap();
        let journal = Arc::new(journal::Journal::new(root.path().into()));
        let registry = Registry::new(journal.clone());
        let mut saved =
            SavedWindow::save(&registry, window(1), &[(7, SCREEN)], false, false, |_| {
                Ok(Placement {
                    mode: WindowMode::Normal,
                    ..placement()
                })
            })
            .unwrap();
        saved.moved = true;
        let removed = Cell::new(false);
        let attempts = Cell::new(0);
        finish_windows(
            &registry,
            [saved],
            || {
                let area = if removed.get() { MOVED } else { SCREEN };
                Ok(RestoreGeometry {
                    displays: vec![(7, area)],
                    physical: vec![(7, area)],
                })
            },
            |window, _, area| {
                attempts.set(attempts.get() + 1);
                assert!(journal.load(window).unwrap().is_some());
                if removed.get() {
                    assert_eq!(area, MOVED);
                    Ok(())
                } else {
                    assert_eq!(area, SCREEN);
                    Err(kd_a11y::Error::Platform(
                        "window did not accept the saved width".into(),
                    ))
                }
            },
            || {
                assert!(journal.load(window(1)).unwrap().is_some());
                removed.set(true);
                Ok(())
            },
        )
        .unwrap();
        assert_eq!(attempts.get(), 2);
        assert!(journal.records().unwrap().is_empty());
    }

    #[test]
    fn a_window_on_its_original_display_keeps_its_record_until_its_frame_is_restored() {
        let root = tempfile::tempdir().unwrap();
        let journal = Arc::new(journal::Journal::new(root.path().into()));
        let registry = Registry::new(journal.clone());
        let window = window(1);
        let mut original = placement();
        original.mode = WindowMode::Normal;
        original.normal_bounds = None;
        original.bounds.width = 680.0;
        let mut saved = SavedWindow::save(&registry, window, &[(7, SCREEN)], false, false, |_| {
            Ok(original)
        })
        .unwrap();
        saved.moved = true;
        let actual = Cell::new(LogicalRect {
            width: 800.0,
            ..original.bounds
        });
        assert!(window_on_display(actual.get(), SCREEN));
        let attempts = Cell::new(0);
        let accepts_size = Cell::new(false);
        let restore = |_, requested: Placement, area| {
            assert_eq!(area, SCREEN);
            assert_eq!(requested.bounds, original.bounds);
            attempts.set(attempts.get() + 1);
            if accepts_size.get() {
                actual.set(requested.bounds);
                Ok(())
            } else {
                Err(kd_a11y::Error::Platform("window kept its width".into()))
            }
        };
        assert_eq!(
            finish_windows(
                &registry,
                [saved],
                || Ok(RestoreGeometry {
                    displays: vec![(7, SCREEN)],
                    physical: vec![(7, SCREEN)],
                }),
                restore,
                || Ok(()),
            ),
            Err(Code::MoveFailed)
        );
        assert_eq!(attempts.get(), 2);
        assert!(journal.load(window).unwrap().is_some());

        let recover = || {
            journal::recover(
                &*journal,
                |record, placement| {
                    let physical = [(7, SCREEN)];
                    recover_virtual_placement(
                        record,
                        placement,
                        &physical,
                        |_| Ok(actual.get()),
                        |record, placement| {
                            let ((_, area), requested) =
                                virtual_restore_placement(record, placement, &physical)?;
                            restore(record.window, requested, area)
                        },
                    )
                },
                |_| Ok(()),
            )
            .unwrap();
        };
        recover();
        assert_eq!(attempts.get(), 3);
        assert!(journal.load(window).unwrap().is_some());
        accepts_size.set(true);
        recover();
        assert_eq!(attempts.get(), 4);
        assert_eq!(actual.get(), original.bounds);
        assert!(journal.load(window).unwrap().is_none());
    }
}
