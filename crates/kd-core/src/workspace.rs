//! Native application catalog and durable window placement changes.

use std::{
    collections::{BTreeMap, HashMap},
    path::{Path, PathBuf},
    sync::{Arc, Mutex},
    time::{Duration, SystemTime},
};

use image::ImageEncoder;
use kd_a11y::{
    LogicalRect,
    workspace::{
        self as native, InstalledApp, Placement, Process, RunningApp, Window, WindowMode, ZoomApp,
    },
};
use kd_proto::v1::{self as wire, Feature, WorkspaceStatus as Status};
use kd_session::runtime::{WorkspaceDesktop, WorkspaceGeometry, WorkspaceSelection};
use tokio::sync::broadcast;

use crate::{HostEvent, WorkspaceAdjustment};

#[cfg(all(target_os = "macos", feature = "input"))]
pub(crate) mod app_view;
pub mod journal;
#[cfg(all(target_os = "macos", feature = "input"))]
pub(crate) mod match_window;
#[cfg(all(target_os = "macos", feature = "input"))]
mod recovery;
use journal::{Record, Store};

/// A workspace backend and capture sources tied to one login.
#[cfg(target_os = "windows")]
pub struct ProxiedWorkspace {
    /// Capabilities available for this login.
    pub operations: Vec<Feature>,
    /// Authorized window and application operations.
    pub desktop: Box<dyn WorkspaceDesktop>,
    /// Starts captures on the interactive login.
    pub window_capture: Arc<kd_session::runtime::WorkspaceCaptureFactory>,
    /// Writes screenshots to the login's clipboard.
    pub screenshot: Arc<dyn kd_session::runtime::WorkspaceScreenshotBackend>,
    /// Tracks the private desktop's availability.
    pub available: tokio::sync::watch::Receiver<bool>,
}

/// Binds a new host session to its active interactive login.
#[cfg(target_os = "windows")]
#[async_trait::async_trait]
pub trait Provider: Send + Sync {
    /// Binds workspace resources before advertising workspace support.
    async fn acquire(
        &self,
        session: String,
        events: broadcast::Sender<HostEvent>,
    ) -> Option<ProxiedWorkspace>;
}

/// Workspace operations implemented by the native desktop.
pub fn operations() -> Vec<Feature> {
    let mut features = vec![
        Feature::WorkspaceList,
        Feature::WorkspaceSelect,
        Feature::WorkspaceScreenshot,
    ];
    if cfg!(feature = "input") {
        features.extend([
            Feature::WorkspaceOpenApp,
            Feature::WorkspaceNewWindow,
            Feature::WorkspaceCloseWindow,
            Feature::WorkspaceQuitApp,
            Feature::WorkspaceResize,
            Feature::WorkspaceZoom,
        ]);
    }
    if cfg!(feature = "clipboard") {
        features.push(Feature::WorkspaceClipboard);
    }
    features
}

/// Holds the workspace journal and coordinates window ownership within a desktop.
pub struct Registry {
    journal: Arc<dyn Store>,
    owners: Mutex<HashMap<Window, WindowOwner>>,
    icons: Mutex<HashMap<PathBuf, CachedIcon>>,
    #[cfg(target_os = "macos")]
    display_data_dir: Option<PathBuf>,
    #[cfg(all(target_os = "macos", feature = "input"))]
    window_moves: Mutex<()>,
    #[cfg(all(target_os = "macos", feature = "input"))]
    match_screen: Mutex<std::sync::Weak<MatchScreen>>,
}

enum WindowOwner {
    Workspace(String),
    #[cfg(all(target_os = "macos", feature = "input"))]
    Match(Arc<MatchScreen>),
    #[cfg(all(target_os = "macos", feature = "input"))]
    AppView,
}

/// One window matching lease, including its current native screen after a rebuild.
#[cfg(all(target_os = "macos", feature = "input"))]
struct MatchScreen {
    display: std::sync::atomic::AtomicU32,
    original_primary: u32,
}

#[cfg(all(target_os = "macos", feature = "input"))]
impl MatchScreen {
    fn new(original_primary: u32) -> Self {
        Self {
            display: 0.into(),
            original_primary,
        }
    }

    fn display(&self) -> u32 {
        self.display.load(std::sync::atomic::Ordering::Acquire)
    }

    fn set_display(&self, id: u32) {
        self.display.store(id, std::sync::atomic::Ordering::Release);
    }
}

type FileStamp = (SystemTime, u64);

struct CachedIcon {
    stamps: (Option<FileStamp>, Option<FileStamp>),
    png: Vec<u8>,
}

fn file_stamp(path: &Path) -> Option<FileStamp> {
    let metadata = std::fs::metadata(path).ok()?;
    Some((metadata.modified().ok()?, metadata.len()))
}

impl Registry {
    fn new(journal: Arc<dyn Store>) -> Self {
        Self {
            journal,
            owners: Mutex::default(),
            icons: Mutex::default(),
            #[cfg(target_os = "macos")]
            display_data_dir: None,
            #[cfg(all(target_os = "macos", feature = "input"))]
            window_moves: Mutex::default(),
            #[cfg(all(target_os = "macos", feature = "input"))]
            match_screen: Mutex::default(),
        }
    }

    /// Recovers existing placements and checks native window capture availability.
    #[cfg(target_os = "windows")]
    pub async fn open(journal: Arc<dyn Store>) -> Option<Arc<Self>> {
        Self::recover(Self::new(journal)).await
    }

    pub(crate) async fn open_local(data_dir: PathBuf) -> Option<Arc<Self>> {
        Self::recover(Self {
            #[cfg(target_os = "macos")]
            display_data_dir: Some(data_dir.clone()),
            ..Self::new(Arc::new(journal::Journal::new(data_dir)))
        })
        .await
    }

    #[cfg(target_os = "macos")]
    fn display_scope(&self) -> kd_capture::Result<kd_capture::VirtualDisplayScope> {
        self.display_data_dir.as_deref().map_or_else(
            || Ok(kd_capture::VirtualDisplayScope::default()),
            kd_capture::VirtualDisplayScope::for_data_dir,
        )
    }

    async fn recover(registry: Self) -> Option<Arc<Self>> {
        let (ready, result) = tokio::sync::oneshot::channel();
        std::thread::Builder::new()
            .name("workspace.recovery".into())
            .spawn(move || {
                if let Err(error) = kd_capture::with_platform_context(|| {
                    journal::recover(&*registry.journal, recover_native, |window| {
                        native::rect(window).map(drop)
                    })
                }) {
                    tracing::warn!(%error, "could not recover workspace journal");
                    let _ = ready.send(None);
                    return;
                }
                let registry = kd_capture::window_capture_supported().then(|| Arc::new(registry));
                let _ = ready.send(registry);
            })
            .map_err(|error| tracing::warn!(%error, "could not start workspace recovery"))
            .ok()?;
        match tokio::time::timeout(Duration::from_secs(10), result).await {
            Ok(Ok(registry)) => registry,
            _ => {
                tracing::warn!("workspace recovery or capability check did not finish");
                None
            }
        }
    }

    fn claim(&self, window: Window, session: &str) -> Result<(), Status> {
        self.claim_owner(window, WindowOwner::Workspace(session.to_owned()))
    }

    fn claim_owner(&self, window: Window, owner: WindowOwner) -> Result<(), Status> {
        match self.owners.lock().expect("window owners").entry(window) {
            std::collections::hash_map::Entry::Occupied(_) => Err(Status::Busy),
            std::collections::hash_map::Entry::Vacant(entry) => {
                entry.insert(owner);
                Ok(())
            }
        }
    }

    fn release(&self, window: Window, session: &str) {
        let mut owners = self.owners.lock().expect("window owners");
        if matches!(owners.get(&window), Some(WindowOwner::Workspace(owner)) if owner == session) {
            owners.remove(&window);
        }
    }

    #[cfg(all(target_os = "macos", feature = "input"))]
    fn owns_match(&self, window: Window, screen: &Arc<MatchScreen>) -> bool {
        matches!(self.owners.lock().expect("window owners").get(&window),
            Some(WindowOwner::Match(owner)) if Arc::ptr_eq(owner, screen))
    }

    #[cfg(all(target_os = "macos", feature = "input"))]
    fn release_match(&self, window: Window, screen: &Arc<MatchScreen>) {
        let mut owners = self.owners.lock().expect("window owners");
        if matches!(owners.get(&window), Some(WindowOwner::Match(owner)) if Arc::ptr_eq(owner, screen))
        {
            owners.remove(&window);
        }
    }

    #[cfg(all(target_os = "macos", feature = "input"))]
    fn claim_app_view(&self, window: Window) -> Result<Option<Arc<MatchScreen>>, Status> {
        let mut owners = self.owners.lock().expect("window owners");
        let matched = match owners.get(&window) {
            Some(WindowOwner::Match(screen)) => Some(screen.clone()),
            None => None,
            _ => return Err(Status::Busy),
        };
        owners.insert(window, WindowOwner::AppView);
        Ok(matched)
    }

    #[cfg(all(target_os = "macos", feature = "input"))]
    fn release_app_view(&self, window: Window, matched: Option<Arc<MatchScreen>>) {
        let mut owners = self.owners.lock().expect("window owners");
        if let Some(screen) = matched {
            owners.insert(window, WindowOwner::Match(screen));
        } else {
            owners.remove(&window);
        }
    }

    fn icon(&self, path: &Path, executable: Option<&Path>) -> Vec<u8> {
        let stamps = (file_stamp(path), executable.and_then(file_stamp));
        if let Some(icon) = self.icons.lock().expect("application icons").get(path)
            && icon.stamps == stamps
        {
            return icon.png.clone();
        }
        let icon = icon_png(path).unwrap_or_default();
        let mut icons = self.icons.lock().expect("application icons");
        if icons.len() >= 2048 && !icons.contains_key(path) {
            icons.clear();
        }
        icons.insert(
            path.into(),
            CachedIcon {
                stamps,
                png: icon.clone(),
            },
        );
        icon
    }
}

struct App {
    id: u64,
    path: PathBuf,
    executable: Option<PathBuf>,
    name: String,
    identifier: Option<String>,
    running: Vec<Process>,
}

impl App {
    fn key(&self) -> PathBuf {
        native::application_key(self.executable.as_deref().unwrap_or(&self.path))
    }
}

fn merge_apps(
    installed: Vec<InstalledApp>,
    running: Vec<RunningApp>,
    old_ids: &HashMap<PathBuf, u64>,
    mut next_id: impl FnMut() -> u64,
) -> (Vec<App>, HashMap<u32, (u64, Process)>) {
    let mut id = |key: &Path| old_ids.get(key).copied().unwrap_or_else(&mut next_id);
    let mut apps = BTreeMap::new();
    for app in installed {
        let key = native::application_key(app.executable.as_deref().unwrap_or(&app.path));
        apps.entry(key.clone()).or_insert_with(|| App {
            id: id(&key),
            path: app.path,
            executable: app.executable,
            name: bounded(app.name),
            identifier: app.identifier,
            running: Vec::new(),
        });
    }
    let mut by_pid = HashMap::new();
    for app in running {
        let key = native::application_key(&app.path);
        let entry = apps.entry(key.clone()).or_insert_with(|| App {
            id: id(&key),
            path: app.path,
            executable: None,
            name: bounded(app.name.clone()),
            identifier: None,
            running: Vec::new(),
        });
        if cfg!(target_os = "macos") {
            entry.name = bounded(app.name);
        }
        entry.identifier = app.identifier;
        entry.running.push(app.process);
        by_pid.insert(app.process.pid, (entry.id, app.process));
    }
    (apps.into_values().collect(), by_pid)
}

#[derive(Clone)]
struct Entry {
    info: wire::WorkspaceWindow,
    native: Window,
    foreground: bool,
}

/// A session's catalog, selected window and restorable changes.
pub struct Desktop {
    registry: Arc<Registry>,
    session: String,
    events: Option<broadcast::Sender<HostEvent>>,
    launch: fn(&Path) -> kd_a11y::Result<()>,
    apps: HashMap<u64, App>,
    windows: HashMap<u64, Entry>,
    selected: Option<Entry>,
    record: Option<Record>,
    zoom_owned: bool,
    zoom_target: Option<ZoomApp>,
    #[cfg(target_os = "macos")]
    virtual_display: Option<kd_capture::VirtualDisplay>,
    next: u64,
}

impl Desktop {
    fn refresh_apps(
        &mut self,
        discovered: &[kd_a11y::WindowInfo],
    ) -> (Vec<u64>, HashMap<u32, (u64, Process)>) {
        let installed = native::installed_apps();
        let running = native::running_apps(discovered, &installed);
        let old_ids = self.apps.values().map(|app| (app.key(), app.id)).collect();
        let (mut apps, by_pid) = merge_apps(installed, running, &old_ids, || self.id());
        apps.sort_by_cached_key(|app| (app.name.to_lowercase(), app.id));
        let ids = apps.iter().map(|app| app.id).collect();
        self.apps = apps.into_iter().map(|app| (app.id, app)).collect();
        (ids, by_pid)
    }

    fn app_summaries(&self, ids: Vec<u64>) -> Vec<wire::WorkspaceApp> {
        ids.into_iter()
            .map(|id| {
                let app = &self.apps[&id];
                wire::WorkspaceApp {
                    id,
                    name: app.name.clone(),
                    running: !app.running.is_empty(),
                    launchable: app.path.is_absolute(),
                    icon_png: self.registry.icon(&app.path, app.executable.as_deref()),
                    identifier: app.identifier.clone(),
                }
            })
            .collect()
    }
    /// Allocates the desktop state for a single authenticated session.
    pub fn new(
        registry: Arc<Registry>,
        session: String,
        events: Option<broadcast::Sender<HostEvent>>,
    ) -> Self {
        Self {
            registry,
            session,
            events,
            launch: native::launch,
            apps: HashMap::new(),
            windows: HashMap::new(),
            selected: None,
            record: None,
            zoom_owned: false,
            zoom_target: None,
            #[cfg(target_os = "macos")]
            virtual_display: None,
            next: 1,
        }
    }

    /// Uses the logged-in Windows shell to launch apps outside the helper job.
    #[cfg(target_os = "windows")]
    pub fn for_user_helper(registry: Arc<Registry>, session: String) -> Self {
        let mut desktop = Self::new(registry, session, None);
        desktop.launch = native::launch_in_user_shell;
        desktop
    }

    fn resolve_capture_target(&self, entry: &Entry) -> Result<kd_capture::WindowTarget, Status> {
        native::rect(entry.native).map_err(native_status)?;
        Ok(kd_capture::WindowTarget {
            id: entry.native.id.0,
            owner_pid: entry.native.owner.pid,
        })
    }

    /// Resolves a helper-owned catalog ID again immediately before capture.
    #[cfg(target_os = "windows")]
    pub fn capture_target(&self, id: u64) -> Result<kd_capture::WindowTarget, Status> {
        self.resolve_capture_target(self.window(id)?)
    }

    fn id(&mut self) -> u64 {
        let id = self.next;
        self.next += 1;
        id
    }

    fn window(&self, id: u64) -> Result<&Entry, Status> {
        self.windows
            .get(&id)
            .or_else(|| self.selected.as_ref().filter(|entry| entry.info.id == id))
            .ok_or(Status::WindowNotFound)
    }

    fn publish(&self) {
        if let Some(events) = &self.events {
            let _ = events.send(HostEvent::WorkspaceAdjusted {
                session_id: self.session.clone(),
                window: self.adjustment(),
            });
        }
    }

    /// Metadata for the local host panel while an original placement is saved.
    pub fn adjustment(&self) -> Option<WorkspaceAdjustment> {
        let record = self.record.filter(|record| record.placement.is_some())?;
        let entry = self
            .windows
            .values()
            .chain(self.selected.iter())
            .find(|entry| entry.native == record.window)?;
        Some(WorkspaceAdjustment {
            window_id: entry.info.id,
            title: entry.info.title.clone(),
            app_name: self
                .apps
                .get(&entry.info.app_id)
                .map_or_else(String::new, |app| app.name.clone()),
            virtual_display: self.virtual_display_active(),
        })
    }

    fn virtual_display_active(&self) -> bool {
        #[cfg(target_os = "macos")]
        return self.virtual_display.is_some();
        #[cfg(not(target_os = "macos"))]
        false
    }

    fn restore_position(&mut self) -> Status {
        let was_adjusted = self.record.is_some_and(|record| record.placement.is_some());
        let result = match &mut self.record {
            Some(record) => {
                journal::restore_placement(&*self.registry.journal, record, restore_native)
                    .map_err(journal::failure)
            }
            None => Ok(()),
        };
        #[cfg(target_os = "macos")]
        self.virtual_display.take();
        if was_adjusted {
            self.publish();
        }
        status(result)
    }

    fn claim(&mut self, window: Window) -> Result<(), Status> {
        if let Some(record) = self.record {
            return (record.window == window).then_some(()).ok_or(Status::Busy);
        }
        self.registry.claim(window, &self.session)?;
        let saved = self.registry.journal.load(window).and_then(|record| {
            let mut record = record.unwrap_or_else(|| Record::new(window));
            if record.app_view.is_some() {
                journal::restore_placement(&*self.registry.journal, &mut record, restore_native)?;
            }
            Ok(record)
        });
        match saved {
            Ok(record) => {
                self.record = Some(record);
                Ok(())
            }
            Err(error) => {
                self.registry.release(window, &self.session);
                Err(journal::failure(error))
            }
        }
    }

    fn release(&mut self) {
        if let Some(record) = self.record.take() {
            self.registry.release(record.window, &self.session);
        }
        self.zoom_owned = false;
        self.zoom_target = None;
    }

    fn save_placement(
        &mut self,
        placement: Placement,
        display: Option<journal::OriginalDisplay>,
    ) -> Result<(), Status> {
        let mut record = self.record.expect("claimed window");
        record.placement = Some(placement);
        record.display = display;
        self.registry
            .journal
            .write(&record)
            .map_err(journal::failure)?;
        self.record = Some(record);
        self.publish();
        Ok(())
    }

    fn adjust(&mut self, entry: Entry, screen: &wire::WorkspaceScreen) -> Result<(), Status> {
        let continuing = self.record.is_some_and(|record| record.placement.is_some());
        self.claim(entry.native)?;
        let result = self.adjust_owned(entry, screen, continuing);
        if self
            .record
            .is_some_and(|record| record.placement.is_none() && record.zoom == 0)
        {
            self.release();
        }
        result
    }

    fn zoom_state(&self, id: u64, identifier: String) -> Option<wire::WorkspaceZoomState> {
        let window = self.window(id).ok()?.native;
        Some(wire::WorkspaceZoomState {
            app_identifier: identifier,
            level: self
                .record
                .filter(|record| record.window == window)
                .map_or(0, |record| record.zoom),
            input_id: 0,
        })
    }

    fn zoom_app(&self, id: u64) -> Option<(&str, ZoomApp)> {
        let entry = self.window(id).ok()?;
        let identifier = self.apps.get(&entry.info.app_id)?.identifier.as_deref()?;
        Some((identifier, ZoomApp::from_identifier(identifier)?))
    }

    fn change_zoom(&mut self, app: ZoomApp, level: i32) -> Result<(), Status> {
        let record = self.record.as_mut().expect("claimed window");
        let store = &*self.registry.journal;
        let window = record.window;
        let mut updated = *record;
        zoom_steps(
            &mut record.zoom,
            level,
            |increase| native::zoom_step(window, app, increase).map_err(native_status),
            |level| {
                updated.zoom = level;
                updated.update(store).map_err(journal::failure)
            },
        )
    }

    fn claim_zoom(&mut self, window: Window, app: ZoomApp) -> Result<(), Status> {
        self.claim(window)?;
        self.zoom_target = Some(app);
        if !self.zoom_owned {
            self.change_zoom(app, 0)?;
            self.zoom_owned = true;
        }
        Ok(())
    }

    fn restore_zoom(&mut self) {
        if self.record.is_some_and(|record| record.zoom != 0)
            && let Some(app) = self.zoom_target
            && let Err(status) = self.change_zoom(app, 0)
        {
            tracing::debug!(?status, "workspace zoom restoration deferred");
        }
    }

    fn adjust_owned(
        &mut self,
        entry: Entry,
        screen: &wire::WorkspaceScreen,
        continuing: bool,
    ) -> Result<(), Status> {
        let window = entry.native;
        if !continuing {
            journal::restore_placement(
                &*self.registry.journal,
                self.record.as_mut().expect("claimed window"),
                restore_native,
            )
            .map_err(journal::failure)?;
        }
        let placement = native::placement(window).map_err(native_status)?;
        let area = work_area(window, placement.bounds)?;
        let ratio = f64::from(screen.width) / f64::from(screen.height);
        let request = fit(placement.bounds, area, ratio, 1.0);
        if placement.mode == WindowMode::Normal && same_rect(placement.bounds, request) {
            return Ok(());
        }
        if !continuing {
            self.save_placement(placement, None)?;
        }
        let result = self
            .apply_size(window, placement, area, ratio, |window, bounds| {
                native::resize(window, bounds).map(|actual| (actual, true))
            })
            .map(drop);
        if result.is_err() && !continuing {
            let status = self.restore();
            if status != Status::Success {
                tracing::warn!(?status, "failed window adjustment left a pending restore");
            }
        }
        result
    }

    fn apply_size(
        &mut self,
        window: Window,
        placement: Placement,
        area: LogicalRect,
        ratio: f64,
        apply_frame: impl Fn(Window, LogicalRect) -> kd_a11y::Result<(LogicalRect, bool)>,
    ) -> Result<LogicalRect, Status> {
        let anchor = if placement.mode == WindowMode::Normal {
            placement.bounds
        } else {
            let normal = native::exit_special(window).map_err(native_status)?;
            if let Some(record) = &mut self.record
                && let Some(saved) = record.placement
                && saved.mode == WindowMode::Fullscreen
                && saved.normal_bounds.is_none()
            {
                let updated = Record {
                    placement: Some(Placement {
                        normal_bounds: Some(normal),
                        ..saved
                    }),
                    ..*record
                };
                self.registry
                    .journal
                    .write(&updated)
                    .map_err(journal::failure)?;
                *record = updated;
            }
            normal
        };
        let wanted = fit(anchor, area, ratio, 1.0);
        let (mut actual, resizable) = apply_frame(window, wanted).map_err(native_status)?;
        if !resizable {
            return Ok(actual);
        }
        if actual.width > wanted.width + 2.0 {
            let minimum = fit(anchor, area, ratio, actual.width);
            if !same_rect(actual, minimum) {
                (actual, _) = apply_frame(window, minimum).map_err(native_status)?;
            }
        }
        if actual.height > area.height + 2.0
            || (actual.height - wanted.height).abs() > 2.0
            || actual.width < wanted.width - 2.0
        {
            return Err(Status::SystemDenied);
        }
        Ok(actual)
    }
    #[cfg(target_os = "macos")]
    fn attach_virtual_display(
        &mut self,
        id: u64,
        screen: &wire::WorkspaceScreen,
    ) -> Result<kd_session::runtime::WorkspaceDisplay, Status> {
        let window = self.window(id)?.native;
        let continuing = self.record.is_some();
        self.claim(window)?;
        if let Some(display) = &self.virtual_display {
            if display.requested_size() == (screen.width, screen.height) {
                let bounds = display.bounds().map_err(|_| Status::Unavailable)?;
                if inside(
                    native::rect(window).map_err(native_status)?,
                    as_logical(bounds),
                ) {
                    return Ok(kd_session::runtime::WorkspaceDisplay {
                        id: display.id(),
                        bounds,
                    });
                }
            }
            let status = self.restore_position();
            if status != Status::Success {
                return Err(status);
            }
        } else if !continuing {
            let status = self.restore_position();
            if status != Status::Success {
                return Err(status);
            }
        }

        // Check AX access and save the physical frame before creating or moving anything.
        let placement = native::placement(window).map_err(native_status)?;
        let saved = self
            .record
            .and_then(|record| record.placement)
            .unwrap_or(placement);
        let origin = original_display(saved.bounds)?;
        self.save_placement(saved, Some(origin))?;
        let display = self
            .registry
            .display_scope()
            .and_then(|scope| scope.workspace(screen.width, screen.height))
            .map_err(|error| {
                tracing::warn!(%error, "macOS virtual display creation failed");
                Status::Unavailable
            })?;
        let bounds = display.bounds().map_err(|_| Status::Unavailable)?;
        let id = display.id();
        self.virtual_display = Some(display);
        let area = as_logical(bounds);
        let ratio = f64::from(screen.width) / f64::from(screen.height);
        let actual = self.apply_size(window, placement, area, ratio, native::move_and_resize)?;
        if !inside(actual, area) {
            return Err(Status::SystemDenied);
        }
        self.publish();
        Ok(kd_session::runtime::WorkspaceDisplay { id, bounds })
    }
}

impl WorkspaceDesktop for Desktop {
    fn catalog(&mut self) -> Result<wire::WorkspaceCatalog, Status> {
        let started = std::time::Instant::now();
        let discovered = native::list_windows().map_err(native_status)?;
        let old_windows: HashMap<_, _> = self
            .windows
            .values()
            .map(|window| (window.native, window.info.id))
            .collect();
        let (ids, by_pid) = self.refresh_apps(&discovered);
        let apps_wire = self.app_summaries(ids);

        let mut windows = Vec::new();
        self.windows.clear();
        for observed in discovered.into_iter().take(4096) {
            let Some(&(app_id, owner)) = by_pid.get(&observed.pid) else {
                continue;
            };
            let native = Window {
                id: observed.id,
                owner,
            };
            let id = old_windows
                .get(&native)
                .copied()
                .or_else(|| {
                    self.selected
                        .as_ref()
                        .filter(|entry| entry.native == native)
                        .map(|entry| entry.info.id)
                })
                .unwrap_or_else(|| self.id());
            let info = wire::WorkspaceWindow {
                id,
                app_id,
                title: bounded(observed.title),
                minimized: observed.is_minimized,
            };
            self.windows.insert(
                id,
                Entry {
                    info: info.clone(),
                    native,
                    foreground: observed.is_foreground,
                },
            );
            windows.push(info);
        }
        tracing::debug!(
            apps = self.apps.len(), windows = windows.len(), elapsed = ?started.elapsed(),
            "workspace catalog refreshed"
        );
        Ok(wire::WorkspaceCatalog {
            apps: apps_wire,
            windows,
        })
    }

    fn select(&mut self, id: u64) -> Result<WorkspaceSelection, Status> {
        let entry = self.window(id)?.clone();
        #[cfg(target_os = "macos")]
        if entry.native.owner.pid == std::process::id() {
            return Err(Status::Unsupported);
        }
        let capture = self.resolve_capture_target(&entry)?;
        self.selected = Some(entry.clone());
        Ok(WorkspaceSelection {
            capture,
            window: entry.info,
        })
    }

    fn geometry(&self, id: u64) -> Result<WorkspaceGeometry, Status> {
        let rect = native::rect(self.window(id)?.native).map_err(native_status)?;
        Ok(WorkspaceGeometry {
            x: rect.x,
            y: rect.y,
            width: rect.width,
            height: rect.height,
        })
    }

    fn focus(&mut self, id: u64, allow_input: bool) -> Status {
        status(
            self.window(id).and_then(|entry| {
                native::activate(entry.native, allow_input).map_err(native_status)
            }),
        )
    }

    fn resize(&mut self, id: u64, screen: &wire::WorkspaceScreen) -> Status {
        status(
            self.window(id)
                .cloned()
                .and_then(|entry| self.adjust(entry, screen)),
        )
    }

    fn restore(&mut self) -> Status {
        if self.record.is_none() {
            return Status::Success;
        }
        self.restore_zoom();
        let status = self.restore_position();
        if status == Status::Success {
            self.release();
        }
        status
    }

    #[cfg(target_os = "macos")]
    fn move_to_virtual_display(
        &mut self,
        id: u64,
        screen: &wire::WorkspaceScreen,
    ) -> Result<kd_session::runtime::WorkspaceDisplay, Status> {
        let result = self.attach_virtual_display(id, screen);
        if result.is_err() {
            let status = self.restore_position();
            if status != Status::Success {
                tracing::warn!(?status, "virtual display fallback left placement pending");
            }
        }
        result
    }

    #[cfg(target_os = "macos")]
    fn discard_virtual_display(&mut self) -> Status {
        self.restore_position()
    }

    fn adjusted(&self, id: u64) -> bool {
        self.window(id).ok().is_some_and(|entry| {
            self.record
                .is_some_and(|record| record.window == entry.native && record.placement.is_some())
        })
    }

    fn prepare_zoom(&mut self, id: u64, allow_input: bool) -> Option<wire::WorkspaceZoomState> {
        let (identifier, app) = self.zoom_app(id)?;
        let identifier = identifier.to_owned();
        let window = self.window(id).ok()?.native;
        if allow_input && let Err(status) = self.claim_zoom(window, app) {
            tracing::debug!(?status, "outstanding workspace zoom remains pending");
        }
        self.zoom_state(id, identifier)
    }

    fn zoom(
        &mut self,
        id: u64,
        level: i32,
        relative: bool,
    ) -> (Status, Option<wire::WorkspaceZoomState>) {
        let Some((identifier, app)) = self.zoom_app(id) else {
            return (Status::Unsupported, None);
        };
        let identifier = identifier.to_owned();
        let result = self
            .window(id)
            .map(|entry| entry.native)
            .and_then(|window| {
                self.claim_zoom(window, app)?;
                let current = self.record.expect("claimed window").zoom;
                let limit = kd_session::runtime::WORKSPACE_ZOOM_LIMIT;
                let level = if relative {
                    (current + level).clamp(-limit, limit)
                } else {
                    level
                };
                self.change_zoom(app, level)
            });
        (status(result), self.zoom_state(id, identifier))
    }

    fn app_action(&mut self, action: Feature, id: u64) -> Status {
        let Some(app) = self.apps.get(&id) else {
            return Status::AppNotFound;
        };
        if action == Feature::WorkspaceOpenApp {
            if !app.path.is_absolute() {
                return Status::Unsupported;
            }
            return status((self.launch)(&app.path).map_err(native_status));
        }
        let owners: Vec<_> = app
            .running
            .iter()
            .copied()
            .filter(|owner| native::process(owner.pid).ok() == Some(*owner))
            .collect();
        if owners.is_empty() {
            return if app.running.is_empty() {
                Status::Unsupported
            } else {
                Status::AppNotFound
            };
        }
        match action {
            Feature::WorkspaceNewWindow => {
                let preferred = self
                    .selected
                    .iter()
                    .chain(self.windows.values().filter(|window| window.foreground))
                    .chain(self.windows.values())
                    .find(|entry| {
                        entry.info.app_id == id
                            && owners.contains(&entry.native.owner)
                            && native::rect(entry.native).is_ok()
                    });
                let owner = preferred.map_or(owners[0], |entry| entry.native.owner);
                status(
                    native::new_window(owner, preferred.map(|entry| entry.native))
                        .map_err(native_status),
                )
            }
            Feature::WorkspaceQuitApp => {
                if self
                    .record
                    .is_some_and(|record| owners.contains(&record.window.owner))
                {
                    self.restore_zoom();
                }
                let windows: Vec<_> = match native::list_windows() {
                    Ok(windows) => windows
                        .into_iter()
                        .filter_map(|item| {
                            let owner = owners.iter().find(|owner| owner.pid == item.pid)?;
                            Some(Window {
                                id: item.id,
                                owner: *owner,
                            })
                        })
                        .collect(),
                    Err(error) => return native_status(error),
                };
                let mut result = Status::Unsupported;
                for owner in owners {
                    match status(native::quit(owner, &windows).map_err(native_status)) {
                        Status::Success => result = Status::Success,
                        Status::Unsupported | Status::WindowNotFound => (),
                        failure => return failure,
                    }
                }
                result
            }
            _ => Status::Unsupported,
        }
    }

    fn close_window(&mut self, id: u64) -> Status {
        let window = match self.window(id) {
            Ok(entry) => entry.native,
            Err(status) => return status,
        };
        if self.record.is_some_and(|record| record.window == window) {
            self.restore_zoom();
        }
        status(native::close(window).map_err(native_status))
    }
}

impl Drop for Desktop {
    fn drop(&mut self) {
        let _ = self.restore();
        self.release();
    }
}

fn restore_native(record: Record, placement: Placement) -> kd_a11y::Result<()> {
    #[cfg(target_os = "macos")]
    if record.display.is_some() || record.app_view.is_some() {
        let physical = kd_capture::macos_physical_bounds().map_err(restore_display_error)?;
        return restore_virtual_native(record, placement, &physical);
    }
    native::restore(record.window, placement)
}

fn recover_native(record: Record, placement: Placement) -> kd_a11y::Result<()> {
    #[cfg(target_os = "macos")]
    if record.display.is_some() || record.app_view.is_some() {
        let physical = kd_capture::macos_physical_bounds().map_err(restore_display_error)?;
        return recover_virtual_placement(
            record,
            placement,
            &physical,
            native::rect,
            |record, placement| restore_virtual_native(record, placement, &physical),
        );
    }
    restore_native(record, placement)
}

#[cfg(target_os = "macos")]
fn restore_display_error(error: kd_capture::CaptureError) -> kd_a11y::Error {
    kd_a11y::Error::Platform(error.to_string())
}

#[cfg(target_os = "macos")]
fn restore_virtual_native(
    record: Record,
    placement: Placement,
    physical: &[(u32, kd_capture::Rect)],
) -> kd_a11y::Result<()> {
    let ((_, area), placement) = virtual_restore_placement(record, placement, physical)?;
    if record.app_view.is_some() {
        restore_app_view_native(record.window, placement, area)?;
        if record.app_view_minimized {
            native::set_window_minimized(record.window, true)?;
        }
        return Ok(());
    }
    restore_within_display(
        record.window,
        placement,
        area,
        native::restore,
        native::rect,
    )
}

#[cfg(target_os = "macos")]
fn map_placement(placement: Placement, map: impl Fn(LogicalRect) -> LogicalRect) -> Placement {
    Placement {
        bounds: map(placement.bounds),
        normal_bounds: placement.normal_bounds.map(map),
        ..placement
    }
}

#[cfg(target_os = "macos")]
fn place_on_display(placement: Placement, area: LogicalRect, clamp: bool) -> Placement {
    map_placement(placement, |rect| {
        let (x, y, width, height) = if clamp {
            let width = rect.width.min(area.width);
            let height = rect.height.min(area.height);
            (
                rect.x.clamp(0.0, area.width - width),
                rect.y.clamp(0.0, area.height - height),
                width,
                height,
            )
        } else {
            (rect.x, rect.y, rect.width, rect.height)
        };
        LogicalRect {
            x: area.x + x,
            y: area.y + y,
            width,
            height,
        }
    })
}

#[cfg(target_os = "macos")]
fn virtual_restore_placement(
    record: Record,
    placement: Placement,
    displays: &[(u32, kd_capture::Rect)],
) -> kd_a11y::Result<((u32, kd_capture::Rect), Placement)> {
    let saved_display = record
        .display
        .filter(|_| record.app_view != Some(journal::AppViewPlacement::NewWindow))
        .and_then(|original| displays.iter().find(|(id, _)| *id == original.id));
    let display = saved_display
        .or_else(|| displays.first())
        .copied()
        .ok_or_else(|| kd_a11y::Error::Unavailable("physical display".into()))?;
    let mut relative = placement;
    if record.app_view.is_none()
        && let Some(original) = record.display
    {
        // Older records contain absolute coordinates in the saved desktop arrangement.
        relative = map_placement(placement, |bounds| LogicalRect {
            x: bounds.x - original.x,
            y: bounds.y - original.y,
            ..bounds
        });
    }
    Ok((
        display,
        place_on_display(relative, as_logical(display.1), saved_display.is_none()),
    ))
}

#[cfg(target_os = "macos")]
fn window_on_display(bounds: LogicalRect, area: kd_capture::Rect) -> bool {
    let area = as_logical(area);
    let x = bounds.x + bounds.width.min(area.width) / 2.0;
    let title_y = bounds.y + bounds.height.min(24.0) / 2.0;
    let center_y = bounds.y + bounds.height.min(area.height) / 2.0;
    let vertical = area.y..area.y + area.height;
    bounds.width > 0.0
        && bounds.height > 0.0
        && (area.x..area.x + area.width).contains(&x)
        && vertical.contains(&title_y)
        && vertical.contains(&center_y)
}

#[cfg(target_os = "macos")]
fn recover_virtual_placement(
    record: Record,
    placement: Placement,
    physical: &[(u32, kd_capture::Rect)],
    rect: impl FnOnce(Window) -> kd_a11y::Result<LogicalRect>,
    restore: impl FnOnce(Record, Placement) -> kd_a11y::Result<()>,
) -> kd_a11y::Result<()> {
    if record.app_view.is_some() {
        return restore(record, placement);
    }
    let bounds = rect(record.window)?;
    if let Some((display_id, _)) = physical
        .iter()
        .find(|(_, area)| window_on_display(bounds, *area))
    {
        tracing::info!(
            window_id = record.window.id.0,
            pid = record.window.owner.pid,
            display_id,
            "workspace window already on a physical display"
        );
        return Ok(());
    }
    restore(record, placement)
}

#[cfg(target_os = "macos")]
fn restore_within_display(
    window: Window,
    placement: Placement,
    area: kd_capture::Rect,
    restore: impl FnOnce(Window, Placement) -> kd_a11y::Result<()>,
    rect: impl FnOnce(Window) -> kd_a11y::Result<LogicalRect>,
) -> kd_a11y::Result<()> {
    let Err(error) = restore(window, placement) else {
        return Ok(());
    };
    if placement.mode == WindowMode::Normal
        && matches!(
            error,
            kd_a11y::Error::Platform(_)
                | kd_a11y::Error::CannotComplete
                | kd_a11y::Error::Unavailable(_)
                | kd_a11y::Error::Unsupported(_)
                | kd_a11y::Error::StaleElement
        )
    {
        match rect(window) {
            Ok(bounds) if window_on_display(bounds, area) => {
                tracing::warn!(
                    window_id = window.id.0, pid = window.owner.pid, %error,
                    requested = ?placement.bounds, ?bounds,
                    "workspace window restored with a constrained frame"
                );
                return Ok(());
            }
            Err(kd_a11y::Error::WindowNotFound) => return Err(kd_a11y::Error::WindowNotFound),
            _ => {}
        }
    }
    Err(error)
}

#[cfg(target_os = "macos")]
fn restore_app_view_native(
    window: Window,
    mut placement: Placement,
    area: kd_capture::Rect,
) -> kd_a11y::Result<()> {
    if placement.mode == WindowMode::Fullscreen {
        native::exit_special(window)?;
        // An interruption during fullscreen exit can leave only the original fullscreen frame.
        placement.normal_bounds.get_or_insert(placement.bounds);
    }
    let restored = native::restore_on_display(window, placement, as_logical(area));
    if matches!(restored, Err(ref error) if !matches!(error, kd_a11y::Error::WindowNotFound))
        && matches!(native::rect(window), Err(kd_a11y::Error::WindowNotFound))
    {
        return Err(kd_a11y::Error::WindowNotFound);
    }
    restored
}

#[cfg(target_os = "macos")]
fn as_logical(rect: kd_capture::Rect) -> LogicalRect {
    LogicalRect {
        x: f64::from(rect.x),
        y: f64::from(rect.y),
        width: f64::from(rect.width),
        height: f64::from(rect.height),
    }
}

#[cfg(target_os = "macos")]
fn original_display(bounds: LogicalRect) -> Result<journal::OriginalDisplay, Status> {
    let screens = kd_capture::macos_physical_bounds().map_err(|_| Status::Unavailable)?;
    let area = containing_area(bounds, screens.iter().map(|&(_, rect)| as_logical(rect)))
        .ok_or(Status::Unavailable)?;
    let (id, _) = screens
        .into_iter()
        .find(|&(_, rect)| same_rect(as_logical(rect), area))
        .ok_or(Status::Unavailable)?;
    Ok(journal::OriginalDisplay {
        id,
        x: area.x,
        y: area.y,
    })
}

#[cfg(target_os = "macos")]
fn inside(window: LogicalRect, display: LogicalRect) -> bool {
    window.x >= display.x - 1.0
        && window.y >= display.y - 1.0
        && window.x + window.width <= display.x + display.width + 1.0
        && window.y + window.height <= display.y + display.height + 1.0
}

fn zoom_steps(
    current: &mut i32,
    requested: i32,
    mut inject: impl FnMut(bool) -> Result<(), Status>,
    mut persist: impl FnMut(i32) -> Result<(), Status>,
) -> Result<(), Status> {
    while *current != requested {
        let direction = (requested - *current).signum();
        match inject(direction > 0) {
            Ok(()) => *current += direction,
            Err(Status::WindowNotFound) => {
                *current = 0;
                persist(0)?;
                return Err(Status::WindowNotFound);
            }
            Err(status) => return Err(status),
        }
        persist(*current)?;
    }
    Ok(())
}

fn bounded(mut value: String) -> String {
    value.truncate(value.floor_char_boundary(512));
    value
}

fn icon_png(path: &Path) -> Option<Vec<u8>> {
    let mut png = Vec::new();
    #[cfg(target_os = "macos")]
    let rgba = kd_capture::macos_application_icon(path)?;
    #[cfg(target_os = "windows")]
    let rgba = native::icon(path)?;
    image::codecs::png::PngEncoder::new(&mut png)
        .write_image(&rgba, 32, 32, image::ExtendedColorType::Rgba8)
        .ok()?;
    Some(png)
}

fn native_status(error: kd_a11y::Error) -> Status {
    tracing::debug!(%error, "workspace desktop action failed");
    match error {
        kd_a11y::Error::PermissionDenied(_) => Status::PermissionDenied,
        kd_a11y::Error::Unsupported(_) => Status::Unsupported,
        kd_a11y::Error::WindowNotFound | kd_a11y::Error::StaleElement => Status::WindowNotFound,
        kd_a11y::Error::InvalidInput(_) => Status::InvalidRequest,
        _ => Status::SystemDenied,
    }
}

fn status(result: Result<(), Status>) -> Status {
    result.err().unwrap_or(Status::Success)
}

#[cfg(target_os = "macos")]
fn work_area(_: Window, current: LogicalRect) -> Result<LogicalRect, Status> {
    let areas = kd_capture::macos_work_areas().map_err(|error| match error {
        kd_capture::CaptureError::Timeout(_) => Status::Timeout,
        _ => Status::Unavailable,
    })?;
    let areas = areas.into_iter().map(|area| LogicalRect {
        x: f64::from(area.x),
        y: f64::from(area.y),
        width: f64::from(area.width),
        height: f64::from(area.height),
    });
    containing_area(current, areas).ok_or(Status::Unavailable)
}

#[cfg(target_os = "windows")]
fn work_area(window: Window, _: LogicalRect) -> Result<LogicalRect, Status> {
    native::work_area(window).map_err(native_status)
}

#[cfg(any(target_os = "macos", test))]
fn containing_area(
    current: LogicalRect,
    areas: impl Iterator<Item = LogicalRect>,
) -> Option<LogicalRect> {
    let rank = |area: LogicalRect| {
        let dx = (current.x - (area.x + area.width)).max(area.x - (current.x + current.width));
        let dy = (current.y - (area.y + area.height)).max(area.y - (current.y + current.height));
        let overlap =
            ((current.x + current.width).min(area.x + area.width) - current.x.max(area.x)).max(0.0)
                * ((current.y + current.height).min(area.y + area.height) - current.y.max(area.y))
                    .max(0.0);
        (overlap, dx.max(0.0).hypot(dy.max(0.0)))
    };
    areas.max_by(|a, b| {
        let a = rank(*a);
        let b = rank(*b);
        a.0.total_cmp(&b.0).then(b.1.total_cmp(&a.1))
    })
}

fn fit(anchor: LogicalRect, area: LogicalRect, ratio: f64, minimum_width: f64) -> LogicalRect {
    let height = area.height.min(area.width / ratio).floor().max(1.0);
    let width = (height * ratio).round().min(area.width).max(minimum_width);
    LogicalRect {
        x: anchor
            .x
            .clamp(area.x, area.x + (area.width - width).max(0.0))
            .round(),
        y: anchor
            .y
            .clamp(area.y, area.y + (area.height - height).max(0.0))
            .round(),
        width,
        height,
    }
}

fn same_rect(a: LogicalRect, b: LogicalRect) -> bool {
    [
        (a.x, b.x),
        (a.y, b.y),
        (a.width, b.width),
        (a.height, b.height),
    ]
    .into_iter()
    .all(|(a, b)| (a - b).abs() <= 1.0)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn interrupted_zoom_unwinds_only_steps_previously_delivered() {
        let mut level = 0;
        let mut keys = Vec::new();
        let mut recorded = Vec::new();
        zoom_steps(
            &mut level,
            2,
            |increase| {
                keys.push(increase);
                Ok(())
            },
            |level| {
                recorded.push(level);
                Ok(())
            },
        )
        .unwrap();
        assert_eq!(recorded, [1, 2]);
        let mut attempts = 0;
        let result = zoom_steps(
            &mut level,
            0,
            |increase| {
                attempts += 1;
                if attempts > 1 {
                    return Err(Status::SystemDenied);
                }
                keys.push(increase);
                Ok(())
            },
            |level| {
                recorded.push(level);
                Ok(())
            },
        );
        assert_eq!(result, Err(Status::SystemDenied));
        assert_eq!((level, recorded.last()), (1, Some(&1)));

        let mut reconnected = *recorded.last().unwrap();
        zoom_steps(
            &mut reconnected,
            0,
            |increase| {
                keys.push(increase);
                Ok(())
            },
            |_| Ok(()),
        )
        .unwrap();
        assert_eq!(reconnected, 0);
        assert_eq!(keys, [true, true, false, false]);
    }

    #[test]
    fn unknown_ids_cannot_bypass_the_launch_catalog() {
        let dir = tempfile::tempdir().unwrap();
        let registry = Arc::new(Registry::new(Arc::new(journal::Journal::new(
            dir.path().into(),
        ))));
        let (events, _) = broadcast::channel(1);
        let mut desktop = Desktop::new(registry, "test".into(), Some(events));
        desktop.apps.insert(
            2,
            App {
                id: 2,
                path: PathBuf::from("not-launchable"),
                executable: None,
                name: "Notes".into(),
                identifier: None,
                running: Vec::new(),
            },
        );
        assert_eq!(
            desktop.app_action(Feature::WorkspaceOpenApp, 9),
            Status::AppNotFound
        );
        assert_eq!(
            desktop.app_action(Feature::WorkspaceOpenApp, 2),
            Status::Unsupported
        );
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn workspace_selection_rejects_own_window() {
        let directory = tempfile::tempdir().unwrap();
        let registry = Arc::new(Registry::new(Arc::new(journal::Journal::new(
            directory.path().into(),
        ))));
        let mut desktop = Desktop::new(registry, "test".into(), None);
        desktop.windows.insert(
            1,
            Entry {
                info: wire::WorkspaceWindow {
                    id: 1,
                    ..Default::default()
                },
                native: Window {
                    id: kd_a11y::WindowId(u64::MAX),
                    owner: Process {
                        pid: std::process::id(),
                        started: 0,
                    },
                },
                foreground: false,
            },
        );

        assert!(matches!(desktop.select(1), Err(Status::Unsupported)));
        assert!(desktop.selected.is_none());
    }

    #[test]
    fn shortcuts_and_processes_with_the_same_executable_share_one_app_id() {
        let executable = PathBuf::from("Apps/notepad.exe");
        let other = PathBuf::from("Other/notepad.exe");
        let process = Process {
            pid: 10,
            started: 20,
        };
        let shortcut = InstalledApp {
            path: PathBuf::from("Start/Notepad.lnk"),
            name: "Notepad".into(),
            executable: Some(executable.clone()),
            identifier: Some("notepad.exe".into()),
        };
        let second_shortcut = InstalledApp {
            path: PathBuf::from("Start/Text editor.lnk"),
            ..shortcut.clone()
        };
        let running = vec![
            RunningApp {
                path: executable.clone(),
                name: "notepad".into(),
                identifier: Some("notepad.exe".into()),
                process,
            },
            RunningApp {
                path: other,
                name: "notepad".into(),
                identifier: Some("notepad.exe".into()),
                process: Process {
                    pid: 11,
                    started: 21,
                },
            },
        ];
        let old_ids = HashMap::from([(native::application_key(&executable), 7)]);
        let (apps, by_pid) = merge_apps(
            vec![shortcut.clone(), second_shortcut],
            running,
            &old_ids,
            || 8,
        );
        assert_eq!(apps.len(), 2);
        assert_eq!(by_pid.get(&10), Some(&(7, process)));
        assert_eq!(by_pid.get(&11).unwrap().0, 8);
        let app = apps.iter().find(|app| app.id == 7).unwrap();
        assert_eq!(app.path, shortcut.path);
        assert_eq!(app.running, [process]);
    }

    fn rect(x: f64, y: f64, width: f64, height: f64) -> LogicalRect {
        LogicalRect {
            x,
            y,
            width,
            height,
        }
    }

    #[test]
    fn viewport_fit_respects_orientation_and_app_minimum_width() {
        let area = rect(0.0, 25.0, 1200.0, 750.0);
        let window = rect(1000.0, 100.0, 600.0, 400.0);
        assert_eq!(fit(window, area, 0.5, 1.0), rect(825.0, 25.0, 375.0, 750.0));
        assert_eq!(
            fit(window, area, 0.5, 520.0),
            rect(680.0, 25.0, 520.0, 750.0)
        );
        assert_eq!(fit(window, area, 2.0, 1.0), rect(0.0, 100.0, 1200.0, 600.0));
    }

    #[test]
    fn multiplatform_layout_uses_most_overlapping_then_nearest_display() {
        let left = rect(-800.0, -100.0, 800.0, 600.0);
        let right = rect(0.0, 20.0, 1200.0, 750.0);
        let window = rect(-350.0, 45.0, 500.0, 400.0);
        let area = containing_area(window, [left, right].into_iter()).unwrap();
        assert_eq!(area, left);
        assert_eq!(
            fit(window, area, 0.5, 360.0),
            rect(-360.0, -100.0, 360.0, 600.0)
        );
        assert_eq!(
            containing_area(
                rect(-950.0, -350.0, 120.0, 100.0),
                [left, right].into_iter()
            ),
            Some(left)
        );
    }
}
