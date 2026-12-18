use super::*;
use crate::{Approval, ConnectConfig, HostConfig, NodeConfig, ResourceFactory};
use kd_capture::{
    CaptureOptions, Capturer, CursorState, FrameReceiver, LogicalPoint, Point, cursor_channel,
};
use kd_proto::v1::Platform;
use kd_session::runtime::PathPreference;
use kd_testkit::pattern::PatternCapturer;
use std::cell::RefCell;
use tokio::task::LocalSet;

#[derive(Default)]
struct Desktop {
    current: Option<DisplayInfo>,
    creates: usize,
    changes: Vec<(Screen, Side)>,
    capture_rates: Vec<u32>,
    releases: usize,
}

#[derive(Clone)]
struct Fake(Rc<RefCell<Desktop>>);

impl Fake {
    fn new() -> Self {
        Self(Rc::default())
    }

    fn resources(&self) -> ResourceFactory {
        let desktop = self.clone();
        Rc::new(move || {
            let mut resources = crate::pattern_resources()?;
            resources.capturer = Box::new(FakeCapture {
                desktop: desktop.clone(),
                capture: None,
            });
            Ok(resources)
        })
    }
}

fn display(screen: Screen, side: Side) -> DisplayInfo {
    let x = match side {
        Side::Left => -(screen.pixel_width as i32),
        Side::Right => 1920,
        _ => 0,
    };
    let y = match side {
        Side::Top => -(screen.pixel_height as i32),
        Side::Bottom => 1080,
        _ => 0,
    };
    DisplayInfo {
        id: "extension".into(),
        name: "Extended display".into(),
        width: screen.pixel_width,
        height: screen.pixel_height,
        scale_factor: screen.scale,
        position_pixels: Point { x, y },
        position_points: LogicalPoint {
            x: f64::from(x),
            y: f64::from(y),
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
    ) -> std::result::Result<(Box<dyn Lease>, DisplayInfo), Status> {
        let mut desktop = self.0.borrow_mut();
        if desktop.current.is_some() {
            return Err(Status::Busy);
        }
        let info = display(screen, side);
        desktop.creates += 1;
        desktop.changes.push((screen, side));
        desktop.current = Some(info.clone());
        Ok((Box::new(FakeLease(self.clone())), info))
    }
}

struct FakeLease(Fake);

impl Drop for FakeLease {
    fn drop(&mut self) {
        let mut desktop = self.0.0.borrow_mut();
        desktop.current = None;
        desktop.releases += 1;
    }
}

#[async_trait::async_trait(?Send)]
impl Lease for FakeLease {
    fn refresh_hz(&self) -> u32 {
        self.0
            .0
            .borrow()
            .changes
            .last()
            .map_or(60, |(screen, _)| select_refresh_hz(screen.refresh_hz))
    }

    async fn configure(
        &mut self,
        screen: Screen,
        side: Side,
    ) -> std::result::Result<DisplayInfo, Status> {
        let info = display(screen, side);
        let mut desktop = self.0.0.borrow_mut();
        desktop.changes.push((screen, side));
        desktop.current = Some(info.clone());
        Ok(info)
    }

    async fn release(self: Box<Self>) {
        drop(self);
    }
}

struct FakeCapture {
    desktop: Fake,
    capture: Option<PatternCapturer>,
}

impl Capturer for FakeCapture {
    fn displays(&self) -> kd_capture::Result<Vec<DisplayInfo>> {
        let mut displays = PatternCapturer::default().displays()?;
        displays.extend(self.desktop.0.borrow().current.clone());
        Ok(displays)
    }

    fn start(&mut self, id: &str, options: CaptureOptions) -> kd_capture::Result<FrameReceiver> {
        self.stop()?;
        let display = self
            .displays()?
            .into_iter()
            .find(|display| display.id == id)
            .ok_or_else(|| kd_capture::CaptureError::DisplayNotFound(id.into()))?;
        let mut capture = PatternCapturer::new(display.width, display.height)?;
        let native = capture.displays()?[0].id.clone();
        let frames = capture.start(&native, options)?;
        self.desktop
            .0
            .borrow_mut()
            .capture_rates
            .push(options.target_fps);
        self.capture = Some(capture);
        Ok(frames)
    }

    fn stop(&mut self) -> kd_capture::Result<()> {
        if let Some(mut capture) = self.capture.take() {
            capture.stop()?;
        }
        Ok(())
    }
}

fn node(dir: &tempfile::TempDir, name: &str, enabled: bool) -> Arc<Node> {
    let node = Node::new(NodeConfig {
        data_dir: Some(dir.path().join(name)),
        device_name: Some(name.into()),
        server: Some(String::new()),
        listen: "127.0.0.1:0".parse().unwrap(),
        ..Default::default()
    })
    .unwrap();
    node.state
        .update(|settings| settings.host_security.allow_remote_virtual_displays = enabled)
        .unwrap();
    node
}

fn screen() -> Screen {
    Screen {
        pixel_width: 800,
        pixel_height: 600,
        scale: 2.0,
        refresh_hz: 60.0,
        platform: Platform::Macos as i32,
        touch: false,
    }
}

fn route(node: &Node) -> cast::Route {
    cast::Route::Lan {
        id: node.session_id(),
        addresses: vec![node.local_addr().unwrap()],
        fingerprint: Some(node.fingerprint()),
    }
}

fn sender(node: &Node, desktop: &Fake) -> cast::Sender {
    cast::Sender::with_resources(node, desktop.resources())
        .unwrap()
        .with_second_screen_backend(Rc::new(desktop.clone()))
}

async fn verify_view(remote: &mut RemoteSession) {
    assert_eq!(remote.permissions(), SECOND_SCREEN_PERMISSIONS);
    let inventory = remote.displays().await.unwrap();
    assert_eq!(inventory.displays.len(), 1);
    assert_eq!(inventory.displays[0].width, screen().pixel_width);
    assert_eq!(inventory.displays[0].height, screen().pixel_height);
    let frame = remote.next_frame().await.expect("extended display frame");
    assert_eq!(frame.pixels.width, screen().pixel_width);
}

async fn run(test: impl Future<Output = ()>) {
    tokio::time::timeout(Duration::from_secs(65), LocalSet::new().run_until(test))
        .await
        .unwrap();
}

#[tokio::test]
async fn standalone_second_screen_reports_disabled_cast_receiving() {
    run(async {
        let dir = tempfile::tempdir().unwrap();
        let host = node(&dir, "Host", true);
        let device = node(&dir, "Display", false);
        let _listener = device.cast_desktop_listener().await.unwrap();
        let desktop = Fake::new();
        let sender = sender(&host, &desktop);

        for (code, expected) in [
            (None, cast::Status::ReceiveDisabled),
            (Some("123456"), cast::Status::CodeExpired),
        ] {
            let error = sender
                .start_second_screen(route(&device), None, code, |_| {
                    panic!("the receiver is disabled")
                })
                .await
                .err()
                .expect("the receiver should refuse the request");
            assert_eq!(cast::status(&error), expected);
        }
        assert_eq!(desktop.0.borrow().creates, 0);
    })
    .await;
}

#[tokio::test]
async fn standalone_second_screen_reaches_the_service_backend_with_local_setting_off() {
    struct ServiceDisplay;

    #[async_trait::async_trait(?Send)]
    impl Backend for ServiceDisplay {
        fn availability(&self) -> Status {
            Status::Success
        }

        async fn create(
            &self,
            _: Screen,
            _: Side,
        ) -> std::result::Result<(Box<dyn Lease>, DisplayInfo), Status> {
            Err(Status::Busy)
        }
    }

    run(async {
        let dir = tempfile::tempdir().unwrap();
        let host = node(&dir, "Host", false);
        let device = node(&dir, "Display", false);
        let _listener = device.cast_desktop_listener().await.unwrap();
        let _casts = device.cast_incoming();
        device.set_cast_screen(Some(screen())).unwrap();
        let code = device.cast_invite().unwrap().0;
        let sender = cast::Sender::with_resources(&host, Fake::new().resources()).unwrap();
        host.set_second_screen_service_backend(Some(Arc::new(ServiceDisplay)));
        assert_eq!(host.second_screen_host_support(), Status::Success);

        let error = sender
            .start_second_screen(route(&device), None, Some(&code), |_| {})
            .await
            .err()
            .unwrap();
        assert_eq!(status(&error), Status::Busy);
    })
    .await;
}

#[tokio::test]
async fn host_initiated_code_cast_shares_only_the_leased_display_and_follows_rotation() {
    run(async {
        let dir = tempfile::tempdir().unwrap();
        let host = node(&dir, "Host", true);
        let device = node(&dir, "Display", false);
        let desktop = Fake::new();
        let _listener = device
            .host(HostConfig {
                approval: Approval::Auto,
                pattern: true,
                ..Default::default()
            })
            .await
            .unwrap();
        let mut casts = device.cast_incoming();
        device.set_cast_screen(Some(screen())).unwrap();
        let (code, _) = device.cast_invite().unwrap();
        let session = sender(&host, &desktop)
            .start_second_screen(route(&device), Some(Side::Left), Some(&code), |_| {})
            .await
            .unwrap();
        let mut remote = casts.recv().await.unwrap().session;
        verify_view(&mut remote).await;
        assert_eq!(desktop.0.borrow().capture_rates.first(), Some(&60));
        assert_eq!(desktop.0.borrow().changes, [(screen(), Side::Left)]);
        assert_eq!(
            desktop
                .0
                .borrow()
                .current
                .as_ref()
                .unwrap()
                .position_pixels
                .x,
            -800
        );
        session.set_side(Side::Top).await.unwrap();
        assert_eq!(
            host.second_screen_preference(&session.peer.fingerprint).0,
            Side::Top
        );
        assert_eq!(
            desktop
                .0
                .borrow()
                .current
                .as_ref()
                .unwrap()
                .position_pixels
                .y,
            -600
        );
        let display = remote.second_screen().unwrap();
        let rotated = Screen {
            pixel_width: 600,
            pixel_height: 800,
            refresh_hz: 144.0,
            ..screen()
        };
        display.update_screen(rotated).unwrap();
        let state = *display
            .configuration()
            .wait_for(|state| state.pixel_height == 800)
            .await
            .unwrap();
        assert_eq!(
            (
                state.pixel_width,
                state.pixel_height,
                state.scale,
                state.refresh_hz
            ),
            (600, 800, 2.0, 144)
        );
        assert_eq!(desktop.0.borrow().creates, 1);
        assert_eq!(
            desktop.0.borrow().changes.last(),
            Some(&(rotated, Side::Top))
        );
        loop {
            let frame = remote.next_frame().await.expect("rotated display frame");
            if (frame.pixels.width, frame.pixels.height) == (600, 800) {
                break;
            }
        }
        assert_eq!(desktop.0.borrow().capture_rates.last(), Some(&144));
        display.stop().await;
        session.wait_ended().await;
        assert_eq!(display.end_reason().as_deref(), Some("local"));
        assert_eq!(session.end_reason().as_deref(), Some("remote"));
        assert_eq!(desktop.0.borrow().releases, 1);
    })
    .await;
}

#[tokio::test]
async fn second_screen_policy_ends_both_roles_and_releases_the_lease() {
    run(async {
        let root = tempfile::tempdir().unwrap();
        let host = node(&root, "Host", true);
        let display = node(&root, "Display", false);
        let desktop = Fake::new();
        let _host = host
            .host_with_second_screen(
                HostConfig {
                    approval: Approval::Auto,
                    resources: Some(desktop.resources()),
                    ..Default::default()
                },
                HostOptions {
                    backend: Some(Rc::new(desktop.clone())),
                    ..Default::default()
                },
            )
            .await
            .unwrap();
        let address = host.local_addr().unwrap().to_string();
        for local in [&display, &host] {
            let mut remote = display
                .connect_second_screen(&address, ConnectConfig::default(), false, screen(), None)
                .await
                .unwrap();
            let viewer = remote.second_screen().unwrap();
            let virtual_display = host.second_screen_sessions().borrow()[0].clone();
            verify_view(&mut remote).await;
            local
                .cast_policy
                .send_modify(|policy| policy.second_screen = false);
            tokio::time::timeout(Duration::from_secs(5), async {
                tokio::join!(viewer.wait_ended(), virtual_display.wait_ended());
            })
            .await
            .expect("both roles should close immediately after revocation");
            assert_eq!(viewer.end_reason().as_deref(), Some("ended_by_policy"));
            assert_eq!(
                virtual_display.end_reason().as_deref(),
                Some("ended_by_policy")
            );
            assert!(desktop.0.borrow().current.is_none());
            local
                .cast_policy
                .send_modify(|policy| policy.second_screen = true);
        }
        assert_eq!(desktop.0.borrow().releases, 2);
    })
    .await;
}

#[tokio::test]
async fn second_screen_cast_approval_reports_the_receivers_sas() {
    run(async {
        let root = tempfile::tempdir().unwrap();
        let host = node(&root, "Host", true);
        let device = node(&root, "Display", false);
        let desktop = Fake::new();
        let mut listener = device
            .host(HostConfig {
                pattern: true,
                ..Default::default()
            })
            .await
            .unwrap();
        let mut casts = device.cast_incoming();
        device.set_cast_screen(Some(screen())).unwrap();
        let (approval, sas) = tokio::sync::oneshot::channel();
        let approval = std::cell::Cell::new(Some(approval));
        let sender = sender(&host, &desktop);
        let (started, ()) = tokio::join!(
            sender.start_second_screen(route(&device), None, None, |sas| {
                approval.take().unwrap().send(sas.to_owned()).unwrap();
            }),
            async {
                loop {
                    if let crate::HostEvent::ConnectionRequest(request) =
                        listener.next_event().await.unwrap()
                    {
                        assert!(
                            request
                                .cast
                                .as_ref()
                                .unwrap()
                                .request
                                .second_screen
                                .is_some()
                        );
                        assert_eq!(sas.await.unwrap(), request.peer.sas);
                        assert!(listener.approve(request.request_id, true));
                        break;
                    }
                }
            },
        );
        let session = started.unwrap();
        let mut viewer = casts.recv().await.unwrap().session;
        verify_view(&mut viewer).await;
        session.stop().await;
    })
    .await;
}

#[tokio::test]
async fn display_initiated_authentication_uses_the_same_layout_and_reports_a_disabled_host() {
    run(async {
        let dir = tempfile::tempdir().unwrap();
        let host = node(&dir, "Host", true);
        let device = node(&dir, "Display", false);
        let desktop = Fake::new();
        let host_handle = host
            .host_with_second_screen(
                HostConfig {
                    approval: Approval::Auto,
                    resources: Some(desktop.resources()),
                    ..Default::default()
                },
                HostOptions {
                    backend: Some(Rc::new(desktop.clone())),
                    ..Default::default()
                },
            )
            .await
            .unwrap();
        let endpoint = host.local_addr().unwrap().to_string();
        let mut host_sessions = host.second_screen_sessions();
        let mut remote = device
            .connect_second_screen(
                &endpoint,
                ConnectConfig::default(),
                false,
                screen(),
                Some(Side::Bottom),
            )
            .await
            .unwrap();
        let host_screen = host_sessions
            .wait_for(|sessions| !sessions.is_empty())
            .await
            .unwrap()[0]
            .clone();
        verify_view(&mut remote).await;
        assert_eq!(desktop.0.borrow().changes, [(screen(), Side::Bottom)]);
        assert_eq!(host_screen.role, Role::Host);
        host_screen.stop().await;
        let display = remote.second_screen().unwrap();
        display.wait_ended().await;
        assert_eq!(host_screen.end_reason().as_deref(), Some("local"));
        assert_eq!(display.end_reason().as_deref(), Some("remote"));
        assert_eq!(desktop.0.borrow().releases, 1);
        assert!(remote.wait_closed().await.contains("Normal"));
        host_handle
            .set_host_security(crate::HostSecuritySettings {
                allow_remote_virtual_displays: false,
                ..host_handle.host_security()
            })
            .unwrap();
        let error = device
            .connect_second_screen(
                &endpoint,
                ConnectConfig::default(),
                false,
                screen(),
                Some(Side::Left),
            )
            .await
            .err()
            .expect("disabled host");
        assert_eq!(status(&error), Status::DisabledInSettings);
        assert_eq!(desktop.0.borrow().creates, 1);
    })
    .await;
}

#[tokio::test]
async fn a_missing_driver_returns_its_status_after_authentication_without_allocating() {
    run(async {
        struct MissingDriver;
        #[async_trait::async_trait(?Send)]
        impl Backend for MissingDriver {
            fn availability(&self) -> Status {
                Status::NoDriver
            }
            async fn create(
                &self,
                _: Screen,
                _: Side,
            ) -> std::result::Result<(Box<dyn Lease>, DisplayInfo), Status> {
                panic!("unavailable driver must not allocate a display")
            }
        }
        let dir = tempfile::tempdir().unwrap();
        let host = node(&dir, "Host", true);
        let device = node(&dir, "Display", false);
        let _host = host
            .host_with_second_screen(
                HostConfig {
                    approval: Approval::Auto,
                    pattern: true,
                    ..Default::default()
                },
                HostOptions {
                    backend: Some(Rc::new(MissingDriver)),
                    ..Default::default()
                },
            )
            .await
            .unwrap();
        let error = device
            .connect_second_screen(
                &host.local_addr().unwrap().to_string(),
                ConnectConfig::default(),
                false,
                screen(),
                None,
            )
            .await
            .err()
            .expect("missing driver");
        assert_eq!(status(&error), Status::NoDriver);
        assert!(host.second_screen_sessions().borrow().is_empty());
    })
    .await;
}

#[tokio::test]
async fn authenticated_companion_uses_physical_mode_and_ends_with_its_parent_or_switch() {
    companion_path(false).await;
}

#[tokio::test]
async fn installed_mac_companion_keeps_authorization_with_its_service_hosted_parent() {
    companion_path(true).await;
}

async fn companion_path(installed: bool) {
    run(async {
        let dir = tempfile::tempdir().unwrap();
        let host = node(&dir, "Host", true);
        let device = node(&dir, "Display", false);
        let desktop = Fake::new();
        let console = if installed {
            node(&dir, "Console", false)
        } else {
            device.clone()
        };
        let mut companions = console.second_screen_companions();
        let _app = if installed {
            device.route_near_to_desktop();
            console.set_near_service_identity(Some(device.near_service_identity()));
            Some(console.cast_desktop_listener().await.unwrap())
        } else {
            None
        };
        let _listener = device
            .host_with_second_screen(
                HostConfig {
                    approval: Approval::Auto,
                    pattern: true,
                    ..Default::default()
                },
                HostOptions {
                    physical_screen: Some(Rc::new(|| {
                        Some(PhysicalScreen {
                            id: 5,
                            screen: screen(),
                        })
                    })),
                    ..Default::default()
                },
            )
            .await
            .unwrap();
        let panel = if installed {
            let endpoint = crate::near::Endpoint::new().unwrap();
            let mut attachment = device.attach_near_desktop(endpoint.key()).unwrap();
            Some(tokio::task::spawn_local(async move {
                while let Some(offer) = attachment.next().await {
                    endpoint.adopt(&console, offer).await.unwrap();
                }
            }))
        } else {
            None
        };
        let mut a = host
            .connect_direct(
                device.local_addr().unwrap(),
                Some(device.public_key()),
                ConnectConfig::default(),
            )
            .await
            .unwrap();
        assert_ne!(
            a.displays().await.unwrap().displays[0].width,
            screen().pixel_width
        );
        assert!(a.permissions().contains(&Permission::ClipboardRead));
        let companion = a
            .second_screen_companion()
            .expect("authorized companion switch");
        let sender = sender(&host, &desktop);
        for switch_off in [true, false] {
            companion
                .set_with_sender(true, Some(Side::Right), &sender)
                .await
                .unwrap();
            let mut b = companions.recv().await.unwrap().remote;
            assert_eq!(b.second_screen().unwrap().physical_display, Some(5));
            verify_view(&mut b).await;
            assert_eq!(
                desktop.0.borrow().changes.last(),
                Some(&(screen(), Side::Right))
            );
            if switch_off {
                companion
                    .set_with_sender(false, None, &sender)
                    .await
                    .unwrap();
                assert!(a.close_reason().is_none());
            } else {
                a.close().await.unwrap();
            }
            b.wait_closed().await;
            companion
                .changes()
                .wait_for(|enabled| !*enabled)
                .await
                .unwrap();
        }
        assert_eq!(desktop.0.borrow().creates, 2);
        assert_eq!(desktop.0.borrow().releases, 2);
        assert!(host.second_screen_preference(&a.peer().fingerprint).1);
        if let Some(panel) = panel {
            panel.abort();
            let _ = panel.await;
        }
    })
    .await;
}

#[tokio::test]
async fn disconnected_transport_keeps_the_same_lease_until_the_recovery_deadline() {
    run(async {
        let dir = tempfile::tempdir().unwrap();
        let node = node(&dir, "Host", true);
        let device = self::node(&dir, "Display", false);
        let desktop = Fake::new();
        let (incoming, outgoing) = kd_testkit::memory_link_pair(Default::default()).unwrap();
        let outgoing: Arc<dyn kd_transport::Link> = outgoing.into();
        let (host, viewer) = tokio::join!(
            race::handshake(
                &node,
                incoming,
                kd_session::Role::Device,
                "",
                None,
                "test",
                None
            ),
            race::handshake(
                &device,
                crate::paths::shared_test_link(outgoing.clone()),
                kd_session::Role::Controller,
                "",
                None,
                "test",
                None
            ),
        );
        let mut host = host.unwrap();
        let mut viewer = viewer.unwrap();
        let mut resources = desktop.resources()().unwrap();
        let (cursor, reader) = cursor_channel();
        resources.cursor = reader;
        let mut host_hello = kd_session::runtime::host_hello(&*resources.encoders);
        host_hello.second_screen = true;
        let mut viewer_hello = kd_session::runtime::viewer_hello(&SECOND_SCREEN_PERMISSIONS);
        viewer_hello.second_screen = true;
        viewer_hello.second_screen_setup = Some(Box::new(SecondScreenSetup {
            side: Side::Right as i32,
            screen: Some(screen()),
            parent_token: Vec::new(),
            use_preferred_side: false,
        }));
        kd_session::runtime::second_screen_media(&mut viewer_hello);
        struct Viewer;
        #[async_trait::async_trait(?Send)]
        impl kd_session::runtime::ViewerDelegate for Viewer {
            async fn show_sas(&self, _: &kd_session::runtime::SessionInfo) {}

            async fn password(
                &self,
                _: &[wire::PasswordKind],
            ) -> Option<kd_session::core::Password> {
                None
            }
        }
        struct Approve;
        #[async_trait::async_trait(?Send)]
        impl kd_session::runtime::HostDelegate for Approve {
            async fn approve(
                &self,
                request: kd_session::runtime::ApprovalRequest,
            ) -> kd_session::core::ApprovalDecision {
                kd_session::core::ApprovalDecision::Allow(request.requested_permissions)
            }
        }
        let policy = Arc::new(Mutex::new(kd_session::core::AuthPolicy {
            permissions: SECOND_SCREEN_PERMISSIONS.to_vec(),
            ..Default::default()
        }));
        let mut known = kd_crypto::MemoryKnownPeers::new();
        let (a, b) = tokio::join!(
            host.session.authenticate_host(host_hello, policy, &Approve),
            viewer
                .session
                .authenticate_viewer(viewer_hello, &Viewer, &mut known),
        );
        a.unwrap();
        b.unwrap();
        let host_recovery = host.session.recovery_handle().unwrap();
        let viewer_recovery = viewer.session.recovery_handle().unwrap();
        let session = StartHost {
            candidate: host,
            id: "screen".into(),
            server_id: Default::default(),
            resources,
            backend: Rc::new(desktop.clone()),
            screen: screen(),
            side: Side::Right,
            security: None,
            requires_cast_send: false,
        }
        .start(&node)
        .await
        .unwrap();
        check_initial_state(viewer.session.recv_second_screen_startup().await.unwrap()).unwrap();
        let (driver, view, _) = kd_session::runtime::ViewerSession::new(viewer.session).unwrap();
        let task = tokio::task::spawn_local(driver.run());
        let id = view.wait_displays().await.unwrap().displays[0].id;
        view.select_display(id).await.unwrap();
        let mut active = session.clone();
        outgoing.close("test path interruption");
        while active.phase() != Phase::Reconnecting {
            assert!(active.changed().await);
        }
        assert_eq!(desktop.0.borrow().releases, 0);
        let (out, incoming) = kd_testkit::memory_link_pair(Default::default()).unwrap();
        let out: Arc<dyn kd_transport::Link> = out.into();
        let (restored, accepted) = tokio::join!(
            viewer_recovery.initiate(
                crate::paths::shared_test_link(out.clone()),
                PathPreference::Relay
            ),
            host_recovery.accept(incoming),
        );
        restored.unwrap();
        accepted.unwrap();
        while active.phase() != Phase::Live {
            assert!(active.changed().await);
        }
        assert_eq!(desktop.0.borrow().creates, 1);
        assert_eq!(desktop.0.borrow().releases, 0);

        // Cursor updates are independent of input from the display device.
        let mut events = view.subscribe();
        cursor.publish(CursorState {
            display_id: Some("extension".into()),
            position_pixels: Point { x: 1940, y: 40 },
            position_points: LogicalPoint { x: 1940.0, y: 40.0 },
            visible: true,
            ..CursorState::hidden()
        });
        loop {
            if let kd_session::runtime::SessionEvent::CursorPosition(position) =
                events.recv().await.unwrap()
            {
                assert_eq!(position.display_id, id);
                break;
            }
        }
        out.close("test path timeout");
        while active.phase() != Phase::Reconnecting {
            assert!(active.changed().await);
        }
        tokio::time::pause();
        tokio::time::advance(Duration::from_secs(29)).await;
        assert_eq!(desktop.0.borrow().releases, 0);
        tokio::time::advance(Duration::from_secs(2)).await;
        active.wait_ended().await;
        tokio::time::resume();
        assert_eq!(desktop.0.borrow().releases, 1);
        let _ = task.await;
    })
    .await;
}

#[tokio::test]
async fn registered_service_hands_extended_display_to_the_console_and_releases_the_lease() {
    run(async {
        let dir = tempfile::tempdir().unwrap();
        let server = kd_server::start(kd_server::Config {
            data_dir: dir.path().join("server"),
            http_listen: "127.0.0.1:0".parse().unwrap(),
            quic_listen: Some("127.0.0.1:0".parse().unwrap()),
            public_url: "http://127.0.0.1:0".into(),
            ..Default::default()
        })
        .await
        .unwrap();
        let open = |name: &str| {
            Node::new(NodeConfig {
                data_dir: Some(dir.path().join(name)),
                device_name: Some(name.into()),
                server: Some(format!("http://{}", server.http_addr)),
                server_key: Some(server.public_key().to_bytes()),
                ..Default::default()
            })
            .unwrap()
        };
        let service = open("Service");
        let console = open("Console");
        let host = open("Sender");
        let sender_service = open("Sender service");
        host.state
            .update(|state| state.host_security.allow_remote_virtual_displays = true)
            .unwrap();
        service.route_near_to_desktop();
        let mut registered = service
            .host(HostConfig {
                id: Some("registered-display".into()),
                pattern: true,
                ..Default::default()
            })
            .await
            .unwrap();
        sender_service.route_near_to_desktop();
        let mut sender_registered = sender_service.host(HostConfig {
            id: Some("registered-sender".into()), pattern: true, ..Default::default()
        }).await.unwrap();
        host.set_near_service_identity(Some(sender_service.near_service_identity()));
        let mut requests = host.near_dialer();
        let endpoint = crate::near::Endpoint::new().unwrap();
        let mut sender_attachment = sender_service.attach_near_desktop(endpoint.key()).unwrap();
        let app = host.clone();
        let (retire_sender, mut sender_retired) = tokio::sync::oneshot::channel();
        let sender_panel = tokio::task::spawn_local(async move {
            let mut dials = tokio::task::JoinSet::new();
            loop {
                tokio::select! {
                    Some(request) = requests.next() => { dials.spawn_local(sender_attachment.dial(request)); }
                    Some(offer) = sender_attachment.next() => endpoint.adopt(&app, offer).await.unwrap(),
                    Some(result) = dials.join_next(), if !dials.is_empty() => assert!(result.is_ok()),
                    _ = &mut sender_retired => {
                        drop(sender_attachment);
                        while let Some(result) = dials.join_next().await {
                            result.unwrap().unwrap();
                        }
                        break;
                    }
                }
            }
        });
        let mut listener = console.cast_desktop_listener().await.unwrap();
        let mut casts = console.cast_incoming();
        console.set_cast_screen(Some(screen())).unwrap();
        console.set_near_service_identity(Some(service.near_service_identity()));
        let attach_display = || {
            let endpoint = crate::near::Endpoint::new().unwrap();
            let mut attachment = service.attach_near_desktop(endpoint.key()).unwrap();
            let desktop = console.clone();
            tokio::task::spawn_local(async move {
                while let Some(offer) = attachment.next().await {
                    endpoint.adopt(&desktop, offer).await.unwrap();
                }
            })
        };
        let panel = attach_display();
        let fake = Fake::new();
        let sender = sender(&host, &fake);
        let start = async || {
            let code = console.cast_invite().unwrap().0;
            sender.start_second_screen(
                cast::Route::Server("registered-display".into()),
                Some(Side::Left),
                Some(&code),
                |_| {},
            ).await.unwrap()
        };
        let session = start().await;
        assert_eq!(session.peer.public_key, service.public_key());
        let mut remote = casts.recv().await.unwrap().session;
        assert_eq!(remote.peer().public_key, sender_service.public_key());
        verify_view(&mut remote).await;
        session.set_side(Side::Bottom).await.unwrap();
        let display = remote.second_screen().unwrap();
        display
            .update_screen(Screen {
                pixel_width: 600,
                pixel_height: 800,
                ..screen()
            })
            .unwrap();
        let updated = *display
            .configuration()
            .wait_for(|state| state.pixel_height == 800)
            .await
            .unwrap();
        assert_eq!(updated.side(), Side::Bottom);
        assert_eq!(fake.0.borrow().creates, 1);
        session.stop().await;
        display.wait_ended().await;
        assert_eq!(session.end_reason().as_deref(), Some("local"));
        assert_eq!(display.end_reason().as_deref(), Some("remote"));
        assert_eq!(fake.0.borrow().releases, 1);

        let session = start().await;
        let mut remote = casts.recv().await.unwrap().session;
        verify_view(&mut remote).await;
        panel.abort();
        let _ = panel.await;
        session.wait_ended().await;
        assert_eq!(fake.0.borrow().releases, 2);
        remote.wait_closed().await;

        let panel = attach_display();
        console.set_cast_screen(Some(screen())).unwrap();
        let session = start().await;
        let mut remote = casts.recv().await.unwrap().session;
        verify_view(&mut remote).await;
        retire_sender.send(()).unwrap();
        tokio::time::timeout(Duration::from_secs(8), async {
            sender_panel.await.unwrap();
            assert_eq!(remote.wait_closed().await, "Closed(Normal)");
            session.wait_ended().await;
        })
        .await
        .expect("retiring the sender's panel closes the display and releases the lease");
        assert_eq!(fake.0.borrow().releases, 3);
        panel.abort();
        let _ = panel.await;
        listener.stop().await.unwrap();
        sender_registered.stop().await.unwrap();
        registered.stop().await.unwrap();
        server.shutdown().await.unwrap();
    })
    .await;
}
