use std::{
    fs::{File, OpenOptions, TryLockError},
    os::unix::fs::OpenOptionsExt,
    sync::atomic::{AtomicBool, Ordering},
};

use async_trait::async_trait;
use kd_a11y::{Error as AccessibilityError, PermissionStatus, WindowId, WindowInfo};
use kd_capture::{
    CaptureError, DisplayArrangement, DisplayInfo, MatchRecoveryControls, VirtualDisplay,
};
use kd_proto::v1::VirtualDisplayStatus as MatchStatus;
use kd_session::runtime::{
    MatchWindowBackend, MatchWindowLease, MatchWindowReservation, MatchWindowSize, MatchedDisplay,
};
use tokio::sync::watch;

use super::*;
use crate::HostSecuritySettings;

use super::recovery::{EXIT_TIMEOUT, RESTORE_TIMEOUT, Recovery, exit_for_recovery};

type Outcome<T> = Result<T, MatchStatus>;

static OCCUPIED: AtomicBool = AtomicBool::new(false);

pub(crate) struct Backend {
    registry: Arc<Registry>,
    session: String,
    events: broadcast::Sender<HostEvent>,
    security: watch::Receiver<HostSecuritySettings>,
    owner: Arc<AtomicBool>,
}

impl Backend {
    pub(crate) fn new(
        registry: Arc<Registry>,
        session: String,
        events: broadcast::Sender<HostEvent>,
        security: watch::Receiver<HostSecuritySettings>,
    ) -> Self {
        Self {
            registry,
            session,
            events,
            security,
            owner: Arc::default(),
        }
    }
}

struct Slot(Arc<AtomicBool>);

impl Slot {
    fn reserve(owner: Arc<AtomicBool>) -> Outcome<Self> {
        OCCUPIED
            .compare_exchange(false, true, Ordering::AcqRel, Ordering::Acquire)
            .map_err(|_| MatchStatus::Occupied)?;
        owner.store(true, Ordering::Release);
        Ok(Self(owner))
    }
}

impl Drop for Slot {
    fn drop(&mut self) {
        self.0.store(false, Ordering::Release);
        OCCUPIED.store(false, Ordering::Release);
    }
}

pub(super) fn lock_desktop(path: &Path) -> Outcome<File> {
    let file = OpenOptions::new()
        .read(true)
        .write(true)
        .create(true)
        .truncate(false)
        .mode(0o600)
        .open(path)
        .map_err(lock_error)?;
    match file.try_lock() {
        Ok(()) => Ok(file),
        Err(TryLockError::WouldBlock) => Err(MatchStatus::Occupied),
        Err(TryLockError::Error(error)) => Err(lock_error(error)),
    }
}

fn lock_error(error: impl std::fmt::Display) -> MatchStatus {
    tracing::warn!(%error, "could not acquire the desktop display lock");
    MatchStatus::CreationFailed
}

fn accessibility_granted() -> bool {
    kd_a11y::permissions().accessibility == PermissionStatus::Granted
}

#[async_trait(?Send)]
impl MatchWindowBackend for Backend {
    fn availability(&self) -> MatchStatus {
        availability(&self.security, &self.owner)
    }

    async fn availability_async(&self) -> MatchStatus {
        let security = self.security.clone();
        let owner = self.owner.clone();
        tokio::task::spawn_blocking(move || availability(&security, &owner))
            .await
            .unwrap_or(MatchStatus::CreationFailed)
    }

    async fn start(
        &self,
        source: &DisplayInfo,
        size: MatchWindowSize,
        reservation: MatchWindowReservation,
    ) -> Outcome<Box<dyn MatchWindowLease>> {
        let cancellation = reservation.cancellation();
        let slot = Slot::reserve(self.owner.clone())?;
        let registry = self.registry.clone();
        let source = source.id.clone();
        let security = self.security.clone();
        tokio::task::spawn_blocking(move || {
            kd_capture::with_platform_context(|| {
                check_cancellation(&cancellation)?;
                if !security.borrow().allow_remote_virtual_displays {
                    return Err(MatchStatus::Disabled);
                }
                if !accessibility_granted() {
                    return Err(MatchStatus::AccessibilityDenied);
                }
                // The app and its same-login helper use one lock even with separate journals.
                let directory = crate::default_data_dir(false).map_err(lock_error)?;
                std::fs::create_dir_all(&directory).map_err(lock_error)?;
                let desktop_lock = lock_desktop(&directory.join("match-window.lock"))?;
                let (desktop, source_area, skipped) =
                    DesktopMatch::prepare(reservation, slot, desktop_lock, registry, &source)?;
                check_cancellation(&cancellation)?;
                let original_primary = desktop.arrangement.displays()[0].0;
                let lease = Lease(Recovery::start(
                    desktop,
                    original_primary,
                    MatchRecoveryControls::show,
                    DesktopMatch::finish,
                    MatchStatus::NotFound,
                    EXIT_TIMEOUT,
                    Arc::new(exit_for_recovery),
                ));
                let activated = lease
                    .0
                    .with_desktop(|desktop| desktop.activate(size, source_area, skipped));
                if lease.0.started() {
                    return Err(lease.0.restore().err().unwrap_or(MatchStatus::Success));
                }
                activated?;
                Ok(Box::new(lease) as Box<dyn MatchWindowLease>)
            })
        })
        .await
        .map_err(|_| MatchStatus::CreationFailed)?
    }

    fn changed(&self, display: Option<MatchedDisplay>) {
        let _ = self.events.send(HostEvent::MatchWindow {
            session_id: self.session.clone(),
            display,
        });
    }
}

fn availability(
    security: &watch::Receiver<HostSecuritySettings>,
    owner: &AtomicBool,
) -> MatchStatus {
    if !security.borrow().allow_remote_virtual_displays {
        MatchStatus::Disabled
    } else if !accessibility_granted() {
        MatchStatus::AccessibilityDenied
    } else if OCCUPIED.load(Ordering::Acquire) && !owner.load(Ordering::Acquire) {
        MatchStatus::Occupied
    } else {
        MatchStatus::Success
    }
}

fn check_cancellation(cancellation: &watch::Receiver<Option<MatchStatus>>) -> Outcome<()> {
    cancellation.borrow().map_or(Ok(()), Err)
}

struct DesktopMatch {
    // Released after all desktop restoration, including when an in-flight request is dropped.
    _desktop_lock: File,
    _slot: Slot,
    reservation: MatchWindowReservation,
    windows: SavedWindows,
    arrangement: DisplayArrangement,
    source_display: u32,
    layout_changed: bool,
    display: Option<VirtualDisplay>,
    // Holds the new display during migration, then the old one until it can be released.
    replacement: Option<VirtualDisplay>,
}

impl DesktopMatch {
    fn prepare(
        reservation: MatchWindowReservation,
        slot: Slot,
        desktop_lock: File,
        registry: Arc<Registry>,
        source: &str,
    ) -> Outcome<(Self, LogicalRect, usize)> {
        let changes = registry
            .window_moves
            .lock()
            .expect("window placement changes");
        let arrangement = DisplayArrangement::capture().map_err(display_error)?;
        let (id, bounds) = arrangement
            .physical_display(source)
            .ok_or(MatchStatus::NotFound)?;
        let area = as_logical(bounds);
        let owner = Arc::new(MatchScreen::new(arrangement.displays()[0].0));
        *registry.match_screen.lock().expect("match screen") = Arc::downgrade(&owner);
        let mut lease = Self {
            _desktop_lock: desktop_lock,
            _slot: slot,
            reservation,
            windows: SavedWindows {
                registry: registry.clone(),
                owner,
                records: Vec::new(),
            },
            arrangement,
            source_display: id,
            layout_changed: false,
            display: None,
            replacement: None,
        };
        let origin = journal::OriginalDisplay {
            id,
            x: area.x,
            y: area.y,
        };
        let cancellation = lease.reservation.cancellation();
        let saved = kd_a11y::list_windows()
            .map_err(window_error)
            .and_then(|windows| {
                let windows = windows
                    .into_iter()
                    .take_while(|_| cancellation.borrow().is_none());
                lease.windows.save_windows(origin, windows, |item| {
                    let owner =
                        native::process(item.pid).map_err(WindowFailure::at("process_identity"))?;
                    let window = Window { id: item.id, owner };
                    let bounds =
                        native::rect(window).map_err(WindowFailure::at("quartz_window_bounds"))?;
                    if !overlaps(bounds, area)
                        || !containing_area(
                            bounds,
                            lease
                                .arrangement
                                .displays()
                                .iter()
                                .map(|&(_, rect)| as_logical(rect)),
                        )
                        .is_some_and(|screen| same_rect(area, screen))
                    {
                        return Ok(None);
                    }
                    let placement =
                        native::placement(window).map_err(WindowFailure::at("ax_placement"))?;
                    Ok((placement.mode != WindowMode::Fullscreen).then_some((window, placement)))
                })
            });
        drop(changes);
        let save_skipped = saved?;
        check_cancellation(&cancellation)?;
        if !accessibility_granted() {
            return Err(MatchStatus::AccessibilityDenied);
        }
        Ok((lease, area, save_skipped))
    }

    fn activate(
        &mut self,
        size: MatchWindowSize,
        area: LogicalRect,
        save_skipped: usize,
    ) -> Outcome<()> {
        let registry = self.windows.registry.clone();
        let _changes = registry
            .window_moves
            .lock()
            .expect("window placement changes");
        let cancellation = self.reservation.cancellation();
        check_cancellation(&cancellation)?;
        self.layout_changed = true;
        self.display = Some(new_display(&self.windows.registry, size)?);
        check_cancellation(&cancellation)?;
        let display = self.display.as_ref().expect("display created");
        display
            .make_primary(&self.arrangement, self.source_display, None)
            .map_err(display_error)?;
        let target = as_logical(display.bounds().map_err(display_error)?);
        let (moved, move_skipped) =
            self.windows
                .move_to_display(area, target, move_native, || {
                    cancellation.borrow().is_none()
                })?;
        check_cancellation(&cancellation)?;
        self.windows.owner.set_display(display.id());
        if let Err(error) = DisplayArrangement::position_app_views() {
            tracing::debug!(%error, "application display placement will retry");
        }
        tracing::debug!(
            source_display = self.source_display,
            windows_moved = moved,
            windows_skipped = save_skipped + move_skipped,
            "matched display became primary"
        );
        Ok(())
    }

    fn change_size(&mut self, size: MatchWindowSize, rebuild: bool) -> Outcome<()> {
        // A previous handoff may still be releasing its display on the native worker.
        drop(self.replacement.take());
        let registry = self.windows.registry.clone();
        let _changes = registry
            .window_moves
            .lock()
            .expect("window placement changes");
        let before = DisplayArrangement::capture().map_err(display_error)?;
        let display = self.display.as_mut().expect("active display");
        let pixels = (size.width, size.height);
        let limit = (size.max_width, size.max_height);
        let replacement = if rebuild {
            display
                .rebuild_matched(pixels, limit, size.hi_dpi)
                .map(Some)
        } else {
            display.resize_matched(pixels, limit, size.hi_dpi)
        };
        let Some(replacement) = replacement.map_err(display_error)? else {
            return Ok(());
        };

        self.replacement = Some(replacement);
        let old_id = display.id();
        let source = as_logical(display.bounds().map_err(display_error)?);
        // Quartz may not expose display modes for virtual displays to their creating process.
        let windows = kd_capture::macos_visible_windows().map_err(|error| {
            tracing::warn!(stage = "quartz_visible_windows", %error, "could not list windows for display replacement");
            MatchStatus::MoveFailed
        })?;
        let mut moving = Vec::new();
        let mut lookup_skipped = 0;
        for saved in &mut self.windows.records {
            let window = saved.original.window;
            if saved.move_failed
                || !registry.owns_match(window, &self.windows.owner)
                || !windows
                    .iter()
                    .any(|item| item.id == window.id.0 && item.owner_pid == window.owner.pid)
            {
                continue;
            }
            match native::placement(window).map_err(WindowFailure::at("ax_placement")) {
                Ok(placement)
                    if placement.mode != WindowMode::Fullscreen
                        && overlaps(placement.bounds, source) =>
                {
                    moving.push((saved, placement.bounds));
                }
                Ok(_) => {}
                Err(failure) => {
                    skip_window(window.id, window.owner.pid, failure)?;
                    lookup_skipped += 1;
                }
            }
        }
        let replacement = self.replacement.as_ref().expect("replacement display");
        replacement
            .make_primary(&before, self.source_display, Some(old_id))
            .map_err(display_error)?;
        let target = as_logical(replacement.bounds().map_err(display_error)?);
        let (moved, move_skipped) = move_windows(moving, source, target, move_native)?;
        let display_id = replacement.id();
        // Keep the previous screen online until its replacement has supplied a frame.
        std::mem::swap(&mut self.display, &mut self.replacement);
        self.windows.owner.set_display(display_id);
        if let Err(error) = DisplayArrangement::position_app_views() {
            tracing::debug!(%error, "application display placement will retry");
        }
        tracing::debug!(
            display_id,
            windows_moved = moved,
            windows_skipped = lookup_skipped + move_skipped,
            "rebuilt matched display"
        );
        Ok(())
    }

    fn restore_desktop(&mut self, confirm_removal: bool) -> Outcome<()> {
        let started = std::time::Instant::now();
        let registry = self.windows.registry.clone();
        let _changes = registry
            .window_moves
            .lock()
            .expect("window placement changes");
        self.windows.owner.set_display(0);
        let temporary: Vec<_> = self
            .display
            .iter()
            .chain(&self.replacement)
            .map(VirtualDisplay::id)
            .collect();
        let layout_restored = !self.layout_changed
            || self
                .arrangement
                .restore(&temporary)
                .map_err(display_error)
                .is_ok();
        let layout_ms = started.elapsed().as_millis() as u64;
        let windows_restored =
            self.windows
                .restore_windows(layout_restored, |record, placement| {
                    if self.layout_changed {
                        restore_native(record, placement)
                    } else {
                        Ok(())
                    }
                });
        let windows_ms = started.elapsed().as_millis() as u64;
        let mut displays_removed = true;
        for display in self
            .replacement
            .take()
            .into_iter()
            .chain(self.display.take())
        {
            if confirm_removal {
                displays_removed &= display
                    .release_and_wait(RESTORE_TIMEOUT)
                    .map_err(display_error)
                    .is_ok();
            }
        }
        tracing::debug!(
            layout_ms,
            windows_ms,
            displays_ms = started.elapsed().as_millis() as u64,
            layout_restored,
            displays_removed,
            "window match desktop restored"
        );
        self.layout_changed = false;
        if let Err(error) = DisplayArrangement::position_app_views() {
            tracing::debug!(%error, "application display placement will retry");
        }
        windows_restored?;
        if layout_restored && displays_removed {
            Ok(())
        } else {
            Err(MatchStatus::MoveFailed)
        }
    }

    fn finish(mut self) -> Outcome<()> {
        let result = kd_capture::with_platform_context(|| self.restore_desktop(true));
        self.reservation
            .mark_restored(result.err().unwrap_or(MatchStatus::Success));
        result
    }
}

struct Lease(Arc<Recovery<DesktopMatch, MatchRecoveryControls, MatchStatus>>);

impl MatchWindowLease for Lease {
    fn display(&self) -> Outcome<DisplayInfo> {
        self.0.with_desktop(|desktop| {
            let display = desktop.display.as_ref().ok_or(MatchStatus::NotFound)?;
            let info = display.info().map_err(display_error)?;
            if !info.is_primary {
                return Err(MatchStatus::CreationFailed);
            }
            Ok(info)
        })
    }

    fn resize(&mut self, size: MatchWindowSize) -> Outcome<()> {
        self.0.with_desktop(|desktop| {
            kd_capture::with_platform_context(|| desktop.change_size(size, false))
        })
    }

    fn rebuild(&mut self, size: MatchWindowSize) -> Outcome<()> {
        self.0.with_desktop(|desktop| {
            kd_capture::with_platform_context(|| desktop.change_size(size, true))
        })
    }

    fn capture_ready(&mut self) {
        let _ = self.0.with_desktop(|desktop| {
            if let Some(previous) = &desktop.replacement {
                previous.schedule_release();
            }
            Ok(())
        });
    }

    fn restore(&mut self) -> Outcome<()> {
        self.0.restore()
    }

    fn restoration(&self) -> Option<watch::Receiver<bool>> {
        Some(self.0.subscribe())
    }
}

impl Drop for Lease {
    fn drop(&mut self) {
        let _ = self.restore();
    }
}

impl Drop for DesktopMatch {
    fn drop(&mut self) {
        if self.layout_changed || !self.windows.records.is_empty() {
            let _ = self.restore_desktop(false);
        }
    }
}

struct SavedWindows {
    registry: Arc<Registry>,
    owner: Arc<MatchScreen>,
    records: Vec<SavedWindow>,
}

struct SavedWindow {
    original: Record,
    move_failed: bool,
}

impl SavedWindows {
    fn save_windows(
        &mut self,
        origin: journal::OriginalDisplay,
        windows: impl IntoIterator<Item = WindowInfo>,
        mut placement: impl FnMut(&WindowInfo) -> Result<Option<(Window, Placement)>, WindowFailure>,
    ) -> Outcome<usize> {
        let mut skipped = 0;
        for item in windows {
            if kd_capture::is_second_screen_window(item.id.0) || item.pid == std::process::id() {
                tracing::info!(
                    window_id = item.id.0,
                    pid = item.pid,
                    "skipped window owned by the host process"
                );
                skipped += 1;
                continue;
            }
            if item.is_minimized == Some(true) {
                continue;
            }
            let (window, placement) = match placement(&item) {
                Ok(Some(saved)) => saved,
                Ok(None) => continue,
                Err(error) => {
                    skip_window(item.id, item.pid, error)?;
                    skipped += 1;
                    continue;
                }
            };
            if self
                .registry
                .claim_owner(window, WindowOwner::Match(self.owner.clone()))
                .is_err()
            {
                tracing::warn!(window_id = item.id.0, pid = item.pid, "skipped busy window");
                skipped += 1;
                continue;
            }
            let mut record = match self.registry.journal.load(window) {
                Ok(Some(record)) if record.placement.is_some() => {
                    self.registry.release_match(window, &self.owner);
                    tracing::warn!(
                        window_id = item.id.0,
                        pid = item.pid,
                        "skipped window with a pending restoration record"
                    );
                    skipped += 1;
                    continue;
                }
                Ok(record) => record.unwrap_or_else(|| Record::new(window)),
                Err(error) => {
                    self.registry.release_match(window, &self.owner);
                    return Err(journal_error(error));
                }
            };
            record.placement = Some(placement);
            record.display = Some(origin);
            self.records.push(SavedWindow {
                original: record,
                move_failed: false,
            });
            self.registry
                .journal
                .write(&record)
                .map_err(journal_error)?;
        }
        Ok(skipped)
    }

    fn move_to_display(
        &mut self,
        from: LogicalRect,
        to: LogicalRect,
        resize: impl FnMut(Window, LogicalRect) -> kd_a11y::Result<LogicalRect>,
        mut moving: impl FnMut() -> bool,
    ) -> Outcome<(usize, usize)> {
        let windows = self
            .records
            .iter_mut()
            .filter(|saved| self.registry.owns_match(saved.original.window, &self.owner))
            .map(|saved| {
                let placement = saved.original.placement.expect("original window placement");
                (saved, placement.bounds)
            });
        move_windows(windows.take_while(|_| moving()), from, to, resize)
    }

    fn restore_windows(
        &mut self,
        layout_restored: bool,
        mut restore: impl FnMut(Record, Placement) -> kd_a11y::Result<()>,
    ) -> Outcome<()> {
        let mut status = Ok(());
        for saved in self.records.drain(..) {
            let mut record = saved.original;
            if !self.registry.owns_match(record.window, &self.owner) {
                continue;
            }
            let window_id = record.window.id.0;
            let pid = record.window.owner.pid;
            let result = if kd_capture::is_second_screen_window(window_id) {
                Ok(())
            } else {
                restore(record, record.placement.expect("original window placement"))
            };
            let clear = match result {
                Err(AccessibilityError::WindowNotFound) => {
                    record.zoom = 0;
                    true
                }
                Ok(()) => {
                    if !layout_restored {
                        tracing::warn!(
                            window_id,
                            pid,
                            stage = "display_layout",
                            "window match restoration deferred until startup"
                        );
                    }
                    layout_restored
                }
                Err(error) => {
                    tracing::warn!(
                        window_id, pid, stage = "window_placement",
                        %error, "window match restoration deferred until startup"
                    );
                    if !saved.move_failed
                        && !matches!(
                            error,
                            AccessibilityError::Unavailable(_) | AccessibilityError::StaleElement
                        )
                    {
                        status = Err(window_error(error));
                    }
                    false
                }
            };
            if clear && let Err(error) = record.clear_placement(&*self.registry.journal) {
                tracing::warn!(
                    window_id, pid, stage = "journal", %error,
                    "window match restoration deferred until startup"
                );
                status = Err(journal_error(error));
            }
            self.registry.release_match(record.window, &self.owner);
        }
        status
    }
}

fn new_display(registry: &Registry, size: MatchWindowSize) -> Outcome<VirtualDisplay> {
    registry
        .display_scope()
        .and_then(|scope| {
            scope.matched(
                (size.width, size.height),
                (size.max_width, size.max_height),
                size.hi_dpi,
            )
        })
        .map_err(display_error)
}

pub(super) fn overlaps(window: LogicalRect, area: LogicalRect) -> bool {
    window.x < area.x + area.width
        && area.x < window.x + window.width
        && window.y < area.y + area.height
        && area.y < window.y + window.height
}

fn move_native(window: Window, bounds: LogicalRect) -> kd_a11y::Result<LogicalRect> {
    native::move_and_resize(window, bounds).map(|(actual, _)| actual)
}

fn move_windows<'a>(
    windows: impl IntoIterator<Item = (&'a mut SavedWindow, LogicalRect)>,
    from: LogicalRect,
    to: LogicalRect,
    mut resize: impl FnMut(Window, LogicalRect) -> kd_a11y::Result<LogicalRect>,
) -> Outcome<(usize, usize)> {
    let mut moved = 0;
    let mut skipped = 0;
    for (saved, bounds) in windows {
        let window = saved.original.window;
        if kd_capture::is_second_screen_window(window.id.0) {
            skipped += 1;
            continue;
        }
        match move_window(window, bounds, from, to, &mut resize) {
            Ok(()) => moved += 1,
            Err(error) => {
                skip_window(window.id, window.owner.pid, error)?;
                // A failed move can leave part of the requested frame applied.
                saved.move_failed = true;
                skipped += 1;
            }
        }
    }
    Ok((moved, skipped))
}

fn move_window(
    window: Window,
    bounds: LogicalRect,
    from: LogicalRect,
    to: LogicalRect,
    resize: impl FnOnce(Window, LogicalRect) -> kd_a11y::Result<LogicalRect>,
) -> Result<(), WindowFailure> {
    let width = bounds.width.min(to.width);
    let height = bounds.height.min(to.height);
    let target = LogicalRect {
        x: (to.x + bounds.x - from.x).clamp(to.x, to.x + to.width - width),
        y: (to.y + bounds.y - from.y).clamp(to.y, to.y + to.height - height),
        width,
        height,
    };
    let actual = resize(window, target).map_err(WindowFailure::at("ax_resize"))?;
    let title_x = actual.x + actual.width.min(to.width) / 2.0;
    let title_y = actual.y + actual.height.min(24.0) / 2.0;
    if !(to.x..to.x + to.width).contains(&title_x) || !(to.y..to.y + to.height).contains(&title_y) {
        return Err(WindowFailure {
            stage: "move_verification",
            error: AccessibilityError::Platform(
                "application did not move its window to the matched display".into(),
            ),
        });
    }
    Ok(())
}

struct WindowFailure {
    stage: &'static str,
    error: AccessibilityError,
}

impl WindowFailure {
    fn at(stage: &'static str) -> impl FnOnce(AccessibilityError) -> Self {
        move |error| Self { stage, error }
    }
}

fn skip_window(
    id: WindowId,
    pid: u32,
    WindowFailure { stage, error }: WindowFailure,
) -> Outcome<()> {
    if matches!(error, AccessibilityError::PermissionDenied(_)) {
        return Err(window_error(error));
    }
    tracing::warn!(window_id = id.0, pid, stage, %error, "skipped window during window matching");
    Ok(())
}

fn window_error(error: AccessibilityError) -> MatchStatus {
    tracing::warn!(%error, "window match accessibility operation failed");
    if matches!(error, AccessibilityError::PermissionDenied(_)) {
        MatchStatus::AccessibilityDenied
    } else {
        MatchStatus::MoveFailed
    }
}

fn display_error(error: CaptureError) -> MatchStatus {
    tracing::warn!(%error, "window match display operation failed");
    match error {
        CaptureError::Unsupported => MatchStatus::Unsupported,
        _ => MatchStatus::CreationFailed,
    }
}

fn journal_error(error: journal::Error) -> MatchStatus {
    match error {
        journal::Error::Desktop(error) => window_error(error),
        error => {
            tracing::warn!(%error, "window match restoration record remains pending");
            MatchStatus::MoveFailed
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::workspace::app_view::{RestoreGeometry, SavedWindow as AppWindow, finish_windows};
    use std::{cell::Cell, sync::mpsc, thread};

    const SOURCE: LogicalRect = LogicalRect {
        x: 0.0,
        y: 0.0,
        width: 1600.0,
        height: 900.0,
    };
    const TARGET: LogicalRect = LogicalRect {
        x: 1600.0,
        y: 0.0,
        width: 1200.0,
        height: 800.0,
    };
    const ORIGIN: journal::OriginalDisplay = journal::OriginalDisplay {
        id: 10,
        x: SOURCE.x,
        y: SOURCE.y,
    };
    const PLACEMENT: Placement = Placement {
        bounds: LogicalRect {
            x: 80.0,
            y: 32.0,
            width: 640.0,
            height: 480.0,
        },
        normal_bounds: None,
        mode: WindowMode::Normal,
    };

    fn window(id: u64) -> Window {
        Window {
            id: WindowId(id),
            owner: Process {
                pid: std::process::id() + 1,
                started: 12345,
            },
        }
    }

    fn listed_windows(count: u64) -> Vec<WindowInfo> {
        (1..=count)
            .map(|id| WindowInfo {
                id: WindowId(id),
                title: String::new(),
                process_name: String::new(),
                pid: window(id).owner.pid,
                bounds: kd_a11y::PixelBounds::default(),
                is_foreground: false,
                is_minimized: Some(false),
            })
            .collect()
    }

    fn saved_windows(path: &Path) -> SavedWindows {
        SavedWindows {
            registry: Arc::new(Registry::new(Arc::new(journal::Journal::new(path.into())))),
            owner: Arc::new(MatchScreen::new(ORIGIN.id)),
            records: Vec::new(),
        }
    }

    #[derive(Clone, Copy, Debug, PartialEq, Eq)]
    enum Step {
        RegisterShortcut,
        ShowPanel(u32),
        RestoreLayout,
        RestoreWindows,
        DestroyDisplay,
        UnlockDesktop,
        UnregisterShortcut,
        HidePanel,
    }

    type Action = Arc<dyn Fn() + Send + Sync>;
    type Steps = Arc<Mutex<Vec<Step>>>;

    struct FakeDesktop {
        steps: Steps,
        gate: Option<(mpsc::Sender<()>, mpsc::Receiver<()>)>,
        windows: SavedWindows,
    }

    impl FakeDesktop {
        fn finish(mut self) -> Outcome<()> {
            self.steps.lock().unwrap().push(Step::RestoreLayout);
            if let Some((entered, resume)) = self.gate.take() {
                entered.send(()).unwrap();
                resume
                    .recv_timeout(RESTORE_TIMEOUT)
                    .map_err(|_| MatchStatus::MoveFailed)?;
            }
            self.windows.restore_windows(true, |_, _| {
                self.steps.lock().unwrap().push(Step::RestoreWindows);
                Ok(())
            })?;
            self.steps
                .lock()
                .unwrap()
                .extend([Step::DestroyDisplay, Step::UnlockDesktop]);
            Ok(())
        }
    }

    struct FakeControls(Steps);

    impl Drop for FakeControls {
        fn drop(&mut self) {
            self.0
                .lock()
                .unwrap()
                .extend([Step::UnregisterShortcut, Step::HidePanel]);
        }
    }

    fn install_controls(
        windows: SavedWindows,
        gate: Option<(mpsc::Sender<()>, mpsc::Receiver<()>)>,
        timeout: Duration,
        exit: Action,
    ) -> (
        Arc<Recovery<FakeDesktop, FakeControls, MatchStatus>>,
        [Action; 2],
        Steps,
    ) {
        let steps = Arc::new(Mutex::new(Vec::new()));
        let desktop = FakeDesktop {
            steps: steps.clone(),
            gate,
            windows,
        };
        let mut callbacks = None;
        let recovery = Recovery::start(
            desktop,
            ORIGIN.id,
            |primary, action| {
                steps
                    .lock()
                    .unwrap()
                    .extend([Step::RegisterShortcut, Step::ShowPanel(primary)]);
                callbacks = Some([action.clone(), action]);
                FakeControls(steps.clone())
            },
            FakeDesktop::finish,
            MatchStatus::NotFound,
            timeout,
            exit,
        );
        (recovery, callbacks.unwrap(), steps)
    }

    fn prepare_window(path: &Path) -> SavedWindows {
        let mut windows = saved_windows(path);
        windows
            .save_windows(ORIGIN, listed_windows(1), |item| {
                Ok(Some((window(item.id.0), PLACEMENT)))
            })
            .unwrap();
        windows
    }

    const RESTORED: [Step; 8] = [
        Step::RegisterShortcut,
        Step::ShowPanel(ORIGIN.id),
        Step::RestoreLayout,
        Step::RestoreWindows,
        Step::DestroyDisplay,
        Step::UnlockDesktop,
        Step::UnregisterShortcut,
        Step::HidePanel,
    ];

    #[test]
    fn restoration_during_installation_withdraws_the_new_controls() {
        let directory = tempfile::tempdir().unwrap();
        let steps = Steps::default();
        let desktop = FakeDesktop {
            steps: steps.clone(),
            gate: None,
            windows: prepare_window(directory.path()),
        };
        let recovery = Recovery::start(
            desktop,
            ORIGIN.id,
            |primary, recover| {
                steps
                    .lock()
                    .unwrap()
                    .extend([Step::RegisterShortcut, Step::ShowPanel(primary)]);
                recover();
                FakeControls(steps.clone())
            },
            FakeDesktop::finish,
            MatchStatus::NotFound,
            RESTORE_TIMEOUT,
            Arc::new(|| panic!("unexpected timeout")),
        );
        assert!(*recovery.subscribe().borrow());
        assert_eq!(*steps.lock().unwrap(), RESTORED);
    }

    #[test]
    fn both_local_controls_restore_while_the_session_executor_is_blocked() {
        let (entered, blocked) = mpsc::channel();
        let (resume, wait) = mpsc::channel();
        let session = thread::spawn(move || {
            tokio::runtime::Builder::new_current_thread()
                .build()
                .unwrap()
                .block_on(async {
                    entered.send(()).unwrap();
                    wait.recv().unwrap();
                });
        });
        blocked.recv().unwrap();
        for activate in [0, 1] {
            let directory = tempfile::tempdir().unwrap();
            let (recovery, controls, steps) = install_controls(
                prepare_window(directory.path()),
                None,
                RESTORE_TIMEOUT,
                Arc::new(|| panic!("unexpected timeout")),
            );
            let completed = recovery.subscribe();
            assert_eq!(*steps.lock().unwrap(), RESTORED[..2]);
            assert!(!*completed.borrow());
            controls[activate]();
            assert!(*completed.borrow());
            controls[0]();
            controls[1]();
            assert_eq!(recovery.restore(), Ok(()));
            assert_eq!(*steps.lock().unwrap(), RESTORED);
        }
        resume.send(()).unwrap();
        session.join().unwrap();
    }

    #[test]
    fn local_and_remote_restoration_share_the_result_in_either_order() {
        for local_first in [false, true] {
            let directory = tempfile::tempdir().unwrap();
            let (entered, moving) = mpsc::channel();
            let (resume, wait) = mpsc::channel();
            let (recovery, [button, key], steps) = install_controls(
                prepare_window(directory.path()),
                Some((entered, wait)),
                RESTORE_TIMEOUT,
                Arc::new(|| panic!("unexpected timeout")),
            );
            let first = {
                let recovery = recovery.clone();
                let button = button.clone();
                thread::spawn(move || {
                    if local_first {
                        button();
                    } else {
                        recovery.restore().unwrap();
                    }
                })
            };
            moving.recv().unwrap();
            let second = {
                let recovery = recovery.clone();
                thread::spawn(move || recovery.restore())
            };
            button();
            key();
            assert_eq!(*steps.lock().unwrap(), RESTORED[..3]);
            resume.send(()).unwrap();
            first.join().unwrap();
            assert_eq!(second.join().unwrap(), Ok(()));
            assert_eq!(*steps.lock().unwrap(), RESTORED);
        }
    }

    #[test]
    fn watchdog_can_exit_while_restoration_is_blocked_and_the_journal_is_readable() {
        let directory = tempfile::tempdir().unwrap();
        let windows = prepare_window(directory.path());
        let journal = journal::Journal::new(directory.path().into());
        let (entered, moving) = mpsc::channel();
        let (resume, wait) = mpsc::channel();
        let (exit, exiting) = mpsc::channel();
        let (recovery, [button, _], steps) = install_controls(
            windows,
            Some((entered, wait)),
            Duration::from_millis(100),
            Arc::new(move || {
                exit.send(
                    journal
                        .load(window(1))
                        .unwrap()
                        .unwrap()
                        .placement
                        .unwrap()
                        .bounds,
                )
                .unwrap();
            }),
        );
        let clicked = thread::spawn(move || button());
        moving.recv().unwrap();
        assert_eq!(
            exiting.recv_timeout(Duration::from_secs(2)).unwrap(),
            PLACEMENT.bounds
        );
        assert!(!*recovery.subscribe().borrow());
        assert_eq!(*steps.lock().unwrap(), RESTORED[..3]);
        resume.send(()).unwrap();
        clicked.join().unwrap();
        assert_eq!(*steps.lock().unwrap(), RESTORED);
    }

    #[test]
    fn watchdog_covers_waiting_for_an_in_flight_display_change() {
        let directory = tempfile::tempdir().unwrap();
        let (exit, exiting) = mpsc::channel();
        let (recovery, [_, key], steps) = install_controls(
            prepare_window(directory.path()),
            None,
            Duration::from_millis(100),
            Arc::new(move || exit.send(()).unwrap()),
        );
        let (entered, changing) = mpsc::channel();
        let (resume, wait) = mpsc::channel();
        let resize = {
            let recovery = recovery.clone();
            thread::spawn(move || {
                recovery.with_desktop(|_| {
                    entered.send(()).unwrap();
                    wait.recv_timeout(RESTORE_TIMEOUT)
                        .map_err(|_| MatchStatus::MoveFailed)
                })
            })
        };
        changing.recv().unwrap();
        let pressed = thread::spawn(move || key());
        exiting.recv_timeout(Duration::from_secs(2)).unwrap();
        assert_eq!(*steps.lock().unwrap(), RESTORED[..2]);
        resume.send(()).unwrap();
        assert_eq!(resize.join().unwrap(), Ok(()));
        pressed.join().unwrap();
        assert_eq!(*steps.lock().unwrap(), RESTORED);
    }

    #[test]
    fn the_host_slot_is_exclusive_and_released_after_cleanup() {
        let first = Arc::new(AtomicBool::new(false));
        let second = Arc::new(AtomicBool::new(false));
        let lease = Slot::reserve(first.clone()).unwrap();
        assert!(first.load(Ordering::Acquire));
        assert!(matches!(
            Slot::reserve(second.clone()),
            Err(MatchStatus::Occupied)
        ));
        drop(lease);
        assert!(!first.load(Ordering::Acquire));
        assert!(Slot::reserve(second).is_ok());
    }

    #[test]
    fn separate_desktop_handles_cannot_both_lock_the_login() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("match-window.lock");
        let first = lock_desktop(&path).unwrap();
        assert!(matches!(lock_desktop(&path), Err(MatchStatus::Occupied)));
        drop(first);
        assert!(lock_desktop(&path).is_ok());
    }

    #[test]
    fn playback_window_is_skipped_before_location_lookup_and_during_moves() {
        let directory = tempfile::tempdir().unwrap();
        let mut saved = saved_windows(directory.path());
        let mut existing = listed_windows(1).remove(0);
        existing.id = WindowId(u64::from(u32::MAX - 6));
        saved
            .save_windows(ORIGIN, [existing], |item| {
                Ok(Some((window(item.id.0), PLACEMENT)))
            })
            .unwrap();
        let mut playback = listed_windows(1).remove(0);
        playback.id = WindowId(u64::from(u32::MAX - 5));
        let _playback = kd_capture::reserve_second_screen_window(playback.id.0 as u32);
        assert_eq!(
            saved
                .save_windows(ORIGIN, [playback], |_| panic!("playback moved"))
                .unwrap(),
            1
        );

        let id = saved.records[0].original.window.id.0 as u32;
        let _reserved_after_save = kd_capture::reserve_second_screen_window(id);
        assert_eq!(
            saved
                .move_to_display(
                    PLACEMENT.bounds,
                    PLACEMENT.bounds,
                    |_, _| { panic!("saved playback window moved") },
                    || true
                )
                .unwrap(),
            (0, 1)
        );
        saved
            .restore_windows(true, |_, _| panic!("playback restored to another window"))
            .unwrap();
    }

    #[test]
    fn own_window_is_skipped_before_looking_up_placement() {
        let directory = tempfile::tempdir().unwrap();
        let mut saved = saved_windows(directory.path());
        let mut listed = listed_windows(2);
        let mut own = window(1);
        own.owner.pid = std::process::id();
        listed[0].pid = own.owner.pid;
        let other = window(2);

        let skipped = saved
            .save_windows(ORIGIN, listed, |item| {
                assert_eq!(item.id, other.id);
                Ok(Some((other, PLACEMENT)))
            })
            .unwrap();

        assert_eq!(skipped, 1);
        assert_eq!(saved.records.len(), 1);
        assert_eq!(saved.records[0].original.window, other);
        assert!(!saved.registry.owners.lock().unwrap().contains_key(&own));
        assert!(saved.registry.journal.load(own).unwrap().is_none());
    }

    #[test]
    fn isolated_window_failures_allow_other_windows_to_move_and_restore() {
        let directory = tempfile::tempdir().unwrap();
        let mut saved = saved_windows(directory.path());
        let save_skipped = saved
            .save_windows(ORIGIN, listed_windows(4), |item| {
                if item.id == WindowId(1) {
                    return Err(WindowFailure {
                        stage: "ax_placement",
                        error: AccessibilityError::Unavailable("ambiguous window".into()),
                    });
                }
                Ok(Some((window(item.id.0), PLACEMENT)))
            })
            .unwrap();
        assert_eq!(save_skipped, 1);

        let mut moved = Vec::new();
        let result = saved.move_to_display(
            SOURCE,
            TARGET,
            |window, target| match window.id.0 {
                2 => Err(AccessibilityError::WindowNotFound),
                3 => Ok(PLACEMENT.bounds),
                id => {
                    assert_eq!(target.x, TARGET.x + PLACEMENT.bounds.x);
                    moved.push(id);
                    Ok(target)
                }
            },
            || true,
        );
        assert_eq!(result, Ok((1, 2)));
        assert_eq!(moved, [4]);

        let mut restored = Vec::new();
        saved
            .restore_windows(true, |record, placement| {
                assert_eq!(placement.bounds, PLACEMENT.bounds);
                if record.window.id == WindowId(2) {
                    return Err(AccessibilityError::Unsupported("window resizing"));
                }
                restored.push(record.window.id.0);
                Ok(())
            })
            .unwrap();
        assert_eq!(restored, [3, 4]);
        assert!(saved.registry.owners.lock().unwrap().is_empty());
        let pending = saved.registry.journal.records().unwrap();
        assert_eq!(pending.len(), 1);
        assert_eq!(pending[0].window, window(2));
        assert_eq!(pending[0].placement.unwrap().bounds, PLACEMENT.bounds);
    }

    #[test]
    fn closed_windows_clear_immediately_and_unmatched_windows_retry_at_startup() {
        let directory = tempfile::tempdir().unwrap();
        let mut saved = saved_windows(directory.path());
        saved
            .save_windows(ORIGIN, listed_windows(3), |item| {
                Ok(Some((window(item.id.0), PLACEMENT)))
            })
            .unwrap();
        assert_eq!(
            saved.move_to_display(SOURCE, TARGET, |_, target| Ok(target), || true),
            Ok((3, 0))
        );
        saved
            .restore_windows(true, |record, _| match record.window.id.0 {
                1 => Err(AccessibilityError::WindowNotFound),
                2 => Err(AccessibilityError::Unavailable("ambiguous window".into())),
                _ => Ok(()),
            })
            .unwrap();
        let store = &*saved.registry.journal;
        assert!(store.load(window(1)).unwrap().is_none());
        assert!(store.load(window(2)).unwrap().is_some());
        assert!(store.load(window(3)).unwrap().is_none());

        let restored = Cell::new(false);
        journal::recover(
            store,
            |record, placement| {
                assert_eq!(record.window, window(2));
                assert_eq!(placement.bounds, PLACEMENT.bounds);
                restored.set(true);
                Ok(())
            },
            |_| Ok(()),
        )
        .unwrap();
        assert!(restored.get());
        assert!(store.records().unwrap().is_empty());
    }

    #[test]
    fn accessibility_denial_aborts_saving_and_moving() {
        let directory = tempfile::tempdir().unwrap();
        let mut saved = saved_windows(directory.path());
        let denied = || AccessibilityError::PermissionDenied("test accessibility");
        let mut checked = Vec::new();
        let result = saved.save_windows(ORIGIN, listed_windows(3), |item| {
            checked.push(item.id.0);
            if item.id == WindowId(2) {
                return Err(WindowFailure {
                    stage: "ax_placement",
                    error: denied(),
                });
            }
            Ok(Some((window(item.id.0), PLACEMENT)))
        });
        assert_eq!(result, Err(MatchStatus::AccessibilityDenied));
        assert_eq!(checked, [1, 2]);
        saved.restore_windows(true, |_, _| Ok(())).unwrap();

        saved
            .save_windows(ORIGIN, listed_windows(3), |item| {
                Ok(Some((window(item.id.0), PLACEMENT)))
            })
            .unwrap();
        let mut attempted = Vec::new();
        let result = saved.move_to_display(
            SOURCE,
            TARGET,
            |window, target| {
                attempted.push(window.id.0);
                if window.id == WindowId(2) {
                    return Err(denied());
                }
                Ok(target)
            },
            || true,
        );
        assert_eq!(result, Err(MatchStatus::AccessibilityDenied));
        assert_eq!(attempted, [1, 2]);
        saved.restore_windows(true, |_, _| Ok(())).unwrap();
        assert!(saved.registry.journal.records().unwrap().is_empty());
    }

    #[test]
    fn busy_windows_and_pending_placements_are_skipped() {
        let directory = tempfile::tempdir().unwrap();
        let mut saved = saved_windows(directory.path());
        saved.registry.claim(window(1), "workspace").unwrap();
        let pending = Record {
            placement: Some(PLACEMENT),
            ..Record::new(window(2))
        };
        saved.registry.journal.write(&pending).unwrap();

        let skipped = saved
            .save_windows(ORIGIN, listed_windows(3), |item| {
                Ok(Some((window(item.id.0), PLACEMENT)))
            })
            .unwrap();
        assert_eq!(skipped, 2);
        assert_eq!(saved.records.len(), 1);
        assert_eq!(saved.records[0].original.window, window(3));
        assert!(saved.registry.claim(window(1), "match").is_err());
        let pending = saved.registry.journal.load(window(2)).unwrap().unwrap();
        assert!(pending.display.is_none());
        assert_eq!(pending.placement.unwrap().bounds, PLACEMENT.bounds);
    }

    #[test]
    fn app_view_and_matching_transfer_and_restore_in_both_orders() {
        let physical = kd_capture::Rect {
            x: 0,
            y: 0,
            width: 1600,
            height: 900,
        };
        let matched = kd_capture::Rect {
            x: 1600,
            y: 0,
            width: 1200,
            height: 800,
        };
        let rebuilt = kd_capture::Rect {
            x: -1000,
            y: 40,
            width: 1000,
            height: 700,
        };
        for match_first in [false, true] {
            for match_ends_first in [false, true] {
                let directory = tempfile::tempdir().unwrap();
                let mut matching = saved_windows(directory.path());
                let registry = matching.registry.clone();
                let mut frame = PLACEMENT.bounds;
                let start_match = |matching: &mut SavedWindows, frame: &mut LogicalRect| {
                    matching.owner.set_display(20);
                    let skipped = matching
                        .save_windows(ORIGIN, listed_windows(1), |_| {
                            Ok(Some((window(1), PLACEMENT)))
                        })
                        .unwrap();
                    assert_eq!(skipped, usize::from(!match_first));
                    matching
                        .move_to_display(
                            SOURCE,
                            TARGET,
                            |_, to| {
                                *frame = to;
                                Ok(to)
                            },
                            || true,
                        )
                        .unwrap();
                };
                if match_first {
                    start_match(&mut matching, &mut frame);
                }
                let mut app = AppWindow::save(
                    &registry,
                    window(1),
                    &[(ORIGIN.id, physical), (20, matched)],
                    false,
                    false,
                    |_| {
                        Ok(Placement {
                            bounds: frame,
                            ..PLACEMENT
                        })
                    },
                )
                .unwrap();
                let record = registry.journal.load(window(1)).unwrap().unwrap();
                assert_eq!(record.app_view.is_none(), match_first);
                app.moved = true;
                frame = LogicalRect {
                    x: -1600.0,
                    y: 0.0,
                    ..TARGET
                };
                assert!(!registry.owns_match(window(1), &matching.owner));
                if !match_first {
                    start_match(&mut matching, &mut frame);
                    assert_eq!(frame.x, -1600.0);
                }

                if match_ends_first {
                    matching.owner.set_display(0);
                    matching
                        .restore_windows(true, |_, _| panic!("app view owns this window"))
                        .unwrap();
                    assert!(registry.journal.load(window(1)).unwrap().is_some());
                } else {
                    matching.owner.set_display(21);
                }
                let returning_to_match = match_first && !match_ends_first;
                let removed = Cell::new(false);
                finish_windows(
                    &registry,
                    [app],
                    || {
                        Ok(RestoreGeometry {
                            displays: vec![(ORIGIN.id, physical), (21, rebuilt)],
                            physical: vec![(ORIGIN.id, physical)],
                        })
                    },
                    |_, placement, _| {
                        if returning_to_match && !removed.get() {
                            return Err(AccessibilityError::Platform(
                                "window cannot move while the app display is present".into(),
                            ));
                        }
                        frame = placement.bounds;
                        Ok(())
                    },
                    || {
                        assert!(registry.journal.load(window(1)).unwrap().is_some());
                        removed.set(true);
                        Ok(())
                    },
                )
                .unwrap();
                if returning_to_match {
                    assert_eq!(
                        frame,
                        LogicalRect {
                            x: -920.0,
                            y: 72.0,
                            ..PLACEMENT.bounds
                        }
                    );
                    assert!(registry.owns_match(window(1), &matching.owner));
                    assert!(
                        registry
                            .journal
                            .load(window(1))
                            .unwrap()
                            .unwrap()
                            .app_view
                            .is_none()
                    );
                    matching
                        .restore_windows(true, |_, placement| {
                            frame = placement.bounds;
                            Ok(())
                        })
                        .unwrap();
                } else {
                    assert!(registry.journal.records().unwrap().is_empty());
                    matching
                        .restore_windows(true, |_, _| panic!("window already restored"))
                        .unwrap();
                }
                assert_eq!(frame, PLACEMENT.bounds);
                assert!(registry.journal.records().unwrap().is_empty());
                assert!(registry.owners.lock().unwrap().is_empty());
            }
        }
    }

    #[test]
    fn matching_can_finish_restoration_if_app_view_cannot_return_the_window() {
        let directory = tempfile::tempdir().unwrap();
        let mut matching = saved_windows(directory.path());
        let registry = matching.registry.clone();
        let physical = kd_capture::Rect {
            x: 0,
            y: 0,
            width: 1600,
            height: 900,
        };
        let matched = kd_capture::Rect {
            x: 1600,
            y: 0,
            width: 1200,
            height: 800,
        };
        matching.owner.set_display(20);
        matching
            .save_windows(ORIGIN, listed_windows(1), |_| {
                Ok(Some((window(1), PLACEMENT)))
            })
            .unwrap();
        let mut app = AppWindow::save(
            &registry,
            window(1),
            &[(ORIGIN.id, physical), (20, matched)],
            false,
            false,
            |_| {
                Ok(Placement {
                    bounds: LogicalRect {
                        x: 1680.0,
                        ..PLACEMENT.bounds
                    },
                    ..PLACEMENT
                })
            },
        )
        .unwrap();
        app.moved = true;
        assert_eq!(
            finish_windows(
                &registry,
                [app],
                || Ok(RestoreGeometry {
                    displays: vec![(ORIGIN.id, physical), (20, matched)],
                    physical: vec![(ORIGIN.id, physical)],
                }),
                |_, _, _| Err(AccessibilityError::Platform("window did not move".into())),
                || Ok(()),
            ),
            Err(kd_session::runtime::AppViewStatus::MoveFailed)
        );
        assert!(registry.owns_match(window(1), &matching.owner));
        matching.owner.set_display(0);
        matching
            .restore_windows(true, |record, placement| {
                assert_eq!(record.window, window(1));
                assert_eq!(placement.bounds, PLACEMENT.bounds);
                Ok(())
            })
            .unwrap();
        assert!(registry.journal.records().unwrap().is_empty());
        assert!(registry.owners.lock().unwrap().is_empty());
    }
}
