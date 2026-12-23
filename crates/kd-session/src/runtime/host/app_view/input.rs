use kd_capture::popup_trace;
use wire::AppViewNoticeKind as NoticeKind;

use super::{keys::Keys, *};
use crate::core::is_app_view_input;

const NOTICE_INTERVAL: Duration = Duration::from_secs(1);
const FOREGROUND_DEBOUNCE: Duration = Duration::from_secs(1);
const ACTIVATION_ATTEMPTS: u8 = 3;
// Foreground verification and input delivery share an owner-thread transaction.
const ACTIVATION_BUDGET: Duration = Duration::from_millis(250);
const ACTIVATION_ATTEMPT_BUDGET: Duration = Duration::from_millis(75);
const ACTIVATION_RETRY_DELAY: Duration = Duration::from_millis(10);
const NOTIFICATION_CENTER: &str = "UserNotificationCenter";
const SYSTEM_DIALOG_OWNERS: &[&str] = &[
    "SecurityAgent",
    "coreautha",
    "CoreServicesUIAgent",
    "AuthorizationHost",
    "Open and Save Panel Service",
    "OpenAndSavePanelService",
    "com.apple.appkit.xpc.openAndSavePanelService",
];

fn input_blocked(event: &str, display_id: Option<u64>, reason: &str) {
    tracing::debug!(event, ?display_id, reason, "app view input blocked");
}

fn notification_center(owner: &str) -> bool {
    matches!(
        owner,
        NOTIFICATION_CENTER | "Notification Center" | "NotificationCenter"
    )
}

fn system_window(window: &DesktopWindow) -> bool {
    let owner = window.owner.name.as_str();
    if notification_center(owner) {
        window.size.0 >= 200.0 && window.size.1 >= 96.0
    } else {
        SYSTEM_DIALOG_OWNERS.contains(&owner)
    }
}

pub(super) fn system_window_ids(windows: &[DesktopWindow]) -> HashSet<(u32, u64)> {
    windows
        .iter()
        .filter(|window| system_foreground(&window.owner.name))
        .map(|window| (window.owner.pid, window.id))
        .collect()
}

fn system_foreground(owner: &str) -> bool {
    SYSTEM_DIALOG_OWNERS.contains(&owner)
        || notification_center(owner)
        || matches!(owner, "Spotlight" | "loginwindow")
}

fn foreign_foreground(owner: &DesktopApplication, target_pid: u32) -> bool {
    owner.pid != target_pid
        && owner.pid != std::process::id()
        && !system_foreground(&owner.name)
        && !matches!(owner.name.as_str(), "Window Server" | "WindowServer")
}

fn system_input_owner(
    backend: &dyn AppViewBackend,
    foreground: Option<&DesktopApplication>,
    windows: &[DesktopWindow],
    target_pid: u32,
) -> Option<DesktopApplication> {
    let system_owner = |owner: &DesktopApplication| {
        if owner.pid == target_pid {
            return None;
        }
        // Quartz can name a system service whose workspace name is localized.
        windows
            .iter()
            .find(|window| window.owner.pid == owner.pid && system_foreground(&window.owner.name))
            .map(|window| window.owner.clone())
            .or_else(|| system_foreground(&owner.name).then(|| owner.clone()))
    };
    foreground
        .and_then(system_owner)
        .or_else(|| backend.keyboard_focus().as_ref().and_then(system_owner))
}

impl PublishedAppView {
    pub(super) fn establish_system_window_baseline(&self, backend: &dyn AppViewBackend) {
        // If the window server was unavailable at start, use its first successful snapshot.
        if self.initial_system_windows.get().is_none()
            && let Ok(windows) = backend.initial_desktop_windows()
        {
            self.initial_system_windows
                .get_or_init(|| system_window_ids(&windows));
        }
    }
}

#[derive(Clone, Copy, Default, PartialEq, Eq)]
struct Focus {
    display: Option<u64>,
    app_view: bool,
}

#[cfg(all(target_os = "macos", feature = "files", feature = "clipboard"))]
impl Focus {
    fn allows_file_paste(self, target_has_focus: bool) -> bool {
        // An external drag can target a window while its source holds local focus.
        self.display.is_none() || target_has_focus
    }
}

#[derive(Default)]
enum Pointer {
    #[default]
    Unknown,
    Desktop,
    App(wire::MouseMove, Option<LogicalPoint>, u64),
}

enum PointerHit {
    Desktop,
    App(Rc<PublishedAppView>, DisplayInfo),
    Blocked,
}

#[derive(PartialEq, Eq)]
enum ForegroundStatus {
    AlreadyActive,
    Activated,
    Blocked,
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum Button {
    Desktop,
    App(u32),
    Blocked,
}

struct ForegroundCandidate {
    pid: u32,
    since: Instant,
    reported: bool,
}

#[derive(Default)]
pub(in crate::runtime::host) struct AppViewInput {
    focus: Focus,
    focus_reported: bool,
    recent_app_focus: Vec<(u64, u64)>,
    notices_enabled: bool,
    frontmost: HashMap<u64, u32>,
    pointer: Pointer,
    buttons: HashMap<wire::MouseButtonKind, Button>,
    keys: Keys,
    app_notices: HashMap<(u64, u64), NoticeState>,
    notice_seq: u64,
    notices: Vec<wire::AppViewNotice>,
    #[cfg(all(target_os = "macos", feature = "files", feature = "clipboard"))]
    pub(super) file_press: Option<super::file_drop::FilePress>,
    #[cfg(all(target_os = "macos", feature = "files", feature = "clipboard"))]
    file_press_serial: u64,
}

impl AppViewInput {
    pub(in crate::runtime::host) fn enable_notices(&mut self, supported: bool) {
        self.notices_enabled |= supported;
    }

    pub(in crate::runtime::host) fn remap_display(&mut self, old: u64, new: u64) {
        if self.focus.display == Some(old) {
            self.focus.display = Some(new);
        }
        for (_, display) in &mut self.recent_app_focus {
            if *display == old {
                *display = new;
            }
        }
        if let Some(pid) = self.frontmost.remove(&old) {
            self.frontmost.insert(new, pid);
        }
    }

    pub(in crate::runtime::host) fn release(
        &mut self,
        injector: &mut dyn InputInjector,
    ) -> kd_input::Result<()> {
        #[cfg(all(target_os = "macos", feature = "files", feature = "clipboard"))]
        {
            self.file_press = None;
        }
        for (&kind, button) in &mut self.buttons {
            if let Button::App(pid) = *button {
                injector
                    .cancel_app_view_button(mouse_button(kind).expect("validated button"), pid)?;
                *button = Button::Blocked;
            }
        }
        self.buttons
            .values_mut()
            .for_each(|button| *button = Button::Blocked);
        self.keys.forget();
        injector.release_all()
    }

    #[cfg(all(target_os = "macos", feature = "files", feature = "clipboard"))]
    pub(super) fn take_file_press(
        &mut self,
        injector: &mut dyn InputInjector,
        pid: u32,
    ) -> kd_input::Result<()> {
        let end = kd_input::HidUsage::keyboard(0x29);
        let pressed = injector.key(end, true);
        let released = injector.key(end, false);
        self.file_press = None;
        self.buttons.remove(&wire::MouseButtonKind::Left);
        let mouse_up = injector.cancel_app_view_button(MouseButton::Left, pid);
        pressed.and(released).and(mouse_up)
    }

    fn notices_for(&mut self, app: &PublishedAppView) -> &mut NoticeState {
        self.app_notices.entry((app.owner, app.id)).or_default()
    }

    pub(super) fn forget_app(&mut self, owner: u64, id: u64) {
        self.app_notices.remove(&(owner, id));
        self.recent_app_focus
            .retain(|&(app, _)| id != 0 && app != id);
    }

    fn remember_app_focus(&mut self, app: u64, display: u64) {
        self.recent_app_focus.retain(|&(id, _)| id != app);
        self.recent_app_focus.push((app, display));
    }

    fn reset_foreground_notices(&mut self) {
        for notices in self.app_notices.values_mut() {
            notices.foreign_foreground = None;
        }
    }

    fn notify(
        &mut self,
        app: &PublishedAppView,
        kind: NoticeKind,
        owner: &DesktopApplication,
        display_id: Option<u64>,
        now: Instant,
    ) {
        let notices = self.notices_for(app);
        let log = notices
            .notice_logged_at
            .get(&kind)
            .is_none_or(|last| now.duration_since(*last) >= NOTICE_INTERVAL);
        if log {
            notices.notice_logged_at.insert(kind, now);
            tracing::info!(?kind, owner = %owner.name, pid = owner.pid, ?display_id, "app view notice");
        }
        if !self.notices_enabled || (kind == NoticeKind::InputBlocked && !log) {
            return;
        }
        self.notice_seq += 1;
        self.notices.push(wire::AppViewNotice {
            kind: kind as i32,
            app_name: app.target.app_name.clone(),
            owner: owner.name.clone(),
            seq: self.notice_seq,
            display_id,
            app_view_id: app.scoped_id,
        });
    }
}

#[derive(Default)]
struct NoticeState {
    seen_windows: HashSet<(u32, u64)>,
    foreign_foreground: Option<ForegroundCandidate>,
    notice_logged_at: HashMap<NoticeKind, Instant>,
}

impl NoticeState {
    fn observe_foreground(&mut self, pid: Option<u32>, now: Instant) -> bool {
        let Some(pid) = pid else {
            self.foreign_foreground = None;
            return false;
        };
        let candidate = self.foreign_foreground.get_or_insert(ForegroundCandidate {
            pid,
            since: now,
            reported: false,
        });
        if candidate.pid != pid {
            *candidate = ForegroundCandidate {
                pid,
                since: now,
                reported: false,
            };
        }
        if candidate.reported || now.duration_since(candidate.since) < FOREGROUND_DEBOUNCE {
            return false;
        }
        candidate.reported = true;
        true
    }
}

impl HostSession {
    fn app_view_mapping_applies(&self) -> bool {
        // Phones offer the Mac modifiers directly, so their shortcuts arrive as intended.
        cfg!(target_os = "macos")
            && matches!(
                self.session.ready().expect("authenticated").peer_platform,
                wire::Platform::Windows | wire::Platform::Linux
            )
    }

    pub(super) fn app_view_key_mapping(&self, id: u64) -> Option<wire::AppViewKeyMapping> {
        let app = self.owned_app_view(id)?;
        Some(wire::AppViewKeyMapping {
            applies: self.app_view_mapping_applies(),
            enabled: app.key_mapping_enabled.get(),
            default: app.key_mapping_default,
        })
    }

    async fn app_view_input_allowed(&self, grants: &[Permission]) -> bool {
        grants.contains(&Permission::View)
            && grants.contains(&Permission::Input)
            && self.collaboration().peer().can_inject()
            && self.windows_ready()
            && !self.macos_locked()
            && self.read_macos_screen_lock().await != Some(true)
            && !self.elevation_preparing()
            && !self
                .features
                .as_ref()
                .is_some_and(|features| features.input_suspended())
    }

    pub(in crate::runtime::host) async fn app_view_input_request(
        &mut self,
        request: wire::AppViewRequest,
        grants: &[Permission],
    ) -> Result<()> {
        assert!(is_app_view_input(&request));
        if request.request_id == 0 {
            return Err(Error::Protocol("invalid app view request ID"));
        }
        self.app_view_input.borrow_mut().enable_notices(true);
        let allowed = self.app_view_input_allowed(grants).await;
        if request.action() == Action::ProbeDrag {
            let native_drag = allowed
                && request.pointer.as_ref().is_some_and(|mouse| {
                    let Some((app, id)) =
                        self.window_for_input(mouse.display_id, request.pointer_window_id)
                    else {
                        return false;
                    };
                    let Some((point, ..)) = self.app_window_point(mouse, request.pointer_window_id)
                    else {
                        return false;
                    };
                    self.app_view_backend
                        .as_ref()
                        .is_some_and(|backend| backend.native_drag(&app.target, id, point))
                });
            return self
                .send_window_result(request.request_id, None, Status::Success, None, native_drag)
                .await;
        }
        if request.action() == Action::FocusDisplay {
            self.app_view_focus(request.display_id, allowed, true);
            return self
                .session
                .control_sender()
                .send(message(self.app_view_result_payload(wire::AppViewResult {
                    request_id: request.request_id,
                    status: Status::Success as i32,
                    ..Default::default()
                })))
                .await;
        }
        let target = self.requested_app_view(request.app_view_id);
        let published = target.and_then(|id| self.owned_app_view(id));
        let status = if !grants.contains(&Permission::View) {
            Status::ViewDenied
        } else if !grants.contains(&Permission::Input) {
            Status::InputDenied
        } else if let (Some(enabled), Some(active), Some(app)) = (
            request.key_mapping_enabled,
            target.and_then(|id| self.app_views.get_mut(&id)),
            published,
        ) {
            if app.key_mapping_enabled.replace(enabled) != enabled {
                active.key_mapping_override = Some(enabled);
                if self.app_view_has_focus(&app) {
                    self.release_input()?;
                }
            }
            Status::Success
        } else if request.key_mapping_enabled.is_none() {
            Status::InvalidRequest
        } else {
            Status::NotActive
        };
        self.send_app_view_result(
            request.request_id,
            target,
            AppViewEnd::new(Reason::Unspecified).with_status(status),
            None,
            Vec::new(),
            grants,
        )
        .await
    }

    fn app_view_focus(&self, display_id: Option<u64>, allowed: bool, reported: bool) {
        if display_id.is_some_and(|id| self.displays.get(id).is_none())
            && (self.has_owned_window_app() || self.app_view_multi())
        {
            input_blocked("focus", display_id, "unknown_display");
            return;
        }
        let display_id = display_id.filter(|&id| self.displays.get(id).is_some());
        let next = Focus {
            display: display_id,
            app_view: display_id.is_some_and(|id| self.displays.is_app_view(id)),
        };
        let mut input = self.app_view_input.borrow_mut();
        input.focus_reported |= reported;
        let previous = std::mem::replace(&mut input.focus, next);
        if previous == next {
            return;
        }
        input.reset_foreground_notices();
        let app = if next.app_view {
            display_id.and_then(|id| self.app_view_for_display(id))
        } else {
            self.published_app_views().into_iter().next()
        };
        if app.is_none() && !previous.app_view {
            return;
        }
        if let Err(error) = input.release(&mut **self.resources.input.borrow_mut()) {
            tracing::warn!(%error, "could not release input on app view focus change");
            return;
        }
        self.observe_window_move(true);
        // Require a fresh position if the next window sends a click before it sends motion.
        if next.app_view
            && !matches!(&input.pointer, Pointer::App(mouse, ..) if Some(mouse.display_id) == display_id)
        {
            input.pointer = Pointer::Unknown;
        }
        tracing::debug!(?display_id, "app view input focus changed");
        if let Some(app) = app {
            if !allowed {
                input_blocked("focus", display_id, "input_unavailable");
                return;
            }
            if app.paused.get() {
                input_blocked("focus", display_id, "app_view_paused");
                return;
            }
            if self.app_view_multi()
                && let Some(display) = display_id.filter(|_| next.app_view)
            {
                input.remember_app_focus(app.id, display);
            }
            let backend = self.app_view_backend.as_ref().expect("app view backend");
            remember_foreground(&mut input, backend.as_ref(), previous);
            self.restore_app_view_focus(&mut input, &app, backend.as_ref());
        }
    }

    pub(super) async fn restore_focus_after_app_view_end(&self, grants: &[Permission]) {
        if !self.app_view_multi() {
            return;
        }
        let live_display = |id, preferred: Option<u64>| {
            let app = self.owned_app_view(id).filter(|app| !app.paused.get())?;
            preferred
                .filter(|&display| {
                    self.app_view_for_display(display)
                        .is_some_and(|current| Rc::ptr_eq(&current, &app))
                })
                .or_else(|| self.displays.id(&app.snapshot.id))
        };
        let next = {
            let input = self.app_view_input.borrow();
            if !input.focus.app_view
                || input
                    .focus
                    .display
                    .and_then(|id| self.app_view_for_display(id))
                    .is_some_and(|app| !app.paused.get())
            {
                return;
            }
            if self.app_view_end_all.is_some() {
                None
            } else {
                input
                    .recent_app_focus
                    .iter()
                    .rev()
                    .map(|&(app, display)| (app, Some(display)))
                    .chain(self.app_views.keys().rev().map(|&app| (app, None)))
                    .find_map(|(app, display)| live_display(app, display))
            }
        };
        self.app_view_focus(next, self.app_view_input_allowed(grants).await, false);
    }

    pub(super) fn remember_app_view_foreground(&self) {
        let mut input = self.app_view_input.borrow_mut();
        let focus = input.focus;
        if let Some(backend) = &self.app_view_backend {
            remember_foreground(&mut input, backend.as_ref(), focus);
        }
    }

    pub(super) fn app_view_ready(&self, old: Option<u64>, id: u64, app: &PublishedAppView) {
        let mut input = self.app_view_input.borrow_mut();
        if let Some(old) = old {
            input.remap_display(old, id);
            return;
        }
        let backend = self.app_view_backend.as_ref().expect("app view backend");
        if self.app_view_multi() && !input.focus_reported && input.focus.display.is_none() {
            input.focus = Focus {
                display: Some(id),
                app_view: true,
            };
            input.remember_app_focus(app.id, id);
        }
        if input.focus_reported || self.app_view_multi() {
            if let Some(focused) = input
                .focus
                .display
                .and_then(|id| self.app_view_for_display(id))
            {
                self.restore_app_view_focus(&mut input, &focused, backend.as_ref());
            } else {
                self.restore_app_view_focus(&mut input, app, backend.as_ref());
            }
        } else {
            // Controllers predating focus reports expect the app to be active after opening it.
            self.ensure_app_foreground(&mut input, app, backend.as_ref(), (None, 0), true, "focus");
        }
    }

    pub(super) fn focused_app_view(&self) -> Option<Rc<PublishedAppView>> {
        let focus = self.app_view_input.borrow().focus;
        if focus.app_view {
            focus.display.and_then(|id| self.app_view_for_display(id))
        } else if !self.app_view_multi() {
            self.published_app_views().into_iter().next()
        } else {
            None
        }
    }

    pub(super) fn app_view_has_focus(&self, app: &PublishedAppView) -> bool {
        !self.app_view_multi() || self.focuses_app_view(self.app_view_input.borrow().focus, app)
    }

    #[cfg(all(target_os = "macos", feature = "files", feature = "clipboard"))]
    pub(super) fn app_view_accepts_file_paste(&self, app: &PublishedAppView) -> bool {
        let focus = self.app_view_input.borrow().focus;
        !self.app_view_multi() || focus.allows_file_paste(self.focuses_app_view(focus, app))
    }

    fn restore_app_view_focus(
        &self,
        input: &mut AppViewInput,
        app: &PublishedAppView,
        backend: &dyn AppViewBackend,
    ) {
        if input.focus.app_view {
            if self.focuses_app_view(input.focus, app) {
                self.ensure_app_foreground(
                    input,
                    app,
                    backend,
                    (input.focus.display, 0),
                    true,
                    "focus",
                );
            }
        } else if let Some(pid) = input.focus.display.and_then(|id| input.frontmost.get(&id)) {
            let foreground = backend.foreground();
            if foreground.as_ref().is_some_and(|owner| owner.pid == *pid) {
                return;
            }
            let Ok(windows) = backend.desktop_windows() else {
                return;
            };
            if system_input_owner(backend, foreground.as_ref(), &windows, app.target.pid).is_some()
            {
                return;
            }
            let activated = backend.activate(*pid);
            tracing::debug!(pid, activated, "restored display foreground application");
        }
    }

    fn focuses_app_view(&self, focus: Focus, app: &PublishedAppView) -> bool {
        focus.app_view
            && focus.display.is_some_and(|id| {
                self.displays.id(&app.snapshot.id) == Some(id)
                    || self
                        .window_app_for_stream(id)
                        .is_some_and(|(owner, _)| owner.id == app.id && owner.owner == app.owner)
            })
    }

    fn app_view_input_target(
        &self,
        can_view: bool,
        display_id: Option<u64>,
        event: &str,
    ) -> Option<Rc<PublishedAppView>> {
        if !can_view {
            input_blocked(event, display_id, "view_denied");
            return None;
        }
        let Some(app) = display_id.and_then(|id| self.app_view_for_display(id)) else {
            input_blocked(event, display_id, "app_view_inactive");
            return None;
        };
        if app.paused.get() {
            input_blocked(event, display_id, "app_view_paused");
            return None;
        }
        Some(app)
    }

    fn app_view_keyboard_target(
        &self,
        input: &mut AppViewInput,
        can_view: bool,
        event: &str,
    ) -> Option<Rc<PublishedAppView>> {
        let display_id = input.focus.display;
        let app = self.app_view_input_target(can_view, display_id, event)?;
        if !self.focuses_app_view(input.focus, &app) {
            input_blocked(event, display_id, "stale_focus");
            return None;
        }
        let backend = self.app_view_backend.as_ref().expect("app view backend");
        (self.ensure_app_foreground(input, &app, backend.as_ref(), (display_id, 0), false, event)
            != ForegroundStatus::Blocked)
            .then_some(app)
    }

    fn ensure_app_foreground(
        &self,
        input: &mut AppViewInput,
        app: &PublishedAppView,
        backend: &dyn AppViewBackend,
        (display_id, window): (Option<u64>, u64),
        switching_focus: bool,
        event: &str,
    ) -> ForegroundStatus {
        let windows = match backend.desktop_windows() {
            Ok(windows) => windows,
            Err(error) => {
                tracing::debug!(
                    event, ?display_id, %error, reason = "desktop_windows_unavailable",
                    "app view input blocked"
                );
                return ForegroundStatus::Blocked;
            }
        };
        app.establish_system_window_baseline(backend);
        let foreground = backend.foreground();
        if !switching_focus {
            self.report_foreground(input, app, backend, foreground.as_ref(), &windows);
        }
        let target_frontmost = |owner: Option<&DesktopApplication>| {
            owner.is_some_and(|owner| owner.pid == app.target.pid)
        };
        if !switching_focus
            && target_frontmost(foreground.as_ref())
            && system_input_owner(backend, foreground.as_ref(), &windows, app.target.pid).is_none()
        {
            return ForegroundStatus::AlreadyActive;
        }
        let window_id = display_id
            .and_then(|id| self.window_for_input(id, window))
            .map(|(app, id)| app.window_for_activation(id));
        let deadline = Instant::now() + ACTIVATION_BUDGET;
        let mut attempts = 0;
        while attempts < ACTIVATION_ATTEMPTS {
            let now = Instant::now();
            if now >= deadline {
                break;
            }
            attempts += 1;
            let attempt_deadline = (now + ACTIVATION_ATTEMPT_BUDGET).min(deadline);
            let activated = crate::runtime::in_runtime_operation(
                crate::runtime::RuntimeOperation::Input,
                || {
                    window_id.map_or_else(
                        || backend.activate_target(&app.target, attempt_deadline),
                        |id| backend.raise_app_window(&app.target, id, attempt_deadline),
                    )
                },
            );
            let foreground = backend.foreground();
            if activated
                && target_frontmost(foreground.as_ref())
                && system_input_owner(backend, foreground.as_ref(), &windows, app.target.pid)
                    .is_none()
            {
                input.notices_for(app).foreign_foreground = None;
                return ForegroundStatus::Activated;
            }
            if attempts < ACTIVATION_ATTEMPTS {
                let remaining = deadline.saturating_duration_since(Instant::now());
                std::thread::sleep(remaining.min(ACTIVATION_RETRY_DELAY));
            }
        }
        let windows = backend.desktop_windows().unwrap_or(windows);
        let foreground = backend.foreground();
        if let Some(owner) =
            system_input_owner(backend, foreground.as_ref(), &windows, app.target.pid)
        {
            let window = windows.iter().find(|window| window.owner.pid == owner.pid);
            let reason = if window.is_some() {
                "system_window"
            } else {
                "system_foreground"
            };
            tracing::debug!(
                event, ?display_id, window_id = ?window.map(|window| window.id),
                blocker_pid = owner.pid, owner = %owner.name, reason, attempts,
                "app view input blocked"
            );
            self.report_system_window(input, app, backend, &owner, window, true);
            return ForegroundStatus::Blocked;
        }
        let owner = foreground.unwrap_or_else(|| DesktopApplication {
            pid: 0,
            name: String::new(),
        });
        tracing::debug!(
            event,
            ?display_id,
            pid = app.target.pid,
            foreground_pid = owner.pid,
            ?window_id,
            attempts,
            reason = "activation_failed",
            "app view input blocked"
        );
        let window = windows.iter().find(|window| window.owner.pid == owner.pid);
        input.notify(
            app,
            NoticeKind::ForegroundChanged,
            &owner,
            self.notice_display(backend, window),
            Instant::now(),
        );
        ForegroundStatus::Blocked
    }

    pub(in crate::runtime::host) fn app_view_motion(
        &self,
        mouse: &wire::MouseMove,
        window: u64,
        injector: &mut dyn InputInjector,
        cursor: Option<&mut CursorFeedback>,
        can_view: bool,
    ) -> Result<bool> {
        let mut input = self.app_view_input.borrow_mut();
        if self.displays.is_app_view(mouse.display_id) {
            for (&kind, state) in &mut input.buttons {
                if *state == Button::Desktop {
                    injector.mouse_button(mouse_button(kind)?, false)?;
                    *state = Button::Blocked;
                }
            }
            input.pointer = Pointer::App(*mouse, None, window);
            let display_id = Some(mouse.display_id);
            if self
                .app_view_input_target(can_view, display_id, "motion")
                .is_some_and(|app| {
                    !self.app_view_multi() || self.focuses_app_view(input.focus, &app)
                })
            {
                if let Some((point, local, _)) = self.app_view_pointer(mouse, window) {
                    injector.mouse_move_workspace(point.x, point.y)?;
                    input.pointer = Pointer::App(*mouse, Some(point), window);
                    if let Some(cursor) = cursor {
                        cursor.injected(mouse.display_id, local, tokio::time::Instant::now());
                    }
                } else {
                    input_blocked("motion", display_id, "unavailable_pointer_position");
                }
            }
            self.observe_window_move(false);
            return Ok(true);
        }
        if self.displays.get(mouse.display_id).is_some() {
            input.pointer = Pointer::Desktop;
        }
        Ok(self.app_view_multi() && input.focus.app_view)
    }

    pub(in crate::runtime::host) fn inject_window_pointer(
        &self,
        pointer: wire::AppViewPointer,
        window: u64,
        injector: &mut dyn InputInjector,
        cursor: Option<&mut CursorFeedback>,
        can_view: bool,
        received_at: Instant,
    ) -> Result<()> {
        use wire::app_view_pointer::Action;
        let Some(mouse) = pointer.position else {
            input_blocked("window_pointer", None, "missing_pointer_position");
            return Ok(());
        };
        let Some((app, _)) = self.window_for_input(mouse.display_id, window) else {
            input_blocked(
                "window_pointer",
                Some(mouse.display_id),
                "stale_window_stream",
            );
            if matches!(pointer.action, Some(Action::Button(event)) if event.state() == wire::KeyState::Up)
                && (!self.app_view_multi()
                    || self.app_view_input.borrow().focus.display == Some(mouse.display_id))
            {
                self.app_view_input.borrow_mut().release(injector)?;
                self.observe_window_move(true);
            }
            return Ok(());
        };
        if self.app_view_multi() && !self.app_view_has_focus(&app) {
            input_blocked(
                "window_pointer",
                Some(mouse.display_id),
                "inactive_app_view",
            );
            return Ok(());
        }
        let payload = match pointer.action {
            Some(Action::Button(event)) => Payload::MouseButton(event),
            Some(Action::Wheel(event)) => Payload::MouseWheel(event),
            None => {
                self.app_view_motion(&mouse, window, injector, cursor, can_view)?;
                return Ok(());
            }
        };
        {
            let mut input = self.app_view_input.borrow_mut();
            let positioned = match (&input.pointer, &payload) {
                (Pointer::App(previous, point, id), Payload::MouseButton(edge))
                    if *previous == mouse
                        && *id == window
                        && edge.state() == wire::KeyState::Up
                        && input.buttons.get(&edge.button())
                            == Some(&Button::App(app.target.pid)) =>
                {
                    *point
                }
                _ => None,
            };
            // Recheck the hit for every release. With no change of target or geometry,
            // another native move here would post a synthetic drag between the click edges.
            input.pointer = Pointer::App(mouse, positioned, window);
        }
        if self.filter_app_view_input(&payload, injector, can_view, received_at)? {
            Ok(())
        } else {
            inject(injector, &self.displays, message(payload), cursor)
        }
    }

    /// Whether typing on the desktop would land in another participant's application on its
    /// own display, which this controller is not looking at.
    fn keyboard_in_other_app_view(&self) -> bool {
        let Some(backend) = &self.app_view_backend else {
            return false;
        };
        let member = self.collaboration();
        let owner = member.peer().id();
        let slot = member.app_view_slot();
        let views = slot.current.borrow();
        let mut others = views.values().filter(|app| app.owner != owner).peekable();
        if others.peek().is_none() {
            return false;
        }
        let Some(front) = backend.foreground() else {
            return false;
        };
        let mut others = others.filter(|app| app.target.pid == front.pid).peekable();
        if others.peek().is_none() {
            return false;
        }
        // The application may also have a window on the shared desktop.
        backend
            .desktop_windows()
            .ok()
            .and_then(|windows| {
                windows
                    .into_iter()
                    .find(|window| window.owner.pid == front.pid)
            })
            .and_then(|window| backend.window_display(&window))
            .is_some_and(|display| others.any(|app| app.snapshot.id == display))
    }

    pub(in crate::runtime::host) fn filter_app_view_input(
        &self,
        payload: &Payload,
        injector: &mut dyn InputInjector,
        can_view: bool,
        received_at: Instant,
    ) -> Result<bool> {
        let mut input = self.app_view_input.borrow_mut();
        let focused_display = input.focus.display;
        if self.app_view_multi() && !self.app_views.is_empty() {
            if focused_display.is_none() {
                return Ok(true);
            }
            if !input.focus.app_view
                && matches!(payload, Payload::KeyEvent(_) | Payload::TextInput(_))
                && self
                    .app_view_backend
                    .as_ref()
                    .and_then(|backend| backend.foreground())
                    .is_some_and(|front| {
                        self.published_app_views()
                            .iter()
                            .any(|app| app.target.pid == front.pid)
                    })
            {
                input_blocked(
                    "keyboard",
                    focused_display,
                    "app_view_foreground_on_desktop",
                );
                return Ok(true);
            }
            if matches!(payload, Payload::MouseButton(_) | Payload::MouseWheel(_))
                && let Pointer::App(mouse, ..) = &input.pointer
                && self
                    .app_view_for_display(mouse.display_id)
                    .is_none_or(|app| !self.focuses_app_view(input.focus, &app))
            {
                return Ok(true);
            }
        }
        match payload {
            Payload::KeyEvent(event) => {
                let Some((key, down)) = Key::parse(event)? else {
                    if input.focus.app_view {
                        input_blocked("key", focused_display, "unsupported_key");
                    }
                    return Ok(true);
                };
                if !input.focus.app_view {
                    if down && self.keyboard_in_other_app_view() {
                        input_blocked("key", focused_display, "other_app_view_foreground");
                        input.keys.suppress(key, down);
                    } else if !input.keys.skip_edge(key, down) {
                        key.inject(injector, down)?;
                    }
                    return Ok(true);
                }
                if let Some(app) = self.app_view_keyboard_target(&mut input, can_view, "key") {
                    if down && let Some(owned) = self.app_views.get(&app.id) {
                        owned.lease.remote_window_input();
                    }
                    let mapping = self
                        .app_view_mapping_applies()
                        .then(|| app.key_mapping_enabled.get());
                    input
                        .keys
                        .edge(key, down, mapping, |key, down| key.inject(injector, down))?;
                    return Ok(true);
                }
                input.release(injector)?;
                input.keys.suppress(key, down);
                Ok(true)
            }
            Payload::TextInput(_) if !input.focus.app_view && self.keyboard_in_other_app_view() => {
                input_blocked("text", focused_display, "other_app_view_foreground");
                Ok(true)
            }
            Payload::TextInput(_) if input.focus.app_view => {
                let app = self.app_view_keyboard_target(&mut input, can_view, "text");
                if let Some(owned) = app.as_ref().and_then(|app| self.app_views.get(&app.id)) {
                    owned.lease.remote_window_input();
                }
                Ok(app.is_none())
            }
            Payload::MouseButton(event) => {
                let button = mouse_button(event.button())?;
                let down = down(event.state)?;
                #[cfg(all(target_os = "macos", feature = "files", feature = "clipboard"))]
                if button == MouseButton::Left && !down {
                    input.file_press = None;
                }
                let action = if down { "button_down" } else { "button_up" };
                let display = match input.pointer {
                    Pointer::App(mouse, ..) => Some(mouse.display_id),
                    _ => focused_display,
                };
                let prior = input.buttons.get(&event.button()).copied();
                if prior == Some(Button::Blocked) {
                    input_blocked(action, display, "press_blocked");
                    if !down {
                        input.buttons.remove(&event.button());
                    }
                    return Ok(true);
                }
                let hit = self.app_view_hit(
                    &mut input,
                    injector,
                    can_view,
                    action,
                    down && prior.is_none(),
                )?;
                match (hit, prior) {
                    (PointerHit::Desktop, None | Some(Button::Desktop)) => {
                        if down {
                            input.buttons.insert(event.button(), Button::Desktop);
                        } else {
                            input.buttons.remove(&event.button());
                        }
                        Ok(false)
                    }
                    (PointerHit::App(app, stage), None) if down => {
                        let Pointer::App(mouse, _, window) = input.pointer else {
                            unreachable!("app view hit requires an app view pointer");
                        };
                        if self.focuses_app_view(input.focus, &app)
                            && self.app_view_mapping_applies()
                        {
                            input
                                .keys
                                .click(app.key_mapping_enabled.get(), |key, down| {
                                    key.inject(injector, down)
                                })?;
                        }
                        input
                            .buttons
                            .insert(event.button(), Button::App(app.target.pid));
                        if let Pointer::App(_, Some(point), _) = input.pointer {
                            tracing::debug!(
                                display_id = mouse.display_id,
                                frame_x = mouse.x,
                                frame_y = mouse.y,
                                quartz_x = point.x,
                                quartz_y = point.y,
                                "posting app view button down"
                            );
                        }
                        if event.button() == wire::MouseButtonKind::Left {
                            self.begin_window_move(mouse.display_id, window);
                        }
                        #[cfg(all(target_os = "macos", feature = "files", feature = "clipboard"))]
                        let file_baseline = (button == MouseButton::Left
                            && self.features.as_ref().is_some_and(|features| {
                                features.app_files().app_view_file_permissions().1
                            }))
                        .then(kd_clipboard::drag_change_count);
                        if let Some(owned) = self.app_views.get(&app.id) {
                            owned.lease.remote_window_input();
                        }
                        let injected_at = Instant::now();
                        // Quartz may publish the menu while the native post is still returning.
                        let window_id =
                            self.record_window_click(mouse.display_id, window, &stage, injected_at);
                        injector.mouse_button(button, true)?;
                        let posted_at = Instant::now();
                        if let Some(window_id) = window_id
                            && popup_trace::enabled()
                        {
                            tracing::info!(
                                window_id,
                                stream_id = mouse.display_id,
                                received_us = popup_trace::uptime_us(received_at),
                                injected_us = popup_trace::uptime_us(injected_at),
                                posted_us = popup_trace::uptime_us(posted_at),
                                "app view popup input"
                            );
                        }
                        #[cfg(all(target_os = "macos", feature = "files", feature = "clipboard"))]
                        if let Some(baseline) = file_baseline {
                            input.file_press_serial = input.file_press_serial.wrapping_add(1);
                            input.file_press = Some(super::file_drop::FilePress {
                                serial: input.file_press_serial,
                                display: mouse.display_id,
                                window_id: window,
                                baseline,
                            });
                        }
                        Ok(true)
                    }
                    (PointerHit::App(app, _), Some(Button::App(pid))) if app.target.pid == pid => {
                        if !down {
                            injector.mouse_button(button, false)?;
                            input.buttons.remove(&event.button());
                            if event.button() == wire::MouseButtonKind::Left {
                                self.schedule_window_move_end();
                            }
                        } else {
                            input_blocked(action, display, "button_already_down");
                        }
                        Ok(true)
                    }
                    (hit, prior) => {
                        if !matches!(hit, PointerHit::Blocked) {
                            let reason = if prior.is_none() {
                                "press_missing"
                            } else {
                                "button_target_changed"
                            };
                            input_blocked(action, display, reason);
                        }
                        match prior {
                            Some(Button::App(pid)) => {
                                injector.cancel_app_view_button(button, pid)?
                            }
                            Some(Button::Desktop) => injector.mouse_button(button, false)?,
                            _ => {}
                        }
                        if down {
                            input.buttons.insert(event.button(), Button::Blocked);
                        } else {
                            input.buttons.remove(&event.button());
                            if event.button() == wire::MouseButtonKind::Left {
                                self.observe_window_move(true);
                            }
                        }
                        Ok(true)
                    }
                }
            }
            Payload::MouseWheel(_) => Ok(matches!(
                self.app_view_hit(&mut input, injector, can_view, "wheel", false)?,
                PointerHit::Blocked
            )),
            _ => Ok(false),
        }
    }

    fn app_view_hit(
        &self,
        input: &mut AppViewInput,
        injector: &mut dyn InputInjector,
        can_view: bool,
        event: &str,
        activate: bool,
    ) -> Result<PointerHit> {
        let (mouse, mut positioned, window) = match input.pointer {
            Pointer::App(mouse, point, window) => (mouse, point, window),
            Pointer::Unknown if input.focus.app_view => {
                input_blocked(event, input.focus.display, "missing_pointer_position");
                return Ok(PointerHit::Blocked);
            }
            Pointer::Desktop if self.app_view_multi() && input.focus.app_view => {
                return Ok(PointerHit::Blocked);
            }
            _ => return Ok(PointerHit::Desktop),
        };
        let display_id = Some(mouse.display_id);
        let Some(app) = self.app_view_input_target(can_view, display_id, event) else {
            return Ok(PointerHit::Blocked);
        };
        if self.app_view_multi() && !self.focuses_app_view(input.focus, &app) {
            input_blocked(event, display_id, "inactive_app_view");
            return Ok(PointerHit::Blocked);
        }
        let Some((mut point, _, mut stage)) = self.app_view_pointer(&mouse, window) else {
            input_blocked(event, display_id, "unavailable_pointer_position");
            return Ok(PointerHit::Blocked);
        };
        let backend = self.app_view_backend.as_ref().expect("app view backend");
        if activate {
            let raise = window != 0 && !self.window_accepts_hit(&app, window, point);
            let status = self.ensure_app_foreground(
                input,
                &app,
                backend.as_ref(),
                (display_id, window),
                raise,
                event,
            );
            if status == ForegroundStatus::Blocked {
                return Ok(PointerHit::Blocked);
            }
            if status == ForegroundStatus::Activated {
                // Raising a window can change the mapping from stream pixels to the desktop.
                let Some((raised_point, _, raised_stage)) = self.app_view_pointer(&mouse, window)
                else {
                    input_blocked(
                        event,
                        display_id,
                        "pointer_position_unavailable_after_activation",
                    );
                    return Ok(PointerHit::Blocked);
                };
                point = raised_point;
                stage = raised_stage;
                positioned = None;
            }
        }
        if let Some(owner) = backend.application_at_position(point)
            && owner.pid != app.target.pid
        {
            let system = system_foreground(&owner.name);
            let reason = if system {
                "system_window_at_pointer"
            } else {
                "foreign_process_at_pointer"
            };
            tracing::debug!(
                event, ?display_id, reason, target_pid = app.target.pid, hit_pid = owner.pid,
                owner = %owner.name, "app view input blocked"
            );
            let baseline_hit = system
                && app.initial_system_windows.get().is_some_and(|baseline| {
                    backend.desktop_windows().is_ok_and(|windows| {
                        windows
                            .iter()
                            .find(|window| window.owner.pid == owner.pid && window.contains(point))
                            .is_some_and(|window| baseline.contains(&(owner.pid, window.id)))
                    })
                });
            if !baseline_hit {
                input.notify(
                    &app,
                    NoticeKind::InputBlocked,
                    &owner,
                    display_id,
                    Instant::now(),
                );
            }
            return Ok(PointerHit::Blocked);
        }
        if let Some((_, id)) = self.window_for_input(mouse.display_id, window)
            && !self.window_accepts_hit(&app, id, point)
        {
            tracing::debug!(
                event,
                ?display_id,
                window_id = id,
                reason = "window_not_hit",
                "app view input blocked"
            );
            return Ok(PointerHit::Blocked);
        }
        if activate
            && backend
                .foreground()
                .is_none_or(|owner| owner.pid != app.target.pid)
        {
            input_blocked(event, display_id, "foreground_changed_during_hit_test");
            return Ok(PointerHit::Blocked);
        }
        if Some(point) != positioned {
            injector.mouse_move_workspace(point.x, point.y)?;
            if let Pointer::App(_, position, _) = &mut input.pointer {
                *position = Some(point);
            }
        }
        Ok(PointerHit::App(app, stage))
    }

    pub(in crate::runtime::host) async fn poll_app_view_notices(
        &self,
        grants: &[Permission],
    ) -> Result<()> {
        if let Some(backend) = &self.app_view_backend
            && grants.contains(&Permission::View)
            && grants.contains(&Permission::Input)
        {
            let mut input = self.app_view_input.borrow_mut();
            if input.notices_enabled
                && let Ok(windows) = backend.desktop_windows()
            {
                for app in self
                    .published_app_views()
                    .into_iter()
                    .filter(|app| !app.paused.get())
                {
                    let focused = self.focuses_app_view(input.focus, &app);
                    if !focused
                        && (app.owner != self.collaboration().peer().id() || self.app_view_multi())
                    {
                        continue;
                    }
                    app.establish_system_window_baseline(backend.as_ref());
                    for window in windows.iter().filter(|window| {
                        window.owner.pid != app.target.pid && system_window(window)
                    }) {
                        self.report_system_window(
                            &mut input,
                            &app,
                            backend.as_ref(),
                            &window.owner,
                            Some(window),
                            false,
                        );
                    }
                    if focused {
                        let foreground = backend.foreground();
                        self.report_foreground(
                            &mut input,
                            &app,
                            backend.as_ref(),
                            foreground.as_ref(),
                            &windows,
                        );
                    }
                }
            }
        }
        self.send_app_view_notices().await
    }

    pub(in crate::runtime::host) async fn send_app_view_notices(&self) -> Result<()> {
        let notices = std::mem::take(&mut self.app_view_input.borrow_mut().notices);
        let sender = self.session.control_sender();
        for notice in notices {
            sender
                .send(message(self.app_view_result_payload(wire::AppViewResult {
                    status: Status::Success as i32,
                    app_view_id: notice.app_view_id,
                    notice: Some(Box::new(notice)),
                    ..Default::default()
                })))
                .await?;
        }
        Ok(())
    }

    fn report_system_window(
        &self,
        input: &mut AppViewInput,
        app: &PublishedAppView,
        backend: &dyn AppViewBackend,
        owner: &DesktopApplication,
        window: Option<&DesktopWindow>,
        blocks_input: bool,
    ) {
        let window_id = window.map(|window| window.id);
        let key = (owner.pid, window_id.unwrap_or(0));
        if input.notices_enabled
            && (blocks_input
                || app
                    .initial_system_windows
                    .get()
                    .is_some_and(|initial| !initial.contains(&key)))
            && input.notices_for(app).seen_windows.insert(key)
        {
            tracing::debug!(
                ?window_id,
                pid = owner.pid,
                blocks_input,
                "app view system window notice"
            );
            input.notify(
                app,
                NoticeKind::SystemWindow,
                owner,
                self.notice_display(backend, window),
                Instant::now(),
            );
        }
    }

    fn report_foreground(
        &self,
        input: &mut AppViewInput,
        app: &PublishedAppView,
        backend: &dyn AppViewBackend,
        foreground: Option<&DesktopApplication>,
        windows: &[DesktopWindow],
    ) {
        let foreground = foreground.filter(|owner| foreign_foreground(owner, app.target.pid));
        let now = Instant::now();
        if input
            .notices_for(app)
            .observe_foreground(foreground.map(|owner| owner.pid), now)
            && let Some(owner) = foreground
        {
            let window = windows.iter().find(|window| window.owner.pid == owner.pid);
            input.notify(
                app,
                NoticeKind::ForegroundChanged,
                owner,
                self.notice_display(backend, window),
                now,
            );
        }
    }

    fn notice_display(
        &self,
        backend: &dyn AppViewBackend,
        window: Option<&DesktopWindow>,
    ) -> Option<u64> {
        if let Some(window) = window {
            return backend
                .window_display(window)
                .and_then(|capture| self.displays.id(&capture));
        }
        self.displays
            .entries()
            .iter()
            .find_map(|(id, display)| display.is_primary.then_some(*id))
    }
}

fn remember_foreground(input: &mut AppViewInput, backend: &dyn AppViewBackend, focus: Focus) {
    if !focus.app_view
        && let Some(id) = focus.display
        && let Some(owner) = backend
            .foreground()
            .filter(|owner| !system_foreground(&owner.name))
    {
        input.frontmost.insert(id, owner.pid);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[cfg(all(target_os = "macos", feature = "files", feature = "clipboard"))]
    #[test]
    fn a_file_drop_can_target_an_app_while_the_local_source_has_focus() {
        assert!(Focus::default().allows_file_paste(false));
        let app_focus = Focus {
            display: Some(4),
            app_view: true,
        };
        assert!(app_focus.allows_file_paste(true));
        assert!(!app_focus.allows_file_paste(false));
        let desktop_focus = Focus {
            display: Some(1),
            app_view: false,
        };
        assert!(!desktop_focus.allows_file_paste(false));
    }

    #[test]
    fn input_block_notices_allow_one_per_second_without_throttling_system_windows() {
        use kd_testkit::pattern::PatternCapturer;

        let mut input = AppViewInput::default();
        input.enable_notices(true);
        let start = Instant::now();
        let app = PublishedAppView {
            owner: 1,
            id: 2,
            scoped_id: 0,
            target: AppViewTarget {
                display: 4,
                pid: 42,
                process_started: None,
                app_name: "Browser".into(),
            },
            initial_system_windows: Arc::default(),
            key_mapping_default: true,
            key_mapping_enabled: Cell::new(true),
            snapshot: PatternCapturer::new(320, 180)
                .unwrap()
                .displays()
                .unwrap()
                .remove(0),
            paused: Cell::new(false),
            activity_allowed: Arc::new(AtomicBool::new(true)),
            stream: RefCell::default(),
            timing: CaptureTiming {
                request_id: 0,
                requested: start,
                display_ready: start,
            },
            seamless: None,
        };
        for (kind, pid, name, millis) in [
            (NoticeKind::InputBlocked, 20, "Editor", 0),
            (NoticeKind::InputBlocked, 21, "Terminal", 999),
            (NoticeKind::SystemWindow, 22, "SecurityAgent", 999),
            (NoticeKind::InputBlocked, 21, "Terminal", 1000),
        ] {
            input.notify(
                &app,
                kind,
                &DesktopApplication {
                    pid,
                    name: name.into(),
                },
                Some(4),
                start + Duration::from_millis(millis),
            );
        }
        let observed: Vec<_> = input
            .notices
            .iter()
            .map(|notice| (notice.kind(), notice.seq, notice.owner.as_str()))
            .collect();
        assert_eq!(
            observed,
            [
                (NoticeKind::InputBlocked, 1, "Editor"),
                (NoticeKind::SystemWindow, 2, "SecurityAgent"),
                (NoticeKind::InputBlocked, 3, "Terminal"),
            ]
        );
    }

    #[test]
    fn foreground_debounce_requires_the_same_foreign_pid_for_a_full_second() {
        let mut notices = NoticeState::default();
        let start = Instant::now();
        for (pid, millis, should_report) in [
            (Some(20), 0, false),
            (Some(20), 999, false),
            (Some(21), 1000, false),
            (None, 1200, false),
            (Some(21), 1300, false),
            (Some(21), 2299, false),
            (Some(21), 2300, true),
            (Some(21), 4000, false),
            (None, 4100, false),
            (Some(21), 4200, false),
            (Some(21), 5200, true),
        ] {
            assert_eq!(
                notices.observe_foreground(pid, start + Duration::from_millis(millis)),
                should_report
            );
        }
    }
}
