use super::*;
use kd_core::second_screen::{self as core, IncomingCompanion, Phase, Role, Session, Side, Status};
#[cfg(windows)]
use kd_sdk::unstable_internal::windows_virtual_display::{
    Action as DriverAction, BUSY, CERTIFICATE_DENIED, EntryPoint, Installation, NOT_ADMIN,
    UNAVAILABLE,
};
use serde::Deserialize;
use serde_json::{Value, json};

#[derive(Deserialize)]
#[serde(tag = "action", rename_all = "snake_case", deny_unknown_fields)]
pub(crate) enum Request {
    Support,
    DriverState,
    InstallDriver,
    RemoveDriver,
    Start {
        id: String,
        target: cast::Target,
        side: Option<String>,
        code: Option<String>,
    },
    Become {
        id: String,
        peer: String,
        password: Option<String>,
        remember_password: bool,
        accept_new_key: bool,
        connect_code: String,
        path: String,
        side: Option<String>,
        screen: Option<cast::Screen>,
    },
    Stop {
        id: String,
    },
    Side {
        id: String,
        side: String,
    },
    Screen {
        id: String,
        screen: Option<cast::Screen>,
        center: Option<[f64; 2]>,
    },
    Companion {
        id: String,
        enabled: bool,
        side: Option<String>,
    },
    CompanionState {
        id: String,
    },
    PreferredSide {
        fingerprint: String,
    },
    Pin {
        id: String,
        title: String,
    },
    Unpin {
        id: String,
    },
}

#[derive(Default)]
pub(super) struct Bridge {
    incoming: Option<mpsc::UnboundedReceiver<IncomingCompanion>>,
    changes: Option<watch::Receiver<Vec<Session>>>,
    watched: BTreeSet<String>,
    attempts: Rc<RefCell<HashMap<String, watch::Sender<bool>>>>,
    #[cfg(windows)]
    driver_busy: Rc<Cell<bool>>,
    #[cfg(target_os = "macos")]
    windows: HashMap<String, kd_core::internal::kd_capture::AnnotationWindow>,
}

pub(super) enum Update {
    Sessions,
    Companion(Box<IncomingCompanion>),
}

impl Bridge {
    pub(super) fn bind(&mut self, node: &kd_core::Node) {
        self.incoming = Some(node.second_screen_companions());
        self.changes = Some(node.second_screen_sessions());
        self.watched.clear();
    }

    pub(super) async fn reset(&mut self) {
        for stop in self.attempts.borrow().values() {
            stop.send_replace(true);
        }
        let active = self
            .changes
            .as_ref()
            .map(|sessions| sessions.borrow().clone())
            .unwrap_or_default();
        for session in active {
            session.stop().await;
        }
        self.changes = None;
        self.incoming = None;
        self.watched.clear();
    }

    pub(super) async fn next(&mut self) -> Update {
        tokio::select! {
            changed = async {
                match &mut self.changes {
                    Some(changes) => changes.changed().await.is_ok(),
                    None => std::future::pending().await,
                }
            } => {
                if !changed { self.changes = None; }
                Update::Sessions
            }
            incoming = async {
                match &mut self.incoming {
                    Some(incoming) => incoming.recv().await,
                    None => std::future::pending().await,
                }
            } => match incoming {
                Some(incoming) => Update::Companion(Box::new(incoming)),
                None => { self.incoming = None; Update::Sessions }
            }
        }
    }

    pub(super) fn publish(&mut self) {
        let Some(changes) = &self.changes else {
            return;
        };
        let sessions = changes.borrow();
        self.watched
            .retain(|id| sessions.iter().any(|session| session.id == *id));
        for session in sessions.iter() {
            if self.watched.insert(session.id.clone()) {
                tokio::task::spawn_local(publish_session(session.clone()));
            }
        }
    }

    fn session(&self, id: &str) -> Option<Session> {
        self.changes
            .as_ref()?
            .borrow()
            .iter()
            .find(|session| session.id == id)
            .cloned()
    }

    pub(super) fn has_attempts(&self) -> bool {
        !self.attempts.borrow().is_empty()
    }
}

async fn publish_session(mut session: Session) {
    let mut modes = session.configuration();
    let mut modes_open = true;
    loop {
        emit(NativeEvent {
            kind: "second_screen_session".into(),
            session_id: session.id.clone(),
            text: session_json(&session).to_string(),
            ..Default::default()
        });
        if session.phase() == Phase::Ended {
            return;
        }
        tokio::select! {
            changed = session.changed() => { if !changed { break; } }
            changed = modes.changed(), if modes_open => modes_open = changed.is_ok(),
        }
    }
}

pub(super) fn session_json(session: &Session) -> Value {
    json!(session.summary())
}

pub(super) fn publish_companion(desk: KubeDesk, id: String) {
    let Some(companion) = desk.core_node().second_screen_companion(&id) else {
        return;
    };
    tokio::task::spawn_local(async move {
        let mut changes = companion.changes();
        let mut previous = None;
        loop {
            let enabled = *changes.borrow_and_update();
            let available = companion.available();
            if previous.replace((available, enabled)) != Some((available, enabled)) {
                let support = desk.core_node().second_screen_host_support();
                tracing::info!(
                    available,
                    enabled,
                    ?support,
                    "second-screen companion state"
                );
                emit(NativeEvent {
                    kind: "second_screen_companion".into(),
                    session_id: id.clone(),
                    text: json!({ "available": available, "enabled": enabled }).to_string(),
                    ..Default::default()
                });
            }
            tokio::select! {
                _ = changes.changed() => {}
                _ = tokio::time::sleep(Duration::from_secs(2)) => {
                    if desk.core_node().second_screen_companion(&id).is_none() { break; }
                }
            }
        }
    });
}

impl Root {
    #[cfg(windows)]
    fn virtual_display_driver_state(&self) -> &'static str {
        if self.second_screen.driver_busy.get() {
            "busy"
        } else if Installation::current(EntryPoint::Desktop).is_none() {
            "unavailable"
        } else if kd_core::internal::kd_capture::windows::virtual_display::adapter_installed() {
            "installed"
        } else {
            "notInstalled"
        }
    }

    #[cfg(windows)]
    fn manage_virtual_display_driver(&self, install: bool, reply: Reply<String>) {
        let Some(package) = Installation::current(EntryPoint::Desktop) else {
            let _ = reply.send(Err(driver_unavailable()));
            return;
        };
        let busy = self.second_screen.driver_busy.clone();
        if busy.replace(true) {
            let _ = reply.send(Err(driver_busy()));
            return;
        }
        let action = if install {
            DriverAction::Install
        } else {
            DriverAction::Remove
        };
        let log = package.log();
        tokio::task::spawn_local(async move {
            let result = tokio::task::spawn_blocking(move || package.run_elevated(action)).await;
            busy.set(false);
            let failure = |detail: &str| {
                BridgeError::new(
                    if install {
                        "virtualDisplayInstallFailed"
                    } else {
                        "virtualDisplayRemoveFailed"
                    },
                    format!("{detail}. Log: {}", log.display()),
                )
            };
            let outcome = match result {
                Ok(Ok(0)) => Ok("null".into()),
                Ok(Ok(UNAVAILABLE)) => Err(driver_unavailable()),
                Ok(Ok(BUSY)) => Err(driver_busy()),
                Ok(Ok(CERTIFICATE_DENIED)) => Err(BridgeError::new(
                    "virtualDisplayCertificateDenied",
                    format!(
                        "Windows refused to trust the local virtual display certificate. Log: {}",
                        log.display()
                    ),
                )),
                Ok(Ok(NOT_ADMIN)) => Err(failure(
                    "Virtual display setup requires administrator privileges",
                )),
                Ok(Ok(code)) => Err(failure(&format!("Virtual display setup returned {code}"))),
                Ok(Err(error)) if error.raw_os_error() == Some(1223) => Err(BridgeError::new(
                    "cancelled",
                    "Windows elevation was cancelled",
                )),
                Ok(Err(error)) => Err(failure(&error.to_string())),
                Err(error) => Err(failure(&error.to_string())),
            };
            let _ = reply.send(outcome);
        });
    }

    pub(super) async fn second_screen_call(&mut self, request: Request, reply: Reply<String>) {
        match request {
            Request::DriverState => {
                #[cfg(windows)]
                let state = self.virtual_display_driver_state();
                #[cfg(not(windows))]
                let state = "unavailable";
                let _ = reply.send(Ok(json!(state).to_string()));
                return;
            }
            Request::InstallDriver | Request::RemoveDriver => {
                #[cfg(windows)]
                self.manage_virtual_display_driver(
                    matches!(request, Request::InstallDriver),
                    reply,
                );
                #[cfg(not(windows))]
                let _ = reply.send(Err(driver_unavailable()));
                return;
            }
            _ => {}
        }
        let Some(desk) = self.desk.clone() else {
            let _ = reply.send(Err(error(Status::Unsupported)));
            return;
        };
        let node = desk.core_node();
        let result: Result<Value, BridgeError> = match request {
            Request::Support if self.remote_service_session() => {
                Ok(json!({ "supported": false, "reason": "remoteSession" }))
            }
            Request::Support => {
                #[cfg(windows)]
                if let Some(service) = self
                    .service
                    .as_ref()
                    .filter(|service| service.states.borrow().display_lease_supported)
                {
                    let backend = kd_agent::display_lease::backend(
                        service.client.clone(),
                        service.states.clone(),
                    )
                    .await;
                    node.set_second_screen_service_backend(Some(backend));
                }
                Ok(support_value(node.second_screen_host_support()))
            }
            Request::DriverState | Request::InstallDriver | Request::RemoveDriver => unreachable!(),
            Request::PreferredSide { fingerprint } => Ok(json!(side_name(
                node.second_screen_preference(&fingerprint).0
            ))),
            Request::Start {
                id,
                target,
                side,
                code,
            } => {
                if self.remote_service_session() {
                    let _ = reply.send(Err(remote_near_error()));
                    return;
                }
                let sessions = self.second_screen.attempts.clone();
                let (stop, mut stopped) = watch::channel(false);
                if sessions.borrow().contains_key(&id) {
                    let _ = reply.send(Err(error(Status::Busy)));
                    return;
                }
                sessions.borrow_mut().insert(id.clone(), stop);
                tokio::task::spawn_local(async move {
                    let result = async {
                        let side = side.as_deref().map(parse_side).transpose()?;
                        let sender = kd_core::cast::Sender::new(desk.core_node()).map_err(start_cause)?;
                        let code = code.map(zeroize::Zeroizing::new);
                        let route = target.route(code.is_some());
                        let session = tokio::select! {
                            biased;
                            _ = stopped.wait_for(|stop| *stop) => return Err(cancelled()),
                            result = sender.start_second_screen(route, side, code.as_deref().map(String::as_str), |sas| {
                                publish_waiting(&id, sas);
                            }) => result.map_err(start_cause)?,
                        };
                        Ok(session_json(&session).to_string())
                    }.await;
                    sessions.borrow_mut().remove(&id);
                    let _ = reply.send(result);
                });
                return;
            }
            Request::Become {
                id,
                peer,
                password,
                remember_password,
                accept_new_key,
                connect_code,
                path,
                side,
                screen,
            } => {
                let attempts = self.second_screen.attempts.clone();
                let (stop, mut stopped) = watch::channel(false);
                if attempts.borrow().contains_key(&id) {
                    let _ = reply.send(Err(error(Status::Busy)));
                    return;
                }
                attempts.borrow_mut().insert(id.clone(), stop);
                let sessions = self.sessions.clone();
                tokio::task::spawn_local(async move {
                    let result = async {
                        let side = side.as_deref().map(parse_side).transpose()?;
                        let screen = resolve_screen(screen, None).await?;
                        let path = match path.as_str() {
                            "direct" => kd_core::ConnectionPath::DirectOnly,
                            "relay" => kd_core::ConnectionPath::RelayOnly,
                            "auto" => kd_core::ConnectionPath::Auto,
                            _ => return Err(error(Status::Unsupported)),
                        };
                        let config = kd_core::ConnectConfig {
                            password, accept_new_key, connect_code, path,
                            delegate: Some(Rc::new(Stages(id.clone()))),
                            ..Default::default()
                        };
                        let remote = tokio::select! {
                            biased;
                            _ = stopped.wait_for(|stop| *stop) => return Err(cancelled()),
                            result = desk.core_node().connect_second_screen(&peer, config, remember_password, screen, side) =>
                                result.map_err(connect_cause)?,
                        };
                        let screen = remote.second_screen().ok_or_else(|| error(Status::Rejected))?;
                        cast::register_receiver(remote, sessions, "Extended display").await?;
                        if *stopped.borrow() {
                            screen.stop().await;
                            return Err(cancelled());
                        }
                        Ok(session_json(&screen).to_string())
                    }.await;
                    attempts.borrow_mut().remove(&id);
                    let _ = reply.send(result);
                });
                return;
            }
            Request::Stop { id } => {
                if let Some(attempt) = self.second_screen.attempts.borrow().get(&id) {
                    attempt.send_replace(true);
                }
                if let Some(session) = self.second_screen.session(&id) {
                    tokio::task::spawn_local(async move {
                        session.stop().await;
                        let _ = reply.send(Ok("null".into()));
                    });
                    return;
                }
                if let Some(service) = &self.service
                    && service.has_second_screen(&id)
                {
                    service
                        .call(kd_agent::control_protocol::Command::NearSecondScreen {
                            session: id,
                            side: None,
                        })
                        .await
                } else {
                    Ok(Value::Null)
                }
            }
            Request::Side { id, side } => {
                match (self.second_screen.session(&id), parse_side(&side)) {
                    (Some(session), Ok(side)) => {
                        tokio::task::spawn_local(async move {
                            let result = session
                                .set_side(side)
                                .await
                                .map_err(cause)
                                .map(|()| session_json(&session).to_string());
                            let _ = reply.send(result);
                        });
                        return;
                    }
                    (_, Err(error)) => Err(error),
                    (None, Ok(side)) => match &self.service {
                        Some(service) if service.has_second_screen(&id) => {
                            service
                                .call(kd_agent::control_protocol::Command::NearSecondScreen {
                                    session: id,
                                    side: Some(side as i32),
                                })
                                .await
                        }
                        _ => Err(error(Status::Rejected)),
                    },
                }
            }
            Request::Screen { id, screen, center } => {
                if let Some(session) = self
                    .second_screen
                    .session(&id)
                    .filter(|session| session.role == Role::Display)
                {
                    tokio::task::spawn_local(async move {
                        let result = async {
                            let screen = if let Some(display) = session.physical_display {
                                physical_screen(display)?
                            } else {
                                resolve_screen(screen, center).await?
                            };
                            session.update_screen(screen).map_err(cause)
                        }
                        .await;
                        let _ = reply.send(result.map(|()| "null".into()));
                    });
                    return;
                }
                Err(error(Status::Rejected))
            }
            Request::Companion { id, enabled, side } => match node.second_screen_companion(&id) {
                Some(companion) => {
                    tokio::task::spawn_local(async move {
                        let result = async {
                            companion.set(enabled, side.as_deref().map(parse_side).transpose()?).await.map_err(cause)?;
                            Ok(json!({ "available": companion.available(), "enabled": *companion.changes().borrow() }).to_string())
                        }.await;
                        let _ = reply.send(result);
                    });
                    return;
                }
                None => Err(error(Status::Unsupported)),
            },
            Request::CompanionState { id } => {
                let companion = node.second_screen_companion(&id);
                Ok(json!({
                    "available": companion.as_ref().is_some_and(core::Companion::available),
                    "enabled": companion.is_some_and(|companion| *companion.changes().borrow()),
                }))
            }
            Request::Pin { id, title } => {
                let result = self.second_screen.pin(id.clone(), title.clone()).await;
                #[cfg(target_os = "macos")]
                let result = match (result, &self.service) {
                    (Ok(()), Some(service)) if service.near.is_some() => {
                        let result = service
                            .call(kd_agent::control_protocol::Command::NearPlaybackWindow {
                                session: id.clone(),
                                title: Some(title),
                            })
                            .await
                            .map(|_| ());
                        if result.is_err() {
                            self.second_screen.windows.remove(&id);
                        }
                        result
                    }
                    (result, _) => result,
                };
                result.map(|()| Value::Null)
            }
            Request::Unpin { id } => {
                #[cfg(target_os = "macos")]
                if self.second_screen.windows.remove(&id).is_some()
                    && let Some(service) = &self.service
                    && service.near.is_some()
                {
                    let _ = service
                        .call(kd_agent::control_protocol::Command::NearPlaybackWindow {
                            session: id.clone(),
                            title: None,
                        })
                        .await;
                }
                let _ = id;
                Ok(Value::Null)
            }
        };
        let _ = reply.send(result.map(|value| value.to_string()));
    }
}

fn driver_unavailable() -> BridgeError {
    BridgeError::new(
        "virtualDisplayUnavailable",
        "The installed virtual display driver package is unavailable",
    )
}

#[cfg(windows)]
fn driver_busy() -> BridgeError {
    BridgeError::new("busy", "A virtual display driver operation is in progress")
}

impl Bridge {
    async fn pin(&mut self, id: String, title: String) -> Result<(), BridgeError> {
        #[cfg(target_os = "macos")]
        {
            if self.windows.contains_key(&id) {
                return Ok(());
            }
            let display = self
                .session(&id)
                .and_then(|session| session.physical_display)
                .ok_or_else(|| error(Status::Rejected))?;
            let window = kd_core::internal::kd_capture::pin_second_screen_window(title, display)
                .await
                .map_err(|cause| BridgeError::new("secondScreenRejected", cause.to_string()))?;
            self.windows.insert(id, window);
            Ok(())
        }
        #[cfg(not(target_os = "macos"))]
        {
            let _ = (id, title);
            Err(error(Status::Unsupported))
        }
    }
}

fn physical_screen(_display: u32) -> Result<core::Screen, BridgeError> {
    #[cfg(target_os = "macos")]
    {
        let display = kd_core::internal::kd_capture::macos_physical_display_by_id(_display)
            .map_err(|_| error(Status::Unsupported))?;
        let refresh_hz = kd_core::internal::kd_capture::macos_display_refresh_hz(_display);
        Ok(display_screen(&display, refresh_hz))
    }
    #[cfg(not(target_os = "macos"))]
    Err(error(Status::Unsupported))
}

pub(super) async fn resolve_screen(
    provided: Option<cast::Screen>,
    center: Option<[f64; 2]>,
) -> Result<core::Screen, BridgeError> {
    let desktop = cfg!(any(
        target_os = "macos",
        target_os = "windows",
        target_os = "linux"
    ));
    if desktop && (center.is_some() || provided.is_none()) {
        use kd_core::internal::kd_capture::{self as capture, DisplayInfo};
        let inventory = tokio::task::spawn_blocking(|| capture::default_capturer()?.displays())
            .await
            .ok()
            .and_then(Result::ok)
            .unwrap_or_default();
        let contains = |display: &&DisplayInfo| {
            center.is_some_and(|[x, y]| {
                if cfg!(windows) {
                    display.contains_pixel(capture::Point {
                        x: x as i32,
                        y: y as i32,
                    })
                } else {
                    let left = display.position_points.x;
                    let top = display.position_points.y;
                    (left..left + f64::from(display.width) / display.scale_factor).contains(&x)
                        && (top..top + f64::from(display.height) / display.scale_factor)
                            .contains(&y)
                }
            })
        };
        if let Some(display) = inventory
            .iter()
            .filter(|display| !display.is_virtual)
            .find(contains)
            .or_else(|| {
                inventory
                    .iter()
                    .find(|display| display.is_primary && !display.is_virtual)
            })
            .or_else(|| inventory.iter().find(|display| !display.is_virtual))
        {
            let refresh_hz = provided.as_ref().map_or(0.0, |screen| screen.refresh_hz);
            let screen = display_screen(display, refresh_hz);
            kd_core::internal::kd_session::runtime::validate_cast_screen(&screen)
                .map_err(|_| error(Status::Unsupported))?;
            return Ok(screen);
        }
    }
    let provided = provided.ok_or_else(|| error(Status::Unsupported))?;
    let screen = core::Screen {
        pixel_width: provided.pixel_width,
        pixel_height: provided.pixel_height,
        scale: provided.scale,
        refresh_hz: provided.refresh_hz,
        touch: provided.touch,
        platform: cast::local_platform() as i32,
    };
    kd_core::internal::kd_session::runtime::validate_cast_screen(&screen)
        .map_err(|_| error(Status::Unsupported))?;
    Ok(screen)
}

fn display_screen(
    display: &kd_core::internal::kd_capture::DisplayInfo,
    refresh_hz: f64,
) -> core::Screen {
    core::Screen {
        pixel_width: display.width,
        pixel_height: display.height,
        scale: display.scale_factor,
        refresh_hz,
        platform: cast::local_platform() as i32,
        touch: false,
    }
}

fn publish_waiting(id: &str, sas: &str) {
    emit(NativeEvent {
        kind: "waitingApproval".into(),
        operation_id: id.into(),
        text: sas.into(),
        ..Default::default()
    });
}

fn side_name(side: Side) -> &'static str {
    match side {
        Side::Left => "left",
        Side::Right => "right",
        Side::Top => "top",
        Side::Bottom => "bottom",
    }
}

fn parse_side(side: &str) -> Result<Side, BridgeError> {
    match side {
        "left" => Ok(Side::Left),
        "right" => Ok(Side::Right),
        "top" => Ok(Side::Top),
        "bottom" => Ok(Side::Bottom),
        _ => Err(BridgeError::new("invalid_argument", "Unknown display side")),
    }
}

fn support_value(status: Status) -> Value {
    let reason = match status {
        Status::Success => None,
        Status::NoDriver => Some("noDriver"),
        Status::OsTooOld => Some("osTooOld"),
        Status::DisabledInSettings => Some("disabledInSettings"),
        Status::PolicyDenied => Some("policyDenied"),
        _ => Some("unsupportedPlatform"),
    };
    json!({ "supported": reason.is_none(), "reason": reason })
}

fn cancelled() -> BridgeError {
    BridgeError::new("cancelled", "Second screen cancelled")
}

fn cause(cause: kd_core::Error) -> BridgeError {
    error(core::status(&cause))
}

fn start_cause(cause: kd_core::Error) -> BridgeError {
    use kd_core::{Error, FeatureError, cast::Status as CastStatus};
    match cause {
        Error::Session(FeatureError::SecondScreen(status)) => error(status),
        Error::Session(FeatureError::Cast(
            CastStatus::Rejected
            | CastStatus::Busy
            | CastStatus::Unsupported
            | CastStatus::PolicyDenied
            | CastStatus::AppClosed,
        )) => error(core::status(&cause)),
        cause => cast::start_cause(cause),
    }
}

fn connect_cause(cause: kd_core::Error) -> BridgeError {
    if matches!(
        cause,
        kd_core::Error::Session(kd_core::FeatureError::SecondScreen(_))
    ) {
        return error(core::status(&cause));
    }
    match kd_sdk::Error::from(cause) {
        kd_sdk::Error::Rejected => error(Status::Rejected),
        kd_sdk::Error::PermissionDenied => error(Status::PolicyDenied),
        kd_sdk::Error::Closed => BridgeError::new("network", "The network connection was lost"),
        cause => BridgeError::from(cause),
    }
}

fn error(status: Status) -> BridgeError {
    let (code, description) = match status {
        Status::AppClosed => ("nearAppClosed", "KubeDesk is not open on the other device"),
        Status::NoDriver => (
            "secondScreenNoDriver",
            "The virtual display driver is unavailable",
        ),
        Status::DisabledInSettings => (
            "secondScreenDisabled",
            "Virtual displays are disabled in settings",
        ),
        Status::PolicyDenied => (
            "secondScreenPolicyDenied",
            "The current policy blocks second screens",
        ),
        Status::Busy => ("secondScreenBusy", "All virtual display slots are in use"),
        Status::DisplayFailed => (
            "secondScreenDisplayFailed",
            "The host could not add or configure the virtual display",
        ),
        Status::Unsupported | Status::OsTooOld => (
            "secondScreenUnsupported",
            "Second screens are unsupported on this host",
        ),
        _ => (
            "secondScreenRejected",
            "The second-screen request was declined",
        ),
    };
    BridgeError::new(code, description)
}

#[cfg(test)]
#[test]
fn second_screen_start_distinguishes_disabled_receiving_from_busy() {
    use kd_core::{FeatureError, cast::Status as CastStatus};

    assert_eq!(
        start_cause(FeatureError::Cast(CastStatus::ReceiveDisabled).into()).code,
        "castReceiveDisabled"
    );
    assert_eq!(
        start_cause(FeatureError::Cast(CastStatus::Busy).into()).code,
        "secondScreenBusy"
    );
}

#[cfg(test)]
#[test]
fn second_screen_start_reports_virtual_display_failure_for_both_roles() {
    let failure = || kd_core::FeatureError::SecondScreen(Status::DisplayFailed).into();
    assert_eq!(start_cause(failure()).code, "secondScreenDisplayFailed");
    assert_eq!(connect_cause(failure()).code, "secondScreenDisplayFailed");
}
