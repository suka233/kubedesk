//! Virtual monitors owned by one authenticated console connection.

use std::{
    collections::HashMap,
    sync::{
        Arc,
        atomic::{AtomicU64, Ordering},
    },
};

use kd_core::{
    internal::{
        kd_capture::{DisplayInfo, LogicalPoint, Point},
        kd_session::runtime::validate_cast_screen,
    },
    second_screen::{Backend, Lease, Screen, Side, Status},
};
use serde::{Deserialize, Serialize};
use tokio::sync::watch;

use crate::{
    control_client::Client,
    control_protocol::{Command, Failure, Snapshot},
};

/// A monitor operation confined to the authenticated panel connection.
#[derive(Serialize, Deserialize)]
#[serde(tag = "operation", deny_unknown_fields)]
pub enum Request {
    Probe,
    Create {
        session: String,
        serial: u64,
        mode: Mode,
    },
    Configure {
        session: String,
        serial: u64,
        mode: Mode,
    },
    Release {
        session: String,
        serial: u64,
    },
}

/// Physical mode and placement requested by the second-screen session.
#[derive(Serialize, Deserialize)]
pub struct Mode {
    width: u32,
    height: u32,
    scale: f64,
    side: i32,
    /// Older apps do not send it; they get the 60 Hz mode they always had.
    #[serde(default = "default_refresh_hz")]
    refresh_hz: f64,
}

fn default_refresh_hz() -> f64 {
    60.0
}

impl Mode {
    fn from_screen(screen: Screen, side: Side) -> Self {
        Self {
            width: screen.pixel_width,
            height: screen.pixel_height,
            scale: screen.scale,
            side: side as i32,
            refresh_hz: screen.refresh_hz,
        }
    }

    fn validate(self) -> Result<(Screen, Side), Failure> {
        let screen = Screen {
            pixel_width: self.width,
            pixel_height: self.height,
            scale: self.scale,
            refresh_hz: self.refresh_hz,
            platform: kd_core::internal::kd_proto::v1::Platform::Windows as i32,
            ..Default::default()
        };
        let side = Side::try_from(self.side).map_err(|_| failure(Status::Rejected))?;
        validate_cast_screen(&screen).map_err(|_| failure(Status::Rejected))?;
        Ok((screen, side))
    }
}

#[derive(Serialize, Deserialize)]
struct Geometry {
    id: String,
    name: String,
    width: u32,
    height: u32,
    scale: f64,
    pixels: [i32; 2],
    points: [f64; 2],
}

impl From<DisplayInfo> for Geometry {
    fn from(display: DisplayInfo) -> Self {
        Self {
            id: display.id,
            name: display.name,
            width: display.width,
            height: display.height,
            scale: display.scale_factor,
            pixels: [display.position_pixels.x, display.position_pixels.y],
            points: [display.position_points.x, display.position_points.y],
        }
    }
}

impl From<Geometry> for DisplayInfo {
    fn from(display: Geometry) -> Self {
        let [px, py] = display.pixels;
        let [x, y] = display.points;
        Self {
            id: display.id,
            name: display.name,
            width: display.width,
            height: display.height,
            scale_factor: display.scale,
            position_pixels: Point { x: px, y: py },
            position_points: LogicalPoint { x, y },
            is_primary: false,
            is_virtual: true,
        }
    }
}

pub(crate) fn denied() -> Failure {
    Failure::new(
        "permission_denied",
        "Virtual display leases require the current console user",
    )
}

fn failure(status: Status) -> Failure {
    Failure::new(status.as_str_name(), "Virtual display request was refused")
}

fn status(failure: Failure) -> Status {
    match failure.code.as_str() {
        "permission_denied" => Status::PolicyDenied,
        "offline" | "timeout" | "internal" => Status::DisplayFailed,
        code => Status::from_str_name(code).unwrap_or(Status::Rejected),
    }
}

pub(crate) struct Leases {
    backend: Box<dyn Backend>,
    policy: Box<dyn Fn() -> Status>,
    active: HashMap<String, (u64, Box<dyn Lease>)>,
}

impl Leases {
    pub(crate) fn new(backend: Box<dyn Backend>, policy: impl Fn() -> Status + 'static) -> Self {
        Self {
            backend,
            policy: Box::new(policy),
            active: HashMap::new(),
        }
    }

    pub(crate) async fn revoke_if_disabled(&mut self) {
        if (self.policy)() != Status::Success {
            for (_, (_, lease)) in self.active.drain() {
                lease.release().await;
            }
        }
    }

    pub(crate) async fn call(
        &mut self,
        request: Request,
        current_console: impl Fn() -> bool,
    ) -> Result<serde_json::Value, Failure> {
        if !current_console() {
            return Err(denied());
        }
        let (session, serial, mode, create) = match request {
            Request::Probe => return Ok(serde_json::json!(self.backend.availability() as i32)),
            Request::Release { session, serial } => {
                if let std::collections::hash_map::Entry::Occupied(entry) =
                    self.active.entry(session)
                    && entry.get().0 == serial
                {
                    let (_, lease) = entry.remove();
                    lease.release().await;
                }
                return Ok(serde_json::Value::Null);
            }
            Request::Create {
                session,
                serial,
                mode,
            } => (session, serial, mode, true),
            Request::Configure {
                session,
                serial,
                mode,
            } => (session, serial, mode, false),
        };
        let allowed = (self.policy)();
        if allowed != Status::Success {
            return Err(failure(allowed));
        }
        if session.is_empty() || session.len() > 128 {
            return Err(failure(Status::Rejected));
        }
        let (screen, side) = mode.validate()?;
        let display = if create {
            if self.active.contains_key(&session) || self.active.len() >= 4 {
                return Err(failure(Status::Busy));
            }
            let (lease, display) = self
                .backend
                .create_for(&session, screen, side)
                .await
                .map_err(failure)?;
            self.active.insert(session.clone(), (serial, lease));
            display
        } else {
            self.active
                .get_mut(&session)
                .filter(|(owner, _)| *owner == serial)
                .ok_or_else(|| failure(Status::Rejected))?
                .1
                .configure(screen, side)
                .await
                .map_err(failure)?
        };
        if !current_console() || (self.policy)() != Status::Success {
            if let Some((_, lease)) = self.active.remove(&session) {
                lease.release().await;
            }
            return Err(denied());
        }
        serde_json::to_value(Geometry::from(display)).map_err(|_| failure(Status::Rejected))
    }
}

impl Drop for Leases {
    fn drop(&mut self) {
        let active = std::mem::take(&mut self.active);
        if !active.is_empty() {
            tokio::task::spawn_local(async move {
                for (_, (_, lease)) in active {
                    lease.release().await;
                }
            });
        }
    }
}

struct ServiceBackend {
    client: Client,
    states: watch::Receiver<Snapshot>,
    driver: Status,
}

static NEXT_LEASE: AtomicU64 = AtomicU64::new(1);

/// Probes the driver through the service before offering an interactive display backend.
pub async fn backend(
    client: Client,
    states: watch::Receiver<Snapshot>,
) -> Arc<dyn Backend + Send + Sync> {
    let driver = client
        .call(Command::DisplayLease(Request::Probe))
        .await
        .map_or_else(status, |value| {
            value
                .as_i64()
                .and_then(|value| i32::try_from(value).ok())
                .and_then(|value| Status::try_from(value).ok())
                .unwrap_or(Status::Unsupported)
        });
    Arc::new(ServiceBackend {
        client,
        states,
        driver,
    })
}

#[async_trait::async_trait(?Send)]
impl Backend for ServiceBackend {
    fn availability(&self) -> Status {
        if self.states.has_changed().is_err() {
            return Status::Rejected;
        }
        let policy = Status::try_from(self.states.borrow().second_screen_policy)
            .unwrap_or(Status::PolicyDenied);
        if policy != Status::Success {
            policy
        } else {
            self.driver
        }
    }

    async fn create(&self, _: Screen, _: Side) -> Result<(Box<dyn Lease>, DisplayInfo), Status> {
        Err(Status::Rejected)
    }

    async fn create_for(
        &self,
        session: &str,
        screen: Screen,
        side: Side,
    ) -> Result<(Box<dyn Lease>, DisplayInfo), Status> {
        let lease = ServiceLease {
            client: self.client.clone(),
            session: Some(session.into()),
            serial: NEXT_LEASE.fetch_add(1, Ordering::Relaxed),
        };
        let geometry = lease
            .display(Request::Create {
                session: session.into(),
                serial: lease.serial,
                mode: Mode::from_screen(screen, side),
            })
            .await?;
        Ok((Box::new(lease), geometry))
    }
}

struct ServiceLease {
    client: Client,
    session: Option<String>,
    serial: u64,
}

impl ServiceLease {
    async fn display(&self, request: Request) -> Result<DisplayInfo, Status> {
        let reply = self
            .client
            .call(Command::DisplayLease(request))
            .await
            .map_err(status)?;
        serde_json::from_value::<Geometry>(reply)
            .map(Into::into)
            .map_err(|_| Status::DisplayFailed)
    }
}

impl Drop for ServiceLease {
    fn drop(&mut self) {
        if let Some(session) = self.session.take() {
            let client = self.client.clone();
            let serial = self.serial;
            tokio::task::spawn_local(async move {
                let _ = client
                    .call(Command::DisplayLease(Request::Release { session, serial }))
                    .await;
            });
        }
    }
}

#[async_trait::async_trait(?Send)]
impl Lease for ServiceLease {
    async fn configure(&mut self, screen: Screen, side: Side) -> Result<DisplayInfo, Status> {
        self.display(Request::Configure {
            session: self.session.clone().ok_or(Status::Rejected)?,
            serial: self.serial,
            mode: Mode::from_screen(screen, side),
        })
        .await
    }

    async fn release(mut self: Box<Self>) {
        if let Some(session) = self.session.take() {
            let _ = self
                .client
                .call(Command::DisplayLease(Request::Release {
                    session,
                    serial: self.serial,
                }))
                .await;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn lease_mode_carries_the_refresh_rate_and_old_requests_get_60_hz() {
        let old: Mode = serde_json::from_value(serde_json::json!({
            "width": 1920, "height": 1080, "scale": 1.0, "side": Side::Right as i32,
        }))
        .unwrap();
        assert_eq!(old.validate().unwrap().0.refresh_hz, 60.0);

        let screen = Screen {
            pixel_width: 2732,
            pixel_height: 2048,
            scale: 2.0,
            refresh_hz: 120.0,
            ..Default::default()
        };
        let sent = serde_json::to_value(Mode::from_screen(screen, Side::Right)).unwrap();
        let mode: Mode = serde_json::from_value(sent).unwrap();
        assert_eq!(mode.validate().unwrap().0.refresh_hz, 120.0);
    }
    use std::{cell::Cell, rc::Rc, time::Duration};

    #[derive(Clone, Default)]
    struct Fake {
        active: Rc<Cell<u32>>,
        fail_create: Rc<Cell<bool>>,
    }

    fn display(screen: Screen, side: Side) -> DisplayInfo {
        let x = if side == Side::Left {
            -(screen.pixel_width as i32)
        } else {
            1920
        };
        DisplayInfo {
            id: "extension".into(),
            name: "Extended display".into(),
            width: screen.pixel_width,
            height: screen.pixel_height,
            scale_factor: screen.scale,
            position_pixels: Point { x, y: 0 },
            position_points: LogicalPoint {
                x: f64::from(x) / screen.scale,
                y: 0.0,
            },
            is_primary: false,
            is_virtual: true,
        }
    }

    #[async_trait::async_trait(?Send)]
    impl Backend for Fake {
        fn availability(&self) -> Status {
            Status::Success
        }

        async fn create(
            &self,
            screen: Screen,
            side: Side,
        ) -> Result<(Box<dyn Lease>, DisplayInfo), Status> {
            if self.fail_create.get() {
                return Err(Status::DisplayFailed);
            }
            self.active.set(self.active.get() + 1);
            Ok((Box::new(FakeLease(self.clone())), display(screen, side)))
        }
    }

    struct FakeLease(Fake);

    impl Drop for FakeLease {
        fn drop(&mut self) {
            self.0.active.set(self.0.active.get() - 1);
        }
    }

    #[async_trait::async_trait(?Send)]
    impl Lease for FakeLease {
        async fn configure(&mut self, screen: Screen, side: Side) -> Result<DisplayInfo, Status> {
            Ok(display(screen, side))
        }

        async fn release(self: Box<Self>) {}
    }

    #[tokio::test]
    async fn console_application_can_create_reconfigure_and_release_a_service_owned_display() {
        tokio::time::timeout(
            Duration::from_secs(8),
            tokio::task::LocalSet::new().run_until(async {
                let directory = tempfile::tempdir().unwrap();
                let node = kd_core::Node::new(kd_core::NodeConfig {
                    data_dir: Some(directory.path().into()),
                    server: Some(String::new()),
                    ..Default::default()
                })
                .unwrap();
                let host = Rc::new(
                    node.host(kd_core::HostConfig {
                        pattern: true,
                        security_overrides: kd_core::HostSecurityOverrides {
                            allow_remote_virtual_displays: Some(true),
                            ..Default::default()
                        },
                        ..Default::default()
                    })
                    .await
                    .unwrap(),
                );
                let panel = crate::control::Panel::start(
                    &node,
                    host,
                    false,
                    false,
                    Rc::new(crate::control::Deny),
                )
                .unwrap();
                let fake = Fake::default();
                panel.test_display_backend(Box::new(fake.clone()));
                let (pipe, app) = tokio::io::duplex(16_384);
                let observer =
                    tokio::task::spawn_local(panel.clone().serve_panel(pipe, None, None, || true));
                let (app, _) = Client::from_stream(app).await.unwrap();
                let denied = app
                    .call(Command::DisplayLease(Request::Probe))
                    .await
                    .unwrap_err();
                assert_eq!(denied.code, "permission_denied");
                drop(app);
                observer.await.unwrap().unwrap();

                let current = Rc::new(Cell::new(true));
                let (pipe, app) = tokio::io::duplex(16_384);
                let console =
                    tokio::task::spawn_local(panel.serve_panel(pipe, Some(1), Some(1), {
                        let current = current.clone();
                        move || current.get()
                    }));
                let (app, states) = Client::from_stream(app).await.unwrap();
                assert!(states.borrow().display_lease_supported);
                let display_backend = backend(app, states).await;
                assert_eq!(display_backend.availability(), Status::Success);
                let screen = Screen {
                    pixel_width: 800,
                    pixel_height: 600,
                    scale: 2.0,
                    ..Default::default()
                };
                fake.fail_create.set(true);
                assert!(matches!(
                    display_backend
                        .create_for("failed", screen, Side::Left)
                        .await,
                    Err(Status::DisplayFailed)
                ));
                assert_eq!(fake.active.get(), 0);
                fake.fail_create.set(false);
                let (mut lease, initial) = display_backend
                    .create_for("session-one", screen, Side::Left)
                    .await
                    .unwrap();
                assert_eq!(
                    (initial.width, initial.height, initial.position_pixels.x),
                    (800, 600, -800)
                );
                let rotated = Screen {
                    pixel_width: 600,
                    pixel_height: 800,
                    ..screen
                };
                let rotated = lease.configure(rotated, Side::Right).await.unwrap();
                assert_eq!(
                    (rotated.width, rotated.height, rotated.position_pixels.x),
                    (600, 800, 1920)
                );
                assert_eq!(fake.active.get(), 1);
                lease.release().await;
                assert_eq!(fake.active.get(), 0);

                let (_lease, _) = display_backend
                    .create_for("session-two", screen, Side::Left)
                    .await
                    .unwrap();
                current.set(false);
                console.await.unwrap().unwrap();
                tokio::task::yield_now().await;
                assert_eq!(fake.active.get(), 0);
            }),
        )
        .await
        .unwrap();
    }
}
