#![cfg(feature = "screen")]

use std::{
    rc::Rc,
    sync::{
        Arc,
        atomic::{AtomicUsize, Ordering},
    },
    time::Duration,
};

use kd_core::{
    Approval, ConnectConfig, HostConfig, HostEvent, HostHandle, InputEvent, Node, NodeConfig,
    Permission,
    cast::{self, Options, Outgoing, Route, Screen, Sender, Source, SourceKind, Status},
    internal::kd_session::runtime::EncoderFactory,
};
use kd_proto::v1::Platform;
use tokio::{sync::mpsc, task::LocalSet};

fn node(directory: &tempfile::TempDir, name: &str) -> Arc<Node> {
    Node::new(NodeConfig {
        data_dir: Some(directory.path().join(name)),
        server: Some(String::new()),
        listen: "127.0.0.1:0".parse().unwrap(),
        device_name: Some(name.into()),
        ..Default::default()
    })
    .unwrap()
}

async fn host(node: &Arc<Node>) -> HostHandle {
    node.start_host(
        HostConfig {
            approval: Approval::Auto,
            pattern: true,
            ..Default::default()
        },
        false,
        6,
    )
    .await
    .unwrap()
    .0
}

fn receive(node: &Node) -> mpsc::UnboundedReceiver<cast::Incoming> {
    let incoming = node.cast_incoming();
    node.set_cast_screen(Some(Screen {
        pixel_width: 1200,
        pixel_height: 800,
        scale: 2.0,
        refresh_hz: 60.0,
        platform: Platform::Macos as i32,
        touch: true,
    }))
    .unwrap();
    incoming
}

fn route(node: &Node) -> Route {
    Route::Lan {
        id: String::new(),
        addresses: vec![node.local_addr().unwrap()],
        fingerprint: Some(node.fingerprint()),
    }
}

fn sender(node: &Node) -> Sender {
    Sender::with_resources(node, Rc::new(kd_core::two_display_pattern_resources)).unwrap()
}

fn options(source: Source, allow_control: bool) -> Options {
    Options {
        source,
        with_audio: false,
        allow_control,
    }
}

async fn incoming_request(host: &mut HostHandle) -> kd_core::ApprovalRequest {
    loop {
        if let HostEvent::ConnectionRequest(request) = host.next_event().await.unwrap() {
            return request;
        }
    }
}

async fn send_with_approval(
    sender: &Sender,
    target: &Node,
    options: Options,
    host: &mut HostHandle,
    approve: bool,
    replaces: bool,
) -> kd_core::Result<Outgoing> {
    let (waiting, code) = tokio::sync::oneshot::channel();
    let waiting = std::cell::Cell::new(Some(waiting));
    let (result, ()) = tokio::join!(
        sender.start(route(target), options, None, Vec::new(), |sas| {
            waiting.take().unwrap().send(sas.to_owned()).unwrap();
        }),
        async {
            let offer = incoming_request(host).await;
            let metadata = offer.cast.as_ref().expect("cast approval");
            assert_eq!(metadata.replaces_current, replaces);
            assert!(!metadata.request.source_name.is_empty());
            assert_eq!(code.await.unwrap(), offer.peer.sas);
            assert!(host.approve(offer.request_id, approve));
        }
    );
    result
}

#[tokio::test]
async fn code_rotates_after_five_failures_and_after_acceptance() {
    tokio::time::timeout(
        Duration::from_secs(40),
        LocalSet::new().run_until(async {
            let root = tempfile::tempdir().unwrap();
            let viewer = node(&root, "Receiver");
            let sender = sender(&node(&root, "Sender"));
            let _host = host(&viewer).await;
            let mut incoming = receive(&viewer);
            let source = sender.sources().unwrap().remove(0);
            let (first, qr) = viewer.cast_invite().unwrap();
            let invite = cast::Invite::parse(&qr).unwrap();
            assert_eq!(invite.address, Some(viewer.local_addr().unwrap()));
            assert_eq!(invite.code.as_str(), first.as_str());
            assert_eq!(
                invite.fingerprint.as_deref(),
                Some(viewer.fingerprint().as_str())
            );
            let wrong = if first.as_str() == "123456" {
                "654321"
            } else {
                "123456"
            };
            for attempt in 0..5 {
                let error = sender
                    .start(
                        route(&viewer),
                        options(source.clone(), false),
                        Some(wrong),
                        vec![],
                        |_| {},
                    )
                    .await
                    .err()
                    .unwrap();
                assert_eq!(cast::status(&error), Status::CodeWrong);
                let current = viewer.cast_invite().unwrap().0;
                assert_eq!(current.as_str() == first.as_str(), attempt < 4);
            }
            assert!(incoming.try_recv().is_err());
            let error = sender
                .start(
                    route(&viewer),
                    options(source.clone(), false),
                    Some(&first),
                    invite.generation,
                    |_| panic!("a cast code should not require local approval"),
                )
                .await
                .err()
                .unwrap();
            assert_eq!(cast::status(&error), Status::CodeExpired);

            let (next, qr) = viewer.cast_invite().unwrap();
            let generation = cast::Invite::parse(&qr).unwrap().generation;
            let cast = sender
                .start(
                    route(&viewer),
                    options(source.clone(), false),
                    Some(&next),
                    generation.clone(),
                    |_| {},
                )
                .await
                .unwrap();
            let mut received = incoming.recv().await.unwrap();
            assert_eq!(cast.screen, received.screen);
            assert_eq!(cast.screen.scale, 2.0);
            assert_eq!(received.session.permissions(), [Permission::View]);
            assert!(received.wait_for_first_frame().await);
            assert!(received.session.next_frame().await.is_some());
            assert_ne!(viewer.cast_invite().unwrap().0.as_str(), next.as_str());
            viewer.set_cast_screen(None).unwrap();
            assert!(viewer.cast_invite().is_none());
            assert_eq!(cast.wait_closed().await, "normal");
            let error = sender
                .start(
                    route(&viewer),
                    options(source, false),
                    Some(&next),
                    generation,
                    |_| {},
                )
                .await
                .err()
                .unwrap();
            assert_eq!(cast::status(&error), Status::CodeExpired);
        }),
    )
    .await
    .unwrap();
}

#[tokio::test]
async fn approval_trust_and_replacement_are_scoped_to_the_receiving_slot() {
    tokio::time::timeout(
        Duration::from_secs(30),
        LocalSet::new().run_until(async {
            let root = tempfile::tempdir().unwrap();
            let viewer = node(&root, "Receiver");
            let a = sender(&node(&root, "Sender A"));
            let b = sender(&node(&root, "Sender B"));
            let mut host = host(&viewer).await;
            let mut incoming = receive(&viewer);
            let source = a.sources().unwrap().remove(0);
            let denied = send_with_approval(
                &a,
                &viewer,
                options(source.clone(), false),
                &mut host,
                false,
                false,
            )
            .await
            .err()
            .unwrap();
            assert_eq!(cast::status(&denied), Status::Rejected);

            let first = send_with_approval(
                &a,
                &viewer,
                options(source.clone(), false),
                &mut host,
                true,
                false,
            )
            .await
            .unwrap();
            let received = incoming.recv().await.unwrap();
            first.stop().await;
            received.session.wait_closed().await;
            viewer.set_cast_screen(None).unwrap();
            let mut incoming = receive(&viewer);
            viewer.set_cast_trusted_direct(true).unwrap();
            let trusted = a
                .start(
                    route(&viewer),
                    options(source.clone(), false),
                    None,
                    vec![],
                    |_| panic!("trusted peer prompted"),
                )
                .await
                .unwrap();
            let mut received = incoming.recv().await.unwrap();
            let denied = send_with_approval(
                &b,
                &viewer,
                options(source.clone(), false),
                &mut host,
                false,
                true,
            )
            .await
            .err()
            .unwrap();
            assert_eq!(cast::status(&denied), Status::Rejected);
            assert!(received.session.next_frame().await.is_some());
            let replaced =
                send_with_approval(&b, &viewer, options(source, false), &mut host, true, true)
                    .await
                    .unwrap();
            let second = incoming.recv().await.unwrap();
            assert_ne!(received.session.session_id(), second.session.session_id());
            assert_eq!(trusted.wait_closed().await, "replaced");
            assert_eq!(received.session.close_reason(), Some("replaced"));
            replaced.stop().await;
        }),
    )
    .await
    .unwrap();
}

struct CaptureWithoutFrames {
    inventory: Box<dyn kd_capture::Capturer>,
    frames: Option<kd_capture::FrameSender>,
}

impl kd_capture::Capturer for CaptureWithoutFrames {
    fn displays(&self) -> kd_capture::Result<Vec<kd_capture::DisplayInfo>> {
        self.inventory.displays()
    }

    fn start(
        &mut self,
        _: &str,
        _: kd_capture::CaptureOptions,
    ) -> kd_capture::Result<kd_capture::FrameReceiver> {
        let (sender, receiver) = kd_capture::frame_channel();
        self.frames = Some(sender);
        Ok(receiver)
    }

    fn stop(&mut self) -> kd_capture::Result<()> {
        self.frames = None;
        Ok(())
    }
}

#[tokio::test]
async fn replacing_a_cast_before_its_first_frame_still_reports_replacement() {
    tokio::time::timeout(
        Duration::from_secs(12),
        LocalSet::new().run_until(async {
            let directory = tempfile::tempdir().unwrap();
            let receiver = node(&directory, "Receiver");
            let mut host = host(&receiver).await;
            let mut incoming = receive(&receiver);
            let slow = Sender::with_resources(
                &node(&directory, "Slow sender"),
                Rc::new(|| {
                    let mut resources = kd_core::two_display_pattern_resources()?;
                    resources.capturer = Box::new(CaptureWithoutFrames {
                        inventory: resources.capturer,
                        frames: None,
                    });
                    Ok(resources)
                }),
            )
            .unwrap();
            let next = sender(&node(&directory, "Next sender"));
            let source = next.sources().unwrap().remove(0);
            let (first, ()) = tokio::join!(
                slow.start(
                    route(&receiver),
                    options(source.clone(), false),
                    None,
                    vec![],
                    |_| {}
                ),
                async {
                    let approval = incoming_request(&mut host).await;
                    assert!(host.approve(approval.request_id, true));
                    let old = incoming.recv().await.unwrap();
                    let new = send_with_approval(
                        &next,
                        &receiver,
                        options(source, false),
                        &mut host,
                        true,
                        true,
                    )
                    .await
                    .unwrap();
                    assert!(!old.wait_for_first_frame().await);
                    new.stop().await;
                },
            );
            assert_eq!(
                cast::status(&first.err().expect("replaced before video was ready")),
                Status::Replaced
            );
        }),
    )
    .await
    .unwrap();
}

struct CountingEncoder(Arc<AtomicUsize>);

#[async_trait::async_trait(?Send)]
impl EncoderFactory for CountingEncoder {
    fn available(&self) -> &[kd_codec::CodecKind] {
        &[kd_codec::CodecKind::Vp8]
    }

    fn create(
        &self,
        kind: kd_codec::CodecKind,
        config: kd_codec::EncoderConfig,
    ) -> kd_codec::Result<Box<dyn kd_codec::VideoEncoder>> {
        self.0.fetch_add(1, Ordering::Relaxed);
        kd_codec::create_encoder(kind, config)
    }
}

#[tokio::test]
async fn shares_one_encoder_and_keeps_reverse_remote_control_independent() {
    tokio::time::timeout(
        Duration::from_secs(35),
        LocalSet::new().run_until(async {
            let root = tempfile::tempdir().unwrap();
            let a = node(&root, "Device A");
            let b = node(&root, "Device B");
            let c = node(&root, "Device C");
            let _host_a = host(&a).await;
            let _host_b = host(&b).await;
            let _host_c = host(&c).await;
            let mut a_receives = receive(&a);
            let mut c_receives = receive(&c);
            let mut remote = a
                .connect_direct(
                    b.local_addr().unwrap(),
                    Some(b.public_key()),
                    ConnectConfig::default(),
                )
                .await
                .unwrap();
            assert!(remote.next_frame().await.is_some());
            let count = Arc::new(AtomicUsize::new(0));
            let encoder_count = count.clone();
            let sender = Sender::with_resources(
                &b,
                Rc::new(move || {
                    let mut resources = kd_core::two_display_pattern_resources()?;
                    resources.encoders = Box::new(CountingEncoder(encoder_count.clone()));
                    Ok(resources)
                }),
            )
            .unwrap();
            let source = sender.sources().unwrap().remove(1);
            assert_eq!(source.kind, SourceKind::Display);
            let b_to_a = sender
                .start(
                    route(&a),
                    options(source.clone(), true),
                    Some(&a.cast_invite().unwrap().0),
                    vec![],
                    |_| {},
                )
                .await
                .unwrap();
            let mut first = a_receives.recv().await.unwrap();
            assert_ne!(first.session.session_id(), remote.session_id());
            assert_eq!(
                first.session.permissions(),
                [Permission::View, Permission::Input]
            );
            assert_eq!(
                first.request.display_id.as_deref(),
                Some(source.id.as_str())
            );
            let list = first.session.displays().await.unwrap();
            assert_eq!(list.displays.len(), 1);
            assert_eq!(list.displays[0].width, source.width);
            first
                .session
                .send_input(InputEvent::Text("test".into()))
                .await
                .unwrap();
            assert!(first.session.next_frame().await.is_some());

            let b_to_c = sender
                .start(
                    route(&c),
                    options(source, false),
                    Some(&c.cast_invite().unwrap().0),
                    vec![],
                    |_| {},
                )
                .await
                .unwrap();
            let mut second = c_receives.recv().await.unwrap();
            assert!(second.session.next_frame().await.is_some());
            assert_eq!(count.load(Ordering::Relaxed), 1);
            b_to_a.stop().await;
            assert!(remote.next_frame().await.is_some());
            assert!(second.session.next_frame().await.is_some());
            remote.close().await.unwrap();
            assert!(second.session.next_frame().await.is_some());
            assert_eq!(count.load(Ordering::Relaxed), 1);
            b_to_c.stop().await;
            assert!(!matches!(
                second
                    .session
                    .send_input(InputEvent::Text("denied".into()))
                    .await,
                Ok(())
            ));
        }),
    )
    .await
    .unwrap();
}

#[tokio::test]
async fn same_account_cast_uses_the_server_verified_identity() {
    tokio::time::timeout(
        Duration::from_secs(40),
        LocalSet::new().run_until(async {
            let root = tempfile::tempdir().unwrap();
            let server = kd_server::start(kd_server::Config {
                data_dir: root.path().join("server"),
                http_listen: "127.0.0.1:0".parse().unwrap(),
                quic_listen: Some("127.0.0.1:0".parse().unwrap()),
                public_url: "http://127.0.0.1:0".into(),
                ..Default::default()
            })
            .await
            .unwrap();
            let make_node = |name: &str| {
                Node::new(NodeConfig {
                    data_dir: Some(root.path().join(name)),
                    server: Some(format!("http://{}", server.http_addr)),
                    listen: "127.0.0.1:0".parse().unwrap(),
                    ..Default::default()
                })
                .unwrap()
            };
            let host_node = make_node("sender");
            let receiver = make_node("receiver");
            let mut sending_host = host_node
                .host(HostConfig {
                    id: Some("sender".into()),
                    pattern: true,
                    approval: Approval::Auto,
                    ..Default::default()
                })
                .await
                .unwrap();
            let mut receiving_host = receiver
                .host(HostConfig {
                    id: Some("receiver".into()),
                    pattern: true,
                    ..Default::default()
                })
                .await
                .unwrap();
            let mut incoming = receive(&receiver);
            receiver.set_cast_account_devices(["sender".to_owned()].into());
            receiver.set_cast_trusted_direct(true).unwrap();
            let sender = sender(&host_node);
            let source = sender.sources().unwrap().remove(0);

            // A self-asserted LAN device ID cannot claim same-account trust.
            let rejected = send_with_approval(
                &sender,
                &receiver,
                options(source.clone(), false),
                &mut receiving_host,
                false,
                false,
            )
            .await
            .err()
            .unwrap();
            assert_eq!(cast::status(&rejected), Status::Rejected);

            let mut control = receiver
                .connect("sender", ConnectConfig::default())
                .await
                .unwrap();
            let cast = sender
                .start(
                    Route::Server("receiver".into()),
                    options(source, false),
                    None,
                    vec![],
                    |_| panic!("server-verified same-account peer prompted"),
                )
                .await
                .unwrap();
            let mut view = incoming.recv().await.unwrap();
            assert!(view.session.next_frame().await.is_some());
            assert!(control.next_frame().await.is_some());
            assert_ne!(view.session.session_id(), control.session_id());
            control.close().await.unwrap();
            assert!(view.session.next_frame().await.is_some());
            cast.stop().await;

            sending_host.stop().await.unwrap();
            receiving_host.stop().await.unwrap();
        }),
    )
    .await
    .unwrap();
}

#[tokio::test]
async fn installed_identity_delivers_registered_casts_to_the_console_once() {
    async fn step<T>(name: &str, future: impl Future<Output = T>) -> T {
        tokio::time::timeout(Duration::from_secs(12), future)
            .await
            .unwrap_or_else(|_| panic!("timed out during {name}"))
    }
    tokio::time::timeout(
        Duration::from_secs(45),
        LocalSet::new().run_until(async {
            let directory = tempfile::tempdir().unwrap();
            let server = kd_server::start(kd_server::Config {
                data_dir: directory.path().join("server"),
                http_listen: "127.0.0.1:0".parse().unwrap(),
                quic_listen: Some("127.0.0.1:0".parse().unwrap()),
                public_url: "http://127.0.0.1:0".into(),
                ..Default::default()
            })
            .await
            .unwrap();
            let desk = |label: &str| {
                Node::new(NodeConfig {
                    data_dir: Some(directory.path().join(label)),
                    device_name: Some(label.into()),
                    server: Some(format!("http://{}", server.http_addr)),
                    server_key: Some(server.public_key().to_bytes()),
                    listen: "127.0.0.1:0".parse().unwrap(),
                    ..Default::default()
                })
                .unwrap()
            };
            let service = desk("Service");
            let app = desk("Console");
            let controller = desk("Controller");
            controller.mark_near_service_managed();
            controller.set_controller_only(true).await.unwrap();
            service.route_near_to_desktop();
            let mut service_host = service
                .host(HostConfig {
                    id: Some("display-service".into()),
                    pattern: true,
                    ..Default::default()
                })
                .await
                .unwrap();
            let target = || Route::Server("display-service".into());
            let sender = sender(&controller);
            let source = sender.sources().unwrap().remove(0);
            let error = sender
                .start(
                    target(),
                    options(source.clone(), false),
                    None,
                    Vec::new(),
                    |_| {},
                )
                .await
                .err()
                .expect("the service has no console");
            assert_eq!(cast::status(&error), Status::AppClosed);

            let mut app_host = app.cast_desktop_listener().await.unwrap();
            let mut incoming = receive(&app);
            let endpoint = kd_core::near::Endpoint::new().unwrap();
            let mut attachment = service.attach_near_desktop(endpoint.key()).unwrap();
            app.set_near_service_identity(Some(service.near_service_identity()));
            let worker_app = app.clone();
            let delivery = tokio::task::spawn_local(async move {
                while let Some(offer) = attachment.next().await {
                    endpoint.adopt(&worker_app, offer).await.unwrap();
                }
            });
            let (code, qr) = app.cast_invite().unwrap();
            let invite = cast::Invite::parse(&qr).unwrap();
            assert_eq!(invite.id, "display-service");
            assert_eq!(
                invite.fingerprint.as_deref(),
                Some(service.fingerprint().as_str())
            );
            let cast = step(
                "cast code authentication",
                sender.start(
                    target(),
                    options(source.clone(), false),
                    Some(&code),
                    Vec::new(),
                    |_| {
                        panic!(
                            "a valid cast code should use the console's verifier without a prompt"
                        );
                    },
                ),
            )
            .await
            .unwrap();
            assert_eq!(cast.peer.id, "display-service");
            assert_eq!(cast.peer.public_key, service.public_key());
            let mut remote = step("console playback setup", incoming.recv())
                .await
                .unwrap()
                .session;
            assert_eq!(remote.peer().public_key, controller.public_key());
            step("code cast video", remote.next_frame())
                .await
                .expect("cast video crossed the service handoff");
            assert_ne!(app.cast_invite().unwrap().0.as_str(), code.as_str());
            let mut receiver_changes = app.cast_changes();
            remote.close().await.unwrap();
            assert_eq!(
                step("code cast cleanup", cast.wait_closed()).await,
                "normal"
            );
            step(
                "console releases the receive slot",
                receiver_changes.changed(),
            )
            .await
            .unwrap();
            let expired = step(
                "expired code across the service handoff",
                sender.start(
                    target(),
                    options(source.clone(), false),
                    Some(&code),
                    invite.generation,
                    |_| {},
                ),
            )
            .await
            .err()
            .unwrap();
            assert_eq!(cast::status(&expired), Status::CodeExpired);
            let wrong = step(
                "wrong code across the service handoff",
                sender.start(
                    target(),
                    options(source.clone(), false),
                    Some(&code),
                    Vec::new(),
                    |_| {},
                ),
            )
            .await
            .err()
            .unwrap();
            assert_eq!(cast::status(&wrong), Status::CodeWrong);

            let (sent, first_sas) =
                confirmed_service_cast(&sender, target(), source.clone(), &mut app_host).await;
            let cast = sent.unwrap();
            let mut remote = step("confirmed cast playback setup", incoming.recv())
                .await
                .unwrap()
                .session;
            step("confirmed cast video", remote.next_frame())
                .await
                .unwrap();
            step("confirmed cast sender stop", cast.stop()).await;
            assert_eq!(
                step("confirmed cast console cleanup", remote.wait_closed()).await,
                "Closed(Normal)"
            );
            let mut rotated_sas = false;
            // A six-digit SAS can collide by chance. Check another handshake if needed.
            for _ in 0..2 {
                let (sent, sas) =
                    confirmed_service_cast(&sender, target(), source.clone(), &mut app_host).await;
                let next = sent.unwrap();
                let mut remote = step("next console playback setup", incoming.recv())
                    .await
                    .unwrap()
                    .session;
                remote.close().await.unwrap();
                assert_eq!(
                    step("next console cast cleanup", next.wait_closed()).await,
                    "normal"
                );
                if sas != first_sas {
                    rotated_sas = true;
                    break;
                }
            }
            assert!(
                rotated_sas,
                "the SAS must be derived from the new handshake"
            );
            delivery.abort();
            let _ = delivery.await;
            app_host.stop().await.unwrap();
            service_host.stop().await.unwrap();
            server.shutdown().await.unwrap();
        }),
    )
    .await
    .unwrap();
}

async fn confirmed_service_cast(
    sender: &Sender,
    target: Route,
    source: Source,
    host: &mut HostHandle,
) -> (kd_core::Result<Outgoing>, String) {
    let (approval, sas) = tokio::sync::oneshot::channel();
    let approval = std::cell::Cell::new(Some(approval));
    tokio::join!(
        sender.start(target, options(source, false), None, Vec::new(), |sas| {
            approval.take().unwrap().send(sas.to_owned()).unwrap();
        }),
        async {
            let offer = incoming_request(host).await;
            assert!(offer.cast.is_some());
            let code = sas.await.unwrap();
            assert_eq!(code, offer.peer.sas);
            assert_eq!(code.len(), 6);
            assert!(code.bytes().all(|byte| byte.is_ascii_digit()));
            assert!(host.approve(offer.request_id, true));
            code
        },
    )
}

#[tokio::test]
async fn cast_send_policy_revokes_live_lan_cast() {
    revoke_live_cast("cast_send").await;
}

#[tokio::test]
async fn cast_receive_policy_revokes_live_lan_cast() {
    revoke_live_cast("cast_receive").await;
}

async fn revoke_live_cast(permission: &str) {
    tokio::time::timeout(
        Duration::from_secs(25),
        LocalSet::new().run_until(async {
            let directory = tempfile::tempdir().unwrap();
            let config = kd_server::Config {
                data_dir: directory.path().join("server"),
                http_listen: "127.0.0.1:0".parse().unwrap(),
                quic_listen: Some("127.0.0.1:0".parse().unwrap()),
                public_url: "http://127.0.0.1:0".into(),
                ..Default::default()
            };
            let password = "local-test-password";
            kd_server::create_admin(&config, "admin".into(), password.into())
                .await
                .unwrap();
            let server = kd_server::start(config).await.unwrap();
            let display = |id: &str| {
                Node::new(NodeConfig {
                    data_dir: Some(directory.path().join(id)),
                    server: Some(format!("http://{}", server.http_addr)),
                    server_key: Some(server.public_key().to_bytes()),
                    listen: "127.0.0.1:0".parse().unwrap(),
                    ..Default::default()
                })
                .unwrap()
            };
            let sender_node = display("sender");
            let receiver_node = display("receiver");
            let settings = |id: &str| HostConfig {
                id: Some(id.into()),
                pattern: true,
                approval: Approval::Auto,
                ..Default::default()
            };
            let mut sender_host = sender_node.host(settings("sender")).await.unwrap();
            let mut receiver_host = receiver_node.host(settings("receiver")).await.unwrap();
            let mut casts = receive(&receiver_node);
            let sender = sender(&sender_node);
            let source = sender.sources().unwrap().remove(0);
            let cast = send_with_approval(
                &sender,
                &receiver_node,
                options(source.clone(), false),
                &mut receiver_host,
                true,
                false,
            )
            .await
            .unwrap();
            let received = casts.recv().await.unwrap();
            assert!(received.wait_for_first_frame().await);

            let _ = rustls::crypto::ring::default_provider().install_default();
            let client = reqwest::Client::builder().no_proxy().build().unwrap();
            let api = format!("http://{}/api/v1", server.http_addr);
            let login = client
                .post(format!("{api}/auth/login"))
                .json(&serde_json::json!({"username":"admin", "password":password}))
                .send()
                .await
                .unwrap()
                .error_for_status()
                .unwrap()
                .json::<serde_json::Value>()
                .await
                .unwrap();
            let token = login["access_token"].as_str().unwrap();
            let global = format!("{api}/policies/global");
            let mut policy = client
                .get(&global)
                .bearer_auth(token)
                .send()
                .await
                .unwrap()
                .error_for_status()
                .unwrap()
                .json::<serde_json::Value>()
                .await
                .unwrap();
            policy["permissions"][permission] = false.into();
            client
                .put(global)
                .bearer_auth(token)
                .json(&policy)
                .send()
                .await
                .unwrap()
                .error_for_status()
                .unwrap();

            assert_eq!(cast.wait_closed().await, "ended_by_policy");
            received.session.wait_closed().await;
            assert_eq!(received.session.close_reason(), Some("ended_by_policy"));
            let blocked = sender
                .start(
                    route(&receiver_node),
                    options(source, false),
                    None,
                    Vec::new(),
                    |_| {
                        panic!("prohibited cast requested user confirmation");
                    },
                )
                .await
                .err()
                .expect("new casts are prohibited");
            assert_eq!(cast::status(&blocked), Status::PolicyDenied);
            sender_host.stop().await.unwrap();
            receiver_host.stop().await.unwrap();
            server.shutdown().await.unwrap();
        }),
    )
    .await
    .unwrap_or_else(|_| panic!("{permission} policy did not revoke the cast"));
}
