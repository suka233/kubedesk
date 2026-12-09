use wire::AppViewNoticeKind as NoticeKind;

use super::{keys::Keys, *};
use crate::core::is_app_view_input;

const NOTICE_INTERVAL: Duration = Duration::from_secs(1);
const FOREGROUND_DEBOUNCE: Duration = Duration::from_secs(1);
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

fn system_window(window: &DesktopWindow) -> bool {
    match window.owner.name.as_str() {
        NOTIFICATION_CENTER => window.size.0 >= 200.0 && window.size.1 >= 96.0,
        name => SYSTEM_DIALOG_OWNERS.contains(&name),
    }
}

pub(super) fn system_window_ids(windows: &[DesktopWindow]) -> HashSet<(u32, u64)> {
    windows
        .iter()
        .filter(|window| {
            let owner = window.owner.name.as_str();
            owner == NOTIFICATION_CENTER || SYSTEM_DIALOG_OWNERS.contains(&owner)
        })
        .map(|window| (window.owner.pid, window.id))
        .collect()
}

fn system_foreground(owner: &str) -> bool {
    SYSTEM_DIALOG_OWNERS.contains(&owner) || matches!(owner, "Spotlight" | "loginwindow")
}

fn foreign_foreground(owner: &DesktopApplication, target_pid: u32) -> bool {
    owner.pid != target_pid
        && owner.pid != std::process::id()
        && !system_foreground(&owner.name)
        && !matches!(
            owner.name.as_str(),
            NOTIFICATION_CENTER
                | "Notification Center"
                | "NotificationCenter"
                | "Window Server"
                | "WindowServer"
        )
}

fn keyboard_blocker<'a>(
    windows: &'a [DesktopWindow],
    foreground: Option<&DesktopApplication>,
    app: &PublishedAppView,
    backend: &dyn AppViewBackend,
) -> Option<&'a DesktopWindow> {
    const HIGH_WINDOW_LEVEL: i32 = 1_000;
    let foreground_pid = foreground.map(|owner| owner.pid);
    let foreground_window = windows
        .iter()
        .position(|window| Some(window.owner.pid) == foreground_pid);
    windows.iter().enumerate().find_map(|(index, window)| {
        (window.owner.pid != app.target.pid
            && system_window(window)
            // A high layer only affects precedence among recognized system dialogs.
            && (window.layer >= HIGH_WINDOW_LEVEL
                || Some(window.owner.pid) == foreground_pid
                || foreground_window.is_some_and(|front| index < front))
            // Notifications on a different screen do not capture the app's keyboard input.
            && !(window.owner.name == NOTIFICATION_CENTER
                && Some(window.owner.pid) != foreground_pid
                && backend
                    .window_display(window)
                    .is_some_and(|display| display != app.snapshot.id)))
        .then_some(window)
    })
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

#[derive(Default)]
enum Pointer {
    #[default]
    Unknown,
    Desktop,
    App(wire::MouseMove, Option<LogicalPoint>),
}

enum PointerHit {
    Desktop,
    App(Rc<PublishedAppView>),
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
    notices_enabled: bool,
    frontmost: HashMap<u64, u32>,
    pointer: Pointer,
    buttons: HashMap<wire::MouseButtonKind, Button>,
    keys: Keys,
    notice_app: Option<(u64, u64)>,
    seen_windows: HashSet<(u32, u64)>,
    foreign_foreground: Option<ForegroundCandidate>,
    notice_logged_at: HashMap<NoticeKind, Instant>,
    notice_seq: u64,
    notices: Vec<wire::AppViewNotice>,
}

impl AppViewInput {
    pub(in crate::runtime::host) fn enable_notices(&mut self, supported: bool) {
        self.notices_enabled |= supported;
    }

    pub(in crate::runtime::host) fn remap_display(&mut self, old: u64, new: u64) {
        if self.focus.display == Some(old) {
            self.focus.display = Some(new);
        }
        if let Some(pid) = self.frontmost.remove(&old) {
            self.frontmost.insert(new, pid);
        }
    }

    pub(in crate::runtime::host) fn release(
        &mut self,
        injector: &mut dyn InputInjector,
    ) -> kd_input::Result<()> {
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

    fn track_app(&mut self, app: &PublishedAppView) {
        let instance = (app.owner, app.started_by_request);
        if self.notice_app != Some(instance) {
            self.notice_app = Some(instance);
            self.seen_windows.clear();
            self.foreign_foreground = None;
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
        let log = self
            .notice_logged_at
            .get(&kind)
            .is_none_or(|last| now.duration_since(*last) >= NOTICE_INTERVAL);
        if log {
            self.notice_logged_at.insert(kind, now);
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
        });
    }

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
        cfg!(target_os = "macos")
            && self.session.ready().expect("authenticated").peer_platform != wire::Platform::Macos
    }

    pub(super) fn app_view_key_mapping(&self) -> Option<wire::AppViewKeyMapping> {
        let app = self.published_app_view()?;
        if self.app_view.as_ref()?.display.is_none()
            || app.owner != self.collaboration().peer().id()
        {
            return None;
        }
        Some(wire::AppViewKeyMapping {
            applies: self.app_view_mapping_applies(),
            enabled: app.key_mapping_enabled.get(),
            default: app.key_mapping_default,
        })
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
        let allowed = grants.contains(&Permission::View)
            && grants.contains(&Permission::Input)
            && self.collaboration().peer().can_inject()
            && self.windows_ready()
            && !self.elevation_preparing()
            && !self
                .features
                .as_ref()
                .is_some_and(|features| features.input_suspended());
        if request.action() == Action::ProbeDrag {
            let native_drag = allowed
                && request.pointer.as_ref().is_some_and(|mouse| {
                    let Some((app, id)) = self.window_for_stream(mouse.display_id) else {
                        return false;
                    };
                    let Some((point, _)) = self.app_window_point(mouse) else {
                        return false;
                    };
                    self.app_view_backend
                        .as_ref()
                        .is_some_and(|backend| backend.native_drag(&app.target, id, point))
                });
            return self
                .send_window_result(request.request_id, Status::Success, None, native_drag)
                .await;
        }
        if request.action() == Action::FocusDisplay {
            self.app_view_focus(request.display_id, allowed);
            return self
                .session
                .control_sender()
                .send(message(Payload::AppViewResult(wire::AppViewResult {
                    request_id: request.request_id,
                    status: Status::Success as i32,
                    ..Default::default()
                })))
                .await;
        }
        let published = self.published_app_view();
        let status = if !grants.contains(&Permission::View) {
            Status::ViewDenied
        } else if !grants.contains(&Permission::Input) {
            Status::InputDenied
        } else if let (Some(enabled), Some(active), Some(app)) = (
            request.key_mapping_enabled,
            self.app_view.as_mut(),
            published,
        ) {
            if app.key_mapping_enabled.replace(enabled) != enabled {
                active.key_mapping_override = Some(enabled);
                if self.app_view_input.borrow().focus.app_view {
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
            AppViewEnd::new(Reason::Unspecified).with_status(status),
            None,
            Vec::new(),
            grants,
        )
        .await
    }

    fn app_view_focus(&self, display_id: Option<u64>, allowed: bool) {
        if display_id.is_some_and(|id| self.displays.get(id).is_none())
            && self.owned_window_app().is_some()
        {
            return;
        }
        let display_id = display_id.filter(|&id| self.displays.get(id).is_some());
        let next = Focus {
            display: display_id,
            app_view: display_id.is_some_and(|id| self.displays.is_app_view(id)),
        };
        let mut input = self.app_view_input.borrow_mut();
        input.focus_reported = true;
        let previous = std::mem::replace(&mut input.focus, next);
        if previous == next {
            return;
        }
        input.foreign_foreground = None;
        let app = self.published_app_view();
        if app.is_none() && !previous.app_view {
            return;
        }
        if let Err(error) = input.release(&mut **self.resources.input.borrow_mut()) {
            tracing::warn!(%error, "could not release input on app view focus change");
            return;
        }
        self.observe_window_drag(true);
        // Require a fresh position if the next window sends a click before it sends motion.
        if next.app_view
            && !matches!(&input.pointer, Pointer::App(mouse, _) if Some(mouse.display_id) == display_id)
        {
            input.pointer = Pointer::Unknown;
        }
        tracing::debug!(?display_id, "app view input focus changed");
        if allowed && let Some(app) = app.filter(|app| !app.paused.get()) {
            let backend = self.app_view_backend.as_ref().expect("app view backend");
            remember_foreground(&mut input, backend.as_ref(), previous);
            self.restore_app_view_focus(&mut input, &app, backend.as_ref());
        }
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
        input.track_app(app);
        if let Some(old) = old {
            input.remap_display(old, id);
            return;
        }
        let backend = self.app_view_backend.as_ref().expect("app view backend");
        if input.focus_reported {
            self.restore_app_view_focus(&mut input, app, backend.as_ref());
        } else {
            // Controllers predating focus reports expect the app to be active after opening it.
            self.ensure_app_foreground(&mut input, app, backend.as_ref(), None, true);
        }
    }

    fn restore_app_view_focus(
        &self,
        input: &mut AppViewInput,
        app: &PublishedAppView,
        backend: &dyn AppViewBackend,
    ) {
        if input.focus.app_view {
            if self.focuses_app_view(input.focus, app) {
                self.ensure_app_foreground(input, app, backend, input.focus.display, true);
            }
        } else if let Some(pid) = input.focus.display.and_then(|id| input.frontmost.get(&id)) {
            let foreground = backend.foreground();
            let Ok(windows) = backend.desktop_windows() else {
                return;
            };
            if foreground
                .as_ref()
                .is_some_and(|owner| system_foreground(&owner.name))
                || keyboard_blocker(&windows, foreground.as_ref(), app, backend).is_some()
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
                    || self.window_for_stream(id).is_some()
            })
    }

    fn ensure_app_foreground(
        &self,
        input: &mut AppViewInput,
        app: &PublishedAppView,
        backend: &dyn AppViewBackend,
        display_id: Option<u64>,
        switching_focus: bool,
    ) -> bool {
        let foreground = backend.foreground();
        let Ok(windows) = backend.desktop_windows() else {
            return false;
        };
        app.establish_system_window_baseline(backend);
        if let Some(blocker) = keyboard_blocker(&windows, foreground.as_ref(), app, backend) {
            self.report_system_window(input, app, backend, blocker);
            return false;
        }
        if !switching_focus {
            self.report_foreground(input, app, backend, foreground.as_ref(), &windows);
        }
        if let Some(owner) = &foreground {
            if owner.pid == app.target.pid && !switching_focus {
                return true;
            }
            if system_foreground(&owner.name) {
                return false;
            }
        }
        let window_id = display_id
            .and_then(|id| self.window_for_stream(id))
            .map(|(_, id)| id);
        let activated = window_id.map_or_else(
            || backend.activate_target(&app.target),
            |id| backend.raise_app_window(&app.target, id),
        );
        let current = backend.foreground();
        if activated
            && current
                .as_ref()
                .is_some_and(|owner| owner.pid == app.target.pid)
        {
            input.foreign_foreground = None;
            return true;
        }
        let owner = current
            .or(foreground)
            .unwrap_or_else(|| DesktopApplication {
                pid: 0,
                name: String::new(),
            });
        tracing::warn!(
            pid = app.target.pid,
            foreground_pid = owner.pid,
            ?window_id,
            "could not activate app view application"
        );
        let window = windows.iter().find(|window| window.owner.pid == owner.pid);
        input.notify(
            app,
            NoticeKind::ForegroundChanged,
            &owner,
            self.notice_display(backend, window),
            Instant::now(),
        );
        false
    }

    pub(in crate::runtime::host) fn app_view_motion(
        &self,
        mouse: &wire::MouseMove,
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
            input.pointer = Pointer::App(*mouse, None);
            if can_view && let Some((point, local)) = self.app_view_pointer(mouse) {
                injector.mouse_move_workspace(point.x, point.y)?;
                input.pointer = Pointer::App(*mouse, Some(point));
                if let Some(cursor) = cursor {
                    cursor.injected(mouse.display_id, local, tokio::time::Instant::now());
                }
            }
            self.observe_window_drag(false);
            return Ok(true);
        }
        if self.displays.get(mouse.display_id).is_some() {
            input.pointer = Pointer::Desktop;
        }
        Ok(false)
    }

    pub(in crate::runtime::host) fn inject_window_pointer(
        &self,
        pointer: wire::AppViewPointer,
        injector: &mut dyn InputInjector,
        cursor: Option<&mut CursorFeedback>,
        can_view: bool,
    ) -> Result<()> {
        use wire::app_view_pointer::Action;
        let Some(mouse) = pointer.position else {
            return Ok(());
        };
        if self.window_for_stream(mouse.display_id).is_none() {
            if matches!(pointer.action, Some(Action::Button(event)) if event.state() == wire::KeyState::Up)
            {
                self.app_view_input.borrow_mut().release(injector)?;
                self.observe_window_drag(true);
            }
            return Ok(());
        }
        let payload = match pointer.action {
            Some(Action::Button(event)) => Payload::MouseButton(event),
            Some(Action::Wheel(event)) => Payload::MouseWheel(event),
            None => {
                self.app_view_motion(&mouse, injector, cursor, can_view)?;
                return Ok(());
            }
        };
        self.app_view_input.borrow_mut().pointer = Pointer::App(mouse, None);
        if self.filter_app_view_input(&payload, injector, can_view)? {
            Ok(())
        } else {
            inject(injector, &self.displays, message(payload), cursor)
        }
    }

    pub(in crate::runtime::host) fn filter_app_view_input(
        &self,
        payload: &Payload,
        injector: &mut dyn InputInjector,
        can_view: bool,
    ) -> Result<bool> {
        let mut input = self.app_view_input.borrow_mut();
        let focused_display = input.focus.display;
        match payload {
            Payload::KeyEvent(event) => {
                let Some((key, down)) = Key::parse(event)? else {
                    return Ok(true);
                };
                if !input.focus.app_view {
                    if !input.keys.skip_edge(key, down) {
                        key.inject(injector, down)?;
                    }
                    return Ok(true);
                }
                if can_view
                    && let Some(app) = self
                        .published_app_view()
                        .filter(|app| !app.paused.get() && self.focuses_app_view(input.focus, app))
                    && let Some(backend) = &self.app_view_backend
                    && self.ensure_app_foreground(
                        &mut input,
                        &app,
                        backend.as_ref(),
                        focused_display,
                        false,
                    )
                {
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
            Payload::TextInput(_) if input.focus.app_view => {
                if can_view
                    && let Some(app) = self
                        .published_app_view()
                        .filter(|app| !app.paused.get() && self.focuses_app_view(input.focus, app))
                    && let Some(backend) = &self.app_view_backend
                    && self.ensure_app_foreground(
                        &mut input,
                        &app,
                        backend.as_ref(),
                        focused_display,
                        false,
                    )
                {
                    Ok(false)
                } else {
                    Ok(true)
                }
            }
            Payload::MouseButton(event) => {
                let button = mouse_button(event.button())?;
                let down = down(event.state)?;
                let prior = input.buttons.get(&event.button()).copied();
                if prior == Some(Button::Blocked) {
                    if !down {
                        input.buttons.remove(&event.button());
                    }
                    return Ok(true);
                }
                let hit = self.app_view_hit(&mut input, injector, can_view)?;
                match (hit, prior) {
                    (PointerHit::Desktop, None | Some(Button::Desktop)) => {
                        if down {
                            input.buttons.insert(event.button(), Button::Desktop);
                        } else {
                            input.buttons.remove(&event.button());
                        }
                        Ok(false)
                    }
                    (PointerHit::App(app), None) if down => {
                        let Pointer::App(mouse, _) = input.pointer else {
                            unreachable!("app view hit requires an app view pointer");
                        };
                        let backend = self.app_view_backend.as_ref().expect("app view backend");
                        if backend
                            .foreground()
                            .is_none_or(|owner| owner.pid != app.target.pid)
                        {
                            let activated = self.ensure_app_foreground(
                                &mut input,
                                &app,
                                backend.as_ref(),
                                Some(mouse.display_id),
                                false,
                            );
                            // Raising an application can change its window and cursor position.
                            input.pointer = Pointer::App(mouse, None);
                            if !activated
                                || !matches!(
                                    self.app_view_hit(&mut input, injector, can_view)?,
                                    PointerHit::App(_)
                                )
                            {
                                input.buttons.insert(event.button(), Button::Blocked);
                                return Ok(true);
                            }
                        }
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
                        if let Pointer::App(_, Some(point)) = input.pointer {
                            tracing::debug!(
                                display_id = mouse.display_id,
                                frame_x = mouse.x,
                                frame_y = mouse.y,
                                quartz_x = point.x,
                                quartz_y = point.y,
                                "posting app view button down"
                            );
                        }
                        self.record_window_click(mouse.display_id);
                        if event.button() == wire::MouseButtonKind::Left {
                            self.begin_window_drag(mouse.display_id);
                        }
                        injector.mouse_button(button, true)?;
                        Ok(true)
                    }
                    (PointerHit::App(app), Some(Button::App(pid))) if app.target.pid == pid => {
                        if !down {
                            injector.mouse_button(button, false)?;
                            input.buttons.remove(&event.button());
                            if event.button() == wire::MouseButtonKind::Left {
                                self.schedule_window_drag_end();
                            }
                        }
                        Ok(true)
                    }
                    (_, prior) => {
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
                                self.observe_window_drag(true);
                            }
                        }
                        Ok(true)
                    }
                }
            }
            Payload::MouseWheel(_) => Ok(matches!(
                self.app_view_hit(&mut input, injector, can_view)?,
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
    ) -> Result<PointerHit> {
        let (mouse, positioned) = match &input.pointer {
            Pointer::App(mouse, point) => (mouse, *point),
            Pointer::Unknown if input.focus.app_view => return Ok(PointerHit::Blocked),
            _ => return Ok(PointerHit::Desktop),
        };
        let display_id = mouse.display_id;
        let Some(app) = self.published_app_view().filter(|_| can_view) else {
            return Ok(PointerHit::Blocked);
        };
        let Some((point, _)) = self.app_view_pointer(mouse) else {
            return Ok(PointerHit::Blocked);
        };
        input.track_app(&app);
        let backend = self.app_view_backend.as_ref().expect("app view backend");
        if let Some(owner) = backend.application_at_position(point)
            && owner.pid != app.target.pid
        {
            input.notify(
                &app,
                NoticeKind::InputBlocked,
                &owner,
                Some(display_id),
                Instant::now(),
            );
            return Ok(PointerHit::Blocked);
        }
        if let Some((_, id)) = self.window_for_stream(display_id)
            && !self.window_accepts_hit(&app, id, point)
        {
            return Ok(PointerHit::Blocked);
        }
        if Some(point) != positioned {
            injector.mouse_move_workspace(point.x, point.y)?;
            if let Pointer::App(_, position) = &mut input.pointer {
                *position = Some(point);
            }
        }
        Ok(PointerHit::App(app))
    }

    pub(in crate::runtime::host) async fn poll_app_view_notices(
        &self,
        grants: &[Permission],
    ) -> Result<()> {
        if let Some(app) = self.published_app_view().filter(|app| !app.paused.get())
            && let Some(backend) = &self.app_view_backend
            && grants.contains(&Permission::View)
            && grants.contains(&Permission::Input)
        {
            let mut input = self.app_view_input.borrow_mut();
            let focused = self.focuses_app_view(input.focus, &app);
            if input.notices_enabled
                && (app.owner == self.collaboration().peer().id() || focused)
                && let Ok(windows) = backend.desktop_windows()
            {
                input.track_app(&app);
                app.establish_system_window_baseline(backend.as_ref());
                for window in windows
                    .iter()
                    .filter(|window| window.owner.pid != app.target.pid && system_window(window))
                {
                    self.report_system_window(&mut input, &app, backend.as_ref(), window);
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
        } else {
            self.app_view_input.borrow_mut().foreign_foreground = None;
        }
        self.send_app_view_notices().await
    }

    pub(in crate::runtime::host) async fn send_app_view_notices(&self) -> Result<()> {
        let notices = std::mem::take(&mut self.app_view_input.borrow_mut().notices);
        let sender = self.session.control_sender();
        for notice in notices {
            sender
                .send(message(Payload::AppViewResult(wire::AppViewResult {
                    status: Status::Success as i32,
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
        window: &DesktopWindow,
    ) {
        let key = (window.owner.pid, window.id);
        if app
            .initial_system_windows
            .get()
            .is_some_and(|initial| !initial.contains(&key))
            && input.seen_windows.insert(key)
        {
            tracing::debug!(
                window_id = window.id,
                pid = window.owner.pid,
                "new app view system window"
            );
            input.notify(
                app,
                NoticeKind::SystemWindow,
                &window.owner,
                self.notice_display(backend, Some(window)),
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
        if input.observe_foreground(foreground.map(|owner| owner.pid), now)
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
            .filter(|owner| !system_foreground(&owner.name) && owner.name != NOTIFICATION_CENTER)
    {
        input.frontmost.insert(id, owner.pid);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn input_block_notices_allow_one_per_second_without_throttling_system_windows() {
        use kd_testkit::pattern::PatternCapturer;

        let mut input = AppViewInput::default();
        input.enable_notices(true);
        let app = PublishedAppView {
            owner: 1,
            started_by_request: 2,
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
            seamless: None,
        };
        let start = Instant::now();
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
        let mut input = AppViewInput::default();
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
                input.observe_foreground(pid, start + Duration::from_millis(millis)),
                should_report
            );
        }
    }
}
