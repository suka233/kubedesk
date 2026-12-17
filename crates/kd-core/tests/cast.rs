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
    let waiting = std::cell::Cell::new(false);
    let (result, ()) = tokio::join!(
        sender.start(route(target), options, None, Vec::new(), || waiting
            .set(true)),
        async {
            let offer = incoming_request(host).await;
            let metadata = offer.cast.as_ref().expect("cast approval");
            assert_eq!(metadata.replaces_current, replaces);
            assert!(!metadata.request.source_name.is_empty());
            assert!(host.approve(offer.request_id, approve));
        }
    );
    assert!(waiting.get());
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
                        || {},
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
                    || {},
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
                    || {},
                )
                .await
                .unwrap();
            let mut received = incoming.recv().await.unwrap();
            assert_eq!(cast.screen, received.screen);
            assert_eq!(cast.screen.scale, 2.0);
            assert_eq!(received.session.permissions(), [Permission::View]);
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
                    || {},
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
                    || panic!("trusted peer prompted"),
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
            assert_eq!(trusted.wait_closed().await, "normal");
            replaced.stop().await;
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
                    || {},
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
                    || {},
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
                    || panic!("server-verified same-account peer prompted"),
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
                    || {},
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
                    || {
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
            remote.close().await.unwrap();
            assert_eq!(
                step("code cast cleanup", cast.wait_closed()).await,
                "normal"
            );

            let (sent, ()) = tokio::join!(
                sender.start(target(), options(source, false), None, Vec::new(), || {}),
                async {
                    let offer = step("console confirmation", incoming_request(&mut app_host)).await;
                    assert!(offer.cast.is_some());
                    assert!(app_host.approve(offer.request_id, true));
                },
            );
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
