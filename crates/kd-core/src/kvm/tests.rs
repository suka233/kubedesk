use std::collections::VecDeque;

use kd_input::{DisplayGeometry, HidUsage};
use wire::session_message::Payload;

use super::*;

#[derive(Default)]
struct Inputs {
    point: Option<capture::Point>,
    modifiers: u8,
    slot: Option<u8>,
    captured: bool,
    stops: usize,
    releases: usize,
    permission: Option<capture::Permission>,
    monitoring_requests: usize,
    locked: bool,
    secure: bool,
    #[cfg(feature = "clipboard")]
    clipboard: bool,
    events: VecDeque<capture::Event>,
    injected: Vec<Payload>,
    positions: Vec<layout::Located>,
}

struct Fake {
    inputs: Arc<Mutex<Inputs>>,
    displays: [DisplayGeometry; 1],
}

impl Fake {
    fn new(inputs: Arc<Mutex<Inputs>>) -> Self {
        Self {
            inputs,
            displays: [DisplayGeometry {
                id: 1,
                origin_x: 0.0,
                origin_y: 0.0,
                pixel_width: 100,
                pixel_height: 100,
                scale_factor: 1.0,
            }],
        }
    }
}

impl Desktop for Fake {
    fn advertise_lan(&self) -> bool {
        false
    }
    #[cfg(feature = "clipboard")]
    fn clipboard_enabled(&self) -> bool {
        self.inputs.lock().unwrap().clipboard
    }

    fn status(&self) -> capture::Status {
        let inputs = self.inputs.lock().unwrap();
        capture::Status {
            supported: true,
            permission: inputs.permission.unwrap_or(capture::Permission::Granted),
            secure_input: inputs.secure,
            locked: inputs.locked,
        }
    }

    fn request_input_monitoring(&self) {
        self.inputs.lock().unwrap().monitoring_requests += 1;
    }

    fn cursor(&self) -> Option<capture::Cursor> {
        let inputs = self.inputs.lock().unwrap();
        Some(capture::Cursor {
            point: inputs.point?,
            modifiers: inputs.modifiers,
            switch_slot: inputs.slot,
            dragging: false,
        })
    }

    fn refresh_displays(&mut self) -> bool {
        false
    }
    fn displays(&self) -> &[DisplayGeometry] {
        &self.displays
    }

    fn start(&mut self, _: &str) -> Result<()> {
        self.inputs.lock().unwrap().captured = true;
        Ok(())
    }

    fn stop(&mut self, point: Option<capture::Point>) {
        let mut inputs = self.inputs.lock().unwrap();
        if inputs.captured {
            inputs.captured = false;
            inputs.stops += 1;
            if let Some(point) = point {
                inputs.point = Some(point);
            }
        }
    }

    fn event(&self) -> Option<capture::Event> {
        self.inputs.lock().unwrap().events.pop_front()
    }

    fn place(&mut self, screen: &wire::KvmScreen, point: capture::Point) -> Result<()> {
        self.inputs.lock().unwrap().positions.push(layout::Located {
            display: screen.display_id,
            point,
        });
        Ok(())
    }

    fn inject(&mut self, payload: Payload) -> Result<()> {
        self.inputs.lock().unwrap().injected.push(payload);
        Ok(())
    }

    fn release(&mut self) -> Result<()> {
        self.inputs.lock().unwrap().releases += 1;
        Ok(())
    }
}

struct Device {
    _dir: tempfile::TempDir,
    node: Arc<Node>,
    service: Service,
    input: Arc<Mutex<Inputs>>,
}

#[tokio::test]
async fn service_managed_sharing_waits_for_the_console_and_filters_both_local_ids() {
    let desktop = Device::new("Desktop").await;
    let peer = Device::new("Peer").await;
    let node = &desktop.node;
    node.mark_near_service_managed();
    node.set_near_service_device_id(Some("service-device".into()));
    desktop.wait(|state| state["enabled"] == false).await;
    let error = desktop
        .call(json!({"kind":"setEnabled","on":true}))
        .await
        .unwrap_err();
    assert_eq!(error.code(), "kvmPolicyDenied");

    desktop.see(&peer).await;
    let account = |id| AccountCandidate {
        id,
        name: "Example device".into(),
        platform: "windows".into(),
        online: true,
        same_account: true,
    };
    desktop
        .service
        .set_account_devices(vec![
            account(node.session_id()),
            account("service-device".into()),
            account(peer.node.session_id()),
        ])
        .await;
    let candidates = desktop
        .wait(|state| {
            state["candidates"]
                .as_array()
                .is_some_and(|hints| hints.iter().any(|hint| hint["sameAccount"] == true))
        })
        .await;
    let candidates = candidates["candidates"].as_array().unwrap();
    assert_eq!(candidates.len(), 1);
    assert_eq!(candidates[0]["deviceId"], peer.node.session_id());
}

impl Device {
    async fn new(name: &str) -> Self {
        let dir = tempfile::tempdir().unwrap();
        let node = Node::new(crate::NodeConfig {
            data_dir: Some(dir.path().into()),
            listen: "127.0.0.1:0".parse().unwrap(),
            server: Some(String::new()),
            device_name: Some(name.into()),
            ..Default::default()
        })
        .unwrap();
        Self::with_node(dir, node).await
    }

    async fn with_node(dir: tempfile::TempDir, node: Arc<Node>) -> Self {
        Self::with_owner(dir, node, false).await
    }

    async fn with_owner(dir: tempfile::TempDir, node: Arc<Node>, installed: bool) -> Self {
        let input = Arc::new(Mutex::new(Inputs {
            point: Some(capture::Point { x: 50.0, y: 40.0 }),
            ..Default::default()
        }));
        let fake = Fake::new(input.clone());
        let make_desktop = move || -> Box<dyn Desktop> { Box::new(fake) };
        let service = if installed {
            node.route_near_to_desktop();
            node.start_service_kvm(make_desktop).unwrap()
        } else {
            Service::start(&node, make_desktop).unwrap()
        };
        let device = Self {
            _dir: dir,
            node,
            service,
            input,
        };
        device
            .call(json!({"kind": "setEnabled", "on": true}))
            .await
            .unwrap();
        device
    }

    async fn call(&self, json: Value) -> Result<()> {
        self.service.call(&json.to_string()).await
    }

    fn lan_hint(&self) -> LanDevice {
        LanDevice {
            id: self.node.session_id(),
            name: self.node.name(),
            fingerprint: self.node.fingerprint(),
            addresses: vec![self.node.local_addr().unwrap()],
        }
    }

    async fn see(&self, peer: &Device) {
        self.service
            .commands
            .send(Command::Network(Box::new(Network::Discovered(vec![
                peer.lan_hint(),
            ]))))
            .await
            .unwrap();
        self.wait(|snapshot| {
            snapshot["candidates"].as_array().is_some_and(|hints| {
                hints
                    .iter()
                    .any(|hint| hint["deviceId"] == peer.node.session_id())
            })
        })
        .await;
    }

    async fn wait(&self, condition: impl Fn(&Value) -> bool) -> Value {
        let mut state = self.service.subscribe();
        let diagnostic = state.clone();
        let result = tokio::time::timeout(
            Duration::from_secs(6),
            state.wait_for(|text| {
                serde_json::from_str(text).is_ok_and(|snapshot| condition(&snapshot))
            }),
        )
        .await;
        match result {
            Ok(Ok(snapshot)) => serde_json::from_str(&snapshot).unwrap(),
            Ok(Err(error)) => panic!("{} sharing worker stopped: {error}", self.node.name()),
            Err(error) => panic!(
                "{} state deadline: {error}, last state {}",
                self.node.name(),
                diagnostic.borrow().as_str()
            ),
        }
    }

    async fn role(&self, role: &str) {
        self.wait(|state| state["role"] == role).await;
    }

    fn saved_group(&self) -> wire::KvmGroup {
        let saved = std::fs::read(self.node.data_dir().join("input-sharing.json")).unwrap();
        let saved: Preferences = serde_json::from_slice(&saved).unwrap();
        group::decode(&saved.group).unwrap()
    }

    async fn paired(a: &Device, b: &Device) {
        a.see(b).await;
        let join = a.call(json!({"kind": "invite", "deviceId": b.node.session_id()}));
        let accept = async {
            let state = b
                .wait(|state| !state["invites"].as_array().unwrap().is_empty())
                .await;
            let id = state["invites"][0]["id"].as_u64().unwrap();
            b.call(json!({"kind": "answer", "id": id, "accept": true}))
                .await
                .unwrap();
        };
        let (joined, ()) = tokio::join!(join, accept);
        joined.unwrap();
        for (local, remote) in [(a, b), (b, a)] {
            local
                .wait(|state| {
                    state["members"].as_array().unwrap().iter().any(|member| {
                        member["deviceId"] == remote.node.session_id() && member["direct"] == true
                    })
                })
                .await;
        }
    }

    async fn switch(&self, peer: &Device) {
        self.call(json!({"kind": "switchTo", "deviceId": peer.node.session_id()}))
            .await
            .unwrap();
        self.role("sending").await;
        peer.role("receiving").await;
    }
}

#[tokio::test]
async fn kvm_failed_hello_closes_the_session_and_backs_off_until_a_reset() {
    tokio::task::LocalSet::new()
        .run_until(async {
            let a = Device::new("Desk A").await;
            let b = Device::new("Desk B").await;
            Device::paired(&a, &b).await;
            for device in [&a, &b] {
                device
                    .call(json!({"kind": "setEnabled", "on": false}))
                    .await
                    .unwrap();
            }
            let saved = std::fs::read(a.node.data_dir().join("input-sharing.json")).unwrap();
            let prefs = serde_json::from_slice(&saved).unwrap();
            let group = a.saved_group();
            let local = layout::member(&group, &a.node.public_key())
                .unwrap()
                .clone();
            let mut actor = Actor::new(
                Arc::downgrade(&a.node),
                a.node.data_dir().join("test-sharing.json"),
                Preferences {
                    enabled: true,
                    ..prefs
                },
                local,
                Box::new(Fake::new(a.input.clone())),
                Arc::new(AtomicBool::new(true)),
                watch::channel(String::new()).0,
            );
            let mut events = actor.net_in.take().unwrap();
            let (route, mut links) = mpsc::channel(8);
            *b.node.routes.kvm.lock().unwrap() = Some(route);
            actor.lan = vec![b.lan_hint()];
            let key = b.node.public_key();
            let mut now = Instant::now();
            let failed = async |actor: &mut Actor,
                                events: &mut mpsc::Receiver<Network>,
                                links: &mut mpsc::Receiver<QuicLink>| {
                let (event, ()) =
                    tokio::join!(next_network(events), reject_kvm_hello(&b.node, links));
                let Network::Failed { error, .. } = &event else {
                    panic!("expected the dial to fail during hello");
                };
                assert!(matches!(error, Error::Unsupported), "{error:?}");
                actor.network(event);
            };

            // Steer the scheduler clock while exchanging real messages on loopback.
            for seconds in [5, 10, 20, 40, 80, 160, 300, 300] {
                actor.discover(now);
                failed(&mut actor, &mut events, &mut links).await;
                now += Duration::from_secs(seconds);
                actor.discover(now - Duration::from_millis(1));
                assert!(
                    actor.connecting.is_empty(),
                    "redial before {seconds} seconds"
                );
            }

            actor.network(Network::Discovered(vec![b.lan_hint()]));
            assert!(actor.connecting.is_empty());
            actor.network(Network::Discovered(Vec::new()));
            actor.network(Network::Discovered(vec![b.lan_hint()]));
            failed(&mut actor, &mut events, &mut links).await;

            assert!(actor.redials.contains_key(&key));
            actor.set_enabled(true).unwrap();
            assert!(actor.redials.is_empty());
            actor.discover(now);
            failed(&mut actor, &mut events, &mut links).await;

            let mut invite_hint = b.lan_hint();
            invite_hint.id = "another-device".into();
            actor.lan.push(invite_hint);
            let (reply, invited) = oneshot::channel();
            actor.invite("another-device".into(), reply);
            assert!(actor.redials.is_empty());
            failed(&mut actor, &mut events, &mut links).await;
            assert!(matches!(invited.await.unwrap(), Err(Error::Unsupported)));

            actor.discover(now);
            let (event, session) = tokio::time::timeout(Duration::from_secs(5), async {
                tokio::join!(next_network(&mut events), async {
                    let session = link::accept_address(&b.node, links.recv().await.unwrap())
                        .await
                        .unwrap();
                    link::exchange_hello(&b.node, session, None)
                        .await
                        .unwrap()
                        .0
                })
            })
            .await
            .unwrap();
            actor.network(event);
            assert!(actor.redials.contains_key(&key));
            let profile = layout::member(&group, &key).unwrap().clone();
            for action in [
                wire::kvm_packet::Action::Pair(wire::KvmPair {
                    member: Some(profile),
                    ..Default::default()
                }),
                wire::kvm_packet::Action::Group(group),
            ] {
                session
                    .control_sender()
                    .send_wait(crate::race::message(Payload::Kvm(link::packet(0, action))))
                    .await
                    .unwrap();
                actor.network(next_network(&mut events).await);
            }
            assert!(actor.transfer_peer(key).is_some());
            assert!(!actor.redials.contains_key(&key));
            link::close(&session).await;
            actor.network(next_network(&mut events).await);

            actor.discover(now);
            failed(&mut actor, &mut events, &mut links).await;
            assert!(actor.redials.contains_key(&key));
            let edits = actor
                .group
                .as_ref()
                .unwrap()
                .members
                .iter()
                .flat_map(|member| {
                    member.screens.iter().map(|screen| ScreenEdit {
                        device_id: member.device_id.clone(),
                        display_id: screen.display_id.to_string(),
                        width: screen.width,
                        height: screen.height,
                        x: screen.x + 1.0,
                        y: screen.y,
                    })
                })
                .collect();
            actor.set_layout(edits).unwrap();
            assert!(actor.redials.contains_key(&key));
            actor.remove(key).unwrap();
            assert!(actor.redials.is_empty());
        })
        .await;
}

async fn next_network(events: &mut mpsc::Receiver<Network>) -> Network {
    tokio::time::timeout(Duration::from_secs(5), events.recv())
        .await
        .unwrap()
        .unwrap()
}

async fn reject_kvm_hello(node: &Node, links: &mut mpsc::Receiver<QuicLink>) {
    tokio::time::timeout(Duration::from_secs(5), async {
        let session = link::accept_address(node, links.recv().await.unwrap()).await.unwrap();
        let hello = session.recv_control().await.unwrap().payload;
        assert!(matches!(hello, Some(Payload::Hello(hello)) if hello.kvm));
        session.control_sender().send_wait(crate::race::message(Payload::Hello(wire::Hello {
            protocol_version: kd_proto::PROTOCOL_VERSION,
            capabilities: Some(wire::Capabilities {
                channels: vec![wire::ChannelKind::Control as i32],
                ..Default::default()
            }),
            ..Default::default()
        }))).await.unwrap();
        let close = session.recv_control().await.unwrap().payload;
        assert!(matches!(close, Some(Payload::Close(close)) if close.reason() == wire::CloseReason::Normal));
        session.shutdown().await;
    }).await.unwrap();
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn revoked_kvm_policy_returns_local_control_and_blocks_new_operations() {
    let a = Device::new("Desk A").await;
    let b = Device::new("Desk B").await;
    Device::paired(&a, &b).await;
    a.switch(&b).await;
    assert!(a.input.lock().unwrap().captured);

    a.node.cast_policy.send_modify(|policy| policy.kvm = false);
    tokio::time::timeout(Duration::from_secs(2), async {
        a.wait(|state| state["enabled"] == false && state["role"] == "idle")
            .await;
        b.role("idle").await;
    })
    .await
    .expect("policy revocation should release both input devices");
    assert!(!a.input.lock().unwrap().captured);
    assert!(b.input.lock().unwrap().releases > 0);
    for kind in ["invite", "switchTo"] {
        assert!(matches!(
            a.call(json!({"kind": kind, "deviceId": b.node.session_id()}))
                .await,
            Err(Error::PolicyDenied)
        ));
    }
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn kvm_loopback_edge_motion_key_return_and_disconnect() {
    let a = Device::new("Desk A").await;
    let b = Device::new("Desk B").await;
    Device::paired(&a, &b).await;
    a.call(json!({"kind":"setRequireModifier","on":true}))
        .await
        .unwrap();
    a.input.lock().unwrap().point = Some(capture::Point { x: 99.0, y: 40.0 });
    tokio::time::sleep(Duration::from_millis(240)).await;
    assert!(!a.input.lock().unwrap().captured, "Shift is required");

    a.input.lock().unwrap().modifiers = 2;
    tokio::time::sleep(Duration::from_millis(90)).await;
    assert!(
        !a.input.lock().unwrap().captured,
        "crossing waits out the dwell interval"
    );
    a.role("sending").await;
    b.role("receiving").await;
    {
        let mut input = a.input.lock().unwrap();
        input
            .events
            .push_back(capture::Event::Motion { dx: 20, dy: 5 });
        input.events.push_back(capture::Event::Key {
            usage: HidUsage::keyboard(4),
            down: true,
            modifiers: 2,
            scan_code: 30,
            virtual_key: 65,
            character: Some('A'),
        });
    }
    tokio::time::timeout(Duration::from_secs(2), async {
        loop {
            if b.input.lock().unwrap().injected.iter().any(|event| {
                matches!(event, Payload::KeyEvent(key) if key.usage_code == 0x0007_0004 && key.state() == wire::KeyState::Down)
            }) { break }
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
    }).await.unwrap();
    assert!(
        b.input
            .lock()
            .unwrap()
            .positions
            .iter()
            .any(|p| p.point.x == 123.0 && p.point.y == 45.0)
    );

    tokio::time::sleep(Duration::from_millis(200)).await;
    a.input
        .lock()
        .unwrap()
        .events
        .push_back(capture::Event::Motion { dx: -50, dy: 0 });
    a.role("idle").await;
    b.role("idle").await;
    assert_eq!(
        a.input.lock().unwrap().point,
        Some(capture::Point { x: 95.0, y: 45.0 })
    );
    assert!(b.input.lock().unwrap().releases >= 2);

    a.switch(&b).await;
    a.service.commands.send(Command::CutLinks).await.unwrap();
    tokio::time::timeout(Duration::from_millis(1600), async {
        b.role("idle").await;
        a.role("idle").await;
    })
    .await
    .expect("transport loss releases before the heartbeat deadline");
    assert!(!a.input.lock().unwrap().captured);
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn kvm_loopback_edge_rearms_only_after_leaving() {
    let a = Device::new("Desk A").await;
    let b = Device::new("Desk B").await;
    Device::paired(&a, &b).await;
    let edge = Some(capture::Point { x: 99.0, y: 40.0 });
    a.input.lock().unwrap().point = edge;

    for reason in [capture::Release::CaptureLost, capture::Release::Hotkey] {
        a.role("sending").await;
        b.role("receiving").await;
        a.input
            .lock()
            .unwrap()
            .events
            .push_back(capture::Event::Released(reason));
        a.role("idle").await;
        b.role("idle").await;
        let entries = b.input.lock().unwrap().positions.len();
        tokio::time::sleep(Duration::from_millis(700)).await;
        assert!(!a.input.lock().unwrap().captured);
        assert_eq!(b.input.lock().unwrap().positions.len(), entries);

        a.input.lock().unwrap().point = Some(capture::Point { x: 50.0, y: 40.0 });
        tokio::time::sleep(SAFETY_INTERVAL).await;
        a.input.lock().unwrap().point = edge;
        tokio::time::sleep(Duration::from_millis(90)).await;
        assert!(
            !a.input.lock().unwrap().captured,
            "returning to the edge requires a fresh dwell"
        );
    }

    a.role("sending").await;
    b.role("receiving").await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn kvm_loopback_secure_input_blocks_switching() {
    let a = Device::new("Desk A").await;
    let b = Device::new("Desk B").await;
    Device::paired(&a, &b).await;
    a.input.lock().unwrap().secure = true;
    a.wait(|state| state["secureInputActive"] == true).await;

    a.input.lock().unwrap().point = Some(capture::Point { x: 99.0, y: 40.0 });
    tokio::time::sleep(Duration::from_millis(300)).await;
    assert!(!a.input.lock().unwrap().captured);
    assert!(b.input.lock().unwrap().positions.is_empty());

    let result = b
        .call(json!({"kind":"switchTo","deviceId":a.node.session_id()}))
        .await;
    assert!(matches!(result, Err(Error::Rejected)));
    assert!(a.input.lock().unwrap().positions.is_empty());

    a.input.lock().unwrap().secure = false;
    a.role("sending").await;
    b.role("receiving").await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn kvm_loopback_rejected_switch_requires_leaving_the_edge() {
    let a = Device::new("Desk A").await;
    let b = Device::new("Desk B").await;
    Device::paired(&a, &b).await;
    b.input.lock().unwrap().secure = true;
    let edge = Some(capture::Point { x: 99.0, y: 40.0 });
    a.input.lock().unwrap().point = edge;
    let result = a
        .call(json!({"kind":"switchTo","deviceId":b.node.session_id()}))
        .await;
    assert!(matches!(result, Err(Error::Rejected)));

    b.input.lock().unwrap().secure = false;
    tokio::time::sleep(Duration::from_millis(700)).await;
    assert!(!a.input.lock().unwrap().captured);
    assert!(b.input.lock().unwrap().positions.is_empty());

    a.input.lock().unwrap().point = Some(capture::Point { x: 50.0, y: 40.0 });
    tokio::time::sleep(SAFETY_INTERVAL).await;
    a.input.lock().unwrap().point = edge;
    a.role("sending").await;
    b.role("receiving").await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn kvm_loopback_heartbeat_loss_explicit_release_and_safety_events() {
    let a = Device::new("Desk A").await;
    let b = Device::new("Desk B").await;
    Device::paired(&a, &b).await;

    a.switch(&b).await;
    a.call(json!({"kind":"switchTo","deviceId":null}))
        .await
        .unwrap();
    a.role("idle").await;
    b.role("idle").await;

    for reason in [
        capture::Release::Hotkey,
        capture::Release::Desktop,
        capture::Release::CaptureLost,
    ] {
        a.switch(&b).await;
        a.input
            .lock()
            .unwrap()
            .events
            .push_back(capture::Event::Released(reason));
        a.role("idle").await;
        b.role("idle").await;
        assert!(!a.input.lock().unwrap().captured);
    }

    a.switch(&b).await;
    b.input.lock().unwrap().locked = true;
    a.role("idle").await;
    b.role("idle").await;
    b.input.lock().unwrap().locked = false;
    tokio::time::sleep(SAFETY_INTERVAL).await;

    a.switch(&b).await;
    a.input.lock().unwrap().secure = true;
    a.role("idle").await;
    b.role("idle").await;
    a.input.lock().unwrap().secure = false;

    a.switch(&b).await;
    a.service
        .commands
        .send(Command::SilenceHeartbeats)
        .await
        .unwrap();
    b.service
        .commands
        .send(Command::SilenceHeartbeats)
        .await
        .unwrap();
    tokio::time::sleep(Duration::from_millis(700)).await;
    assert!(a.input.lock().unwrap().captured);
    tokio::time::timeout(Duration::from_millis(2000), async {
        a.role("idle").await;
        b.role("idle").await;
    })
    .await
    .expect("expiry releases both desktops");
    assert!(!a.input.lock().unwrap().captured);
}

const SAFETY_INTERVAL: Duration = Duration::from_millis(100);

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn kvm_loopback_without_input_monitoring_can_join_and_receive() {
    let source = Device::new("Source").await;
    let receiver = Device::new("Receiver").await;
    assert_eq!(source.input.lock().unwrap().monitoring_requests, 0);
    receiver
        .call(json!({"kind": "setEnabled", "on": false}))
        .await
        .unwrap();
    receiver.input.lock().unwrap().permission = Some(capture::Permission::NeedInputMonitoring);
    receiver
        .call(json!({"kind": "setEnabled", "on": true}))
        .await
        .unwrap();
    let snapshots = receiver.service.subscribe();
    let state: Value = serde_json::from_str(&snapshots.borrow()).unwrap();
    assert_eq!(state["enabled"], true);
    assert_eq!(state["permission"], "needInputMonitoring");
    assert_eq!(receiver.input.lock().unwrap().monitoring_requests, 1);

    Device::paired(&source, &receiver).await;
    source.switch(&receiver).await;
    assert_eq!(receiver.input.lock().unwrap().positions.len(), 1);
    source
        .input
        .lock()
        .unwrap()
        .events
        .push_back(capture::Event::Key {
            usage: HidUsage::keyboard(4),
            down: true,
            modifiers: 0,
            scan_code: 30,
            virtual_key: 65,
            character: Some('a'),
        });
    tokio::time::timeout(Duration::from_secs(2), async {
        while !receiver
            .input
            .lock()
            .unwrap()
            .injected
            .iter()
            .any(|event| matches!(event, Payload::KeyEvent(key) if key.usage_code == 0x0007_0004))
        {
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
    })
    .await
    .expect("the receiving desktop should be able to inject keys without Input Monitoring");
    source
        .call(json!({"kind": "switchTo", "deviceId": null}))
        .await
        .unwrap();
    receiver.role("idle").await;
    let result = receiver
        .call(json!({"kind": "switchTo", "deviceId": source.node.session_id()}))
        .await;
    assert!(matches!(result, Err(Error::PermissionMissing)));
    assert!(!receiver.input.lock().unwrap().captured);
    assert_eq!(receiver.input.lock().unwrap().monitoring_requests, 1);

    receiver.input.lock().unwrap().permission = Some(capture::Permission::Granted);
    receiver
        .wait(|state| state["permission"] == "granted")
        .await;
    receiver.switch(&source).await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn kvm_loopback_reports_permission_and_desktop_failures_to_the_inviter() {
    let a = Device::new("Desk A").await;
    let b = Device::new("Desk B").await;
    a.see(&b).await;
    let invite = || a.call(json!({"kind": "invite", "deviceId": b.node.session_id()}));

    b.input.lock().unwrap().permission = Some(capture::Permission::NeedAccessibility);
    let error = tokio::time::timeout(Duration::from_secs(6), invite())
        .await
        .unwrap()
        .unwrap_err();
    assert_eq!(error.code(), "kvmAccessibilityMissing");

    b.input.lock().unwrap().permission = Some(capture::Permission::Granted);
    let accept_after_lock = async {
        let state = b.wait(|state| state["invites"][0]["id"].is_u64()).await;
        let id = state["invites"][0]["id"].as_u64().unwrap();
        b.input.lock().unwrap().locked = true;
        let error = b
            .call(json!({"kind": "answer", "id": id, "accept": true}))
            .await
            .unwrap_err();
        assert_eq!(error.code(), "kvmDesktopUnavailable");
    };
    let (result, ()) = tokio::time::timeout(Duration::from_secs(6), async {
        tokio::join!(invite(), accept_after_lock)
    })
    .await
    .unwrap();
    assert_eq!(result.unwrap_err().code(), "kvmDesktopUnavailable");
    b.wait(|state| state["invites"].as_array().unwrap().is_empty() && state["enabled"] == true)
        .await;
    b.input.lock().unwrap().locked = false;
    Device::paired(&a, &b).await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn kvm_loopback_decline_layout_sync_and_exit() {
    let a = Device::new("Desk A").await;
    let b = Device::new("Desk B").await;
    a.see(&b).await;
    let invite = a.call(json!({"kind": "invite", "deviceId": b.node.session_id()}));
    let decline = async {
        let pending = b
            .wait(|state| !state["invites"].as_array().unwrap().is_empty())
            .await;
        let id = pending["invites"][0]["id"].as_u64().unwrap();
        b.call(json!({"kind":"answer","id":id,"accept":false}))
            .await
            .unwrap();
    };
    let (result, ()) = tokio::join!(invite, decline);
    assert_eq!(result.unwrap_err().code(), "kvmInviteDeclined");
    assert_eq!(
        a.wait(|_| true).await["members"].as_array().unwrap().len(),
        1
    );

    Device::paired(&a, &b).await;
    b.call(json!({"kind": "setLayout", "screens": [
        {"deviceId": a.node.session_id(), "displayId": "1", "width": 100, "height": 100, "x": 0.0, "y": 0.0},
        {"deviceId": b.node.session_id(), "displayId": "1", "width": 100, "height": 100, "x": -100.0, "y": 0.0}
    ]})).await.unwrap();
    a.wait(|snapshot| {
        snapshot["members"]
            .as_array()
            .unwrap()
            .iter()
            .any(|member| {
                member["deviceId"] == b.node.session_id() && member["screens"][0]["x"] == -100.0
            })
    })
    .await;
    a.switch(&b).await;
    b.call(json!({"kind": "leaveGroup"})).await.unwrap();
    a.wait(|snapshot| {
        snapshot["members"].as_array().unwrap().len() == 1 && snapshot["role"] == "idle"
    })
    .await;
    b.role("idle").await;
    assert!(!a.input.lock().unwrap().captured);
    assert!(matches!(
        a.call(json!({"kind":"switchTo","deviceId": b.node.session_id()}))
            .await,
        Err(Error::Invalid)
    ));
}

#[tokio::test]
async fn kvm_rejoin_from_a_solo_group() {
    let invitee = Device::new("Desk A").await;
    let inviter = Device::new("Desk B").await;
    Device::paired(&invitee, &inviter).await;
    let old_group = invitee.saved_group().id;

    invitee
        .call(json!({"kind": "removeMember", "deviceId": inviter.node.session_id()}))
        .await
        .unwrap();
    inviter
        .wait(|state| state["members"].as_array().unwrap().len() == 1)
        .await;
    let solo = invitee.saved_group();
    assert_eq!(solo.id, old_group);
    assert_eq!(solo.members.len(), 1);

    Device::paired(&inviter, &invitee).await;
    assert_eq!(invitee.saved_group().id, inviter.saved_group().id);
    assert_ne!(invitee.saved_group().id, old_group);
}

#[tokio::test]
async fn kvm_rejoin_after_move_to_service_replaces_group_and_notifies_members() {
    let original = Device::new("Original desk").await;
    let invitee = Device::new("Desk A").await;
    let first = Device::new("Desk B").await;
    let second = Device::new("Desk C").await;
    Device::paired(&original, &invitee).await;
    Device::paired(&invitee, &first).await;
    Device::paired(&invitee, &second).await;
    let old_group = invitee.saved_group();
    assert_eq!(old_group.members.len(), layout::MAX_MEMBERS);
    let device_id = original.node.session_id();
    let original_key = original.node.public_key();
    drop(original);

    let dir = tempfile::tempdir().unwrap();
    let server = "http://127.0.0.1:0";
    let node = Node::new(crate::NodeConfig {
        data_dir: Some(dir.path().into()),
        listen: "127.0.0.1:0".parse().unwrap(),
        server: Some(server.into()),
        device_name: Some("Installed desk".into()),
        ..Default::default()
    })
    .unwrap();
    node.state
        .update(|settings| {
            settings
                .registrations
                .insert(server.into(), device_id.clone());
        })
        .unwrap();
    let inviter = Device::with_owner(dir, node, true).await;
    assert_eq!(inviter.node.session_id(), device_id);
    assert_ne!(inviter.node.public_key(), original_key);

    inviter.see(&invitee).await;
    let invite = inviter.call(json!({"kind": "invite", "deviceId": invitee.node.session_id()}));
    let confirm = async {
        let pending = invitee
            .wait(|state| state["invites"][0]["id"].is_u64())
            .await;
        assert_eq!(pending["invites"][0]["fromId"], device_id);
        assert_eq!(invitee.saved_group().id, old_group.id);
        invitee
            .call(json!({"kind": "answer", "id": pending["invites"][0]["id"], "accept": true}))
            .await
            .unwrap();
    };
    let (result, ()) = tokio::join!(invite, confirm);
    result.unwrap();
    invitee
        .wait(|state| state["members"].as_array().unwrap().len() == 2)
        .await;
    assert_eq!(invitee.saved_group().id, inviter.saved_group().id);
    assert_ne!(invitee.saved_group().id, old_group.id);

    for remaining in [&first, &second] {
        remaining
            .wait(|state| {
                state["members"]
                    .as_array()
                    .unwrap()
                    .iter()
                    .all(|member| member["deviceId"] != invitee.node.session_id())
            })
            .await;
        let group = remaining.saved_group();
        assert_eq!(group.id, old_group.id);
        assert!(
            group
                .removed_keys
                .contains(&invitee.node.public_key().to_vec())
        );
    }
}

#[tokio::test]
async fn kvm_rejoin_accepts_a_new_group_from_an_existing_key() {
    let inviter = Device::new("Desk A").await;
    let invitee = Device::new("Desk B").await;
    Device::paired(&inviter, &invitee).await;
    let old_group = invitee.saved_group().id;

    inviter
        .call(json!({"kind": "setEnabled", "on": false}))
        .await
        .unwrap();
    invitee
        .wait(|state| {
            state["members"].as_array().unwrap().iter().any(|member| {
                member["deviceId"] == inviter.node.session_id() && member["direct"] == false
            })
        })
        .await;
    let Device {
        _dir: dir,
        node,
        service,
        ..
    } = inviter;
    drop(service);
    std::fs::remove_file(dir.path().join("input-sharing.json")).unwrap();
    let restarted = Device::with_node(dir, node).await;

    Device::paired(&restarted, &invitee).await;
    assert_eq!(invitee.saved_group().id, restarted.saved_group().id);
    assert_ne!(invitee.saved_group().id, old_group);
}

#[tokio::test]
async fn kvm_rejoin_refuses_an_inviter_outside_the_current_group() {
    let invitee = Device::new("Desk A").await;
    let member = Device::new("Desk B").await;
    let inviter = Device::new("Desk C").await;
    Device::paired(&invitee, &member).await;
    let old_group = invitee.saved_group();

    inviter.see(&invitee).await;
    let invitation = inviter.call(json!({"kind": "invite", "deviceId": invitee.node.session_id()}));
    let result = tokio::time::timeout(Duration::from_secs(6), invitation)
        .await
        .unwrap();
    assert!(matches!(result, Err(Error::AlreadyGrouped)));
    assert_eq!(invitee.saved_group(), old_group);
}

#[test]
fn kvm_swap_preserves_key_edges_and_translated_characters() {
    let key = wire::KeyEvent {
        usage_code: 0x07_00e4,
        state: wire::KeyState::Up as i32,
        modifiers: 0x18,
        mode: wire::KeyMode::Mapped as i32,
        character: None,
    };
    let swapped = desktop::swap_modifiers(key.clone());
    assert_eq!(swapped.usage_code, 0x07_00e7);
    assert_eq!(swapped.modifiers, 0x81);
    assert_eq!(swapped.state(), wire::KeyState::Up);
    assert_eq!(desktop::swap_modifiers(swapped), key);
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn kvm_three_members_verify_a_delegated_admission_and_layout() {
    let a = Device::new("Desk A").await;
    let b = Device::new("Desk B").await;
    let c = Device::new("Desk C").await;
    Device::paired(&a, &b).await;
    Device::paired(&b, &c).await;
    let a_roster = a
        .wait(|snapshot| snapshot["members"].as_array().unwrap().len() == 3)
        .await;
    assert!(
        a_roster["members"]
            .as_array()
            .unwrap()
            .iter()
            .any(|member| member["deviceId"] == c.node.session_id())
    );
    let saved = std::fs::read(a.node.data_dir().join("input-sharing.json")).unwrap();
    let saved: Preferences = serde_json::from_slice(&saved).unwrap();
    let mut roster = group::decode(&saved.group).unwrap();
    assert_eq!(roster.admissions.len(), 2);
    roster.admissions[1].join_signature[0] ^= 1;
    let mut encoded = bytes::BytesMut::new();
    kd_proto::framing::encode_message(&roster, &mut encoded).unwrap();
    assert!(
        group::decode(&encoded).is_none(),
        "an altered approval cannot admit a member"
    );

    b.call(json!({"kind":"setLayout","screens": [
        {"deviceId":a.node.session_id(),"displayId":"1","width":100,"height":100,"x":0.0,"y":0.0},
        {"deviceId":b.node.session_id(),"displayId":"1","width":100,"height":100,"x":100.0,"y":20.0},
        {"deviceId":c.node.session_id(),"displayId":"1","width":100,"height":100,"x":200.0,"y":40.0},
    ]})).await.unwrap();
    for local in [&a, &c] {
        local
            .wait(|state| {
                state["members"].as_array().unwrap().iter().any(|member| {
                    member["deviceId"] == c.node.session_id() && member["screens"][0]["y"] == 40.0
                })
            })
            .await;
    }
    b.call(json!({"kind":"removeMember","deviceId": c.node.session_id()}))
        .await
        .unwrap();
    a.wait(|state| state["members"].as_array().unwrap().len() == 2)
        .await;
    c.wait(|state| state["members"].as_array().unwrap().len() == 1)
        .await;
}

#[cfg(all(feature = "clipboard", feature = "files"))]
mod clipboard_tests {
    use super::*;
    use kd_clipboard::{
        Clipboard, ClipboardContent, ClipboardEvents, ClipboardSnapshot, FileContentProvider,
        FileDescriptor,
    };
    use std::io::{self, Read};

    struct Bytes;

    impl FileContentProvider for Bytes {
        fn open(&self, index: usize) -> io::Result<Box<dyn Read + Send>> {
            assert_eq!(index, 0);
            Ok(Box::new(io::Cursor::new(b"clipboard file".to_vec())))
        }
    }

    type Deferred = (Vec<FileDescriptor>, Arc<dyn FileContentProvider>);

    #[derive(Default)]
    struct ClipboardDouble {
        copied: Mutex<Option<ClipboardContent>>,
        pasted: Mutex<Option<ClipboardContent>>,
        deferred: Mutex<Option<Deferred>>,
    }

    impl Clipboard for ClipboardDouble {
        fn read(&self) -> kd_clipboard::Result<ClipboardSnapshot> {
            Ok(ClipboardSnapshot {
                sequence: 1,
                contents: self.copied.lock().unwrap().clone().into_iter().collect(),
                file_provider: Some(Arc::new(Bytes)),
            })
        }
        fn write_text(&self, text: &str) -> kd_clipboard::Result<()> {
            *self.pasted.lock().unwrap() = Some(ClipboardContent::Text(text.into()));
            Ok(())
        }
        fn write_html(&self, html: &str, alt_text: &str) -> kd_clipboard::Result<()> {
            *self.pasted.lock().unwrap() = Some(ClipboardContent::Html {
                html: html.into(),
                alt_text: alt_text.into(),
            });
            Ok(())
        }
        fn write_image(&self, bytes: &[u8]) -> kd_clipboard::Result<()> {
            *self.pasted.lock().unwrap() = Some(ClipboardContent::Image(bytes.to_vec()));
            Ok(())
        }
        fn write_files_deferred(
            &self,
            entries: Vec<FileDescriptor>,
            source: Arc<dyn FileContentProvider>,
        ) -> kd_clipboard::Result<()> {
            *self.deferred.lock().unwrap() = Some((entries, source));
            Ok(())
        }
        fn watch(&self) -> kd_clipboard::Result<ClipboardEvents> {
            Err(kd_clipboard::Error::Unsupported)
        }
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn kvm_clipboard_is_one_snapshot_and_deferred_files_remain_pastable() {
        let a = Device::new("Desk A").await;
        let b = Device::new("Desk B").await;
        let source = Arc::new(ClipboardDouble::default());
        let target = Arc::new(ClipboardDouble::default());
        for (desk, board) in [(&a, source.clone()), (&b, target.clone())] {
            desk.service
                .commands
                .send(Command::TestClipboard(board))
                .await
                .unwrap();
            desk.input.lock().unwrap().clipboard = true;
        }
        Device::paired(&a, &b).await;

        *source.copied.lock().unwrap() = Some(ClipboardContent::Text("first copy".into()));
        a.switch(&b).await;
        tokio::time::timeout(Duration::from_secs(2), async {
            while target.pasted.lock().unwrap().is_none() {
                tokio::time::sleep(Duration::from_millis(10)).await;
            }
        })
        .await
        .unwrap();
        *source.copied.lock().unwrap() = Some(ClipboardContent::Text("second copy".into()));
        tokio::time::sleep(Duration::from_millis(100)).await;
        assert_eq!(
            *target.pasted.lock().unwrap(),
            Some(ClipboardContent::Text("first copy".into()))
        );
        a.call(json!({"kind":"switchTo","deviceId":null}))
            .await
            .unwrap();
        b.role("idle").await;

        *source.copied.lock().unwrap() = Some(ClipboardContent::Files(vec![FileDescriptor {
            path: "example.txt".into(),
            size: 14,
            modified_unix_ms: None,
            is_directory: false,
        }]));
        a.switch(&b).await;
        let (entries, provider) = tokio::time::timeout(Duration::from_secs(2), async {
            loop {
                if let Some(result) = target.deferred.lock().unwrap().take() {
                    break result;
                }
                tokio::time::sleep(Duration::from_millis(10)).await;
            }
        })
        .await
        .unwrap();
        assert_eq!(entries[0].path, "example.txt");
        a.call(json!({"kind":"switchTo","deviceId":null}))
            .await
            .unwrap();
        b.role("idle").await;
        let copy = provider.clone();
        let data = tokio::task::spawn_blocking(move || {
            let mut output = Vec::new();
            copy.open(0).unwrap().read_to_end(&mut output).unwrap();
            output
        })
        .await
        .unwrap();
        assert_eq!(data, b"clipboard file");

        b.call(json!({"kind":"leaveGroup"})).await.unwrap();
        assert!(provider.open(0).is_err());
    }
}

#[tokio::test]
async fn kvm_registered_pairing_uses_the_direct_path_and_owned_device_consent() {
    registered_pairing(false).await;
}

#[tokio::test]
async fn service_kvm_pairs_without_a_panel_and_requires_consent_for_panel_hints() {
    registered_pairing(true).await;
}

#[tokio::test]
async fn kvm_registered_hello_failure_ends_the_server_session() {
    use axum::{
        body::{Body, to_bytes},
        extract::ConnectInfo,
        http::Request,
    };
    use tower::ServiceExt;

    const TOKEN: &str = "example-platform-token";
    tokio::time::timeout(
        Duration::from_secs(20),
        tokio::task::LocalSet::new().run_until(async {
            let directory = tempfile::tempdir().unwrap();
            let token = directory.path().join("platform-token");
            std::fs::write(&token, TOKEN).unwrap();
            let server = kd_server::start(kd_server::Config {
                data_dir: directory.path().join("server"),
                http_listen: "127.0.0.1:0".parse().unwrap(),
                quic_listen: Some("127.0.0.1:0".parse().unwrap()),
                public_url: "http://127.0.0.1:0".into(),
                platform_token_file: Some(token),
                ..Default::default()
            })
            .await
            .unwrap();
            let open = |path| {
                Node::new(crate::NodeConfig {
                    data_dir: Some(path),
                    listen: "127.0.0.1:0".parse().unwrap(),
                    server: Some(format!("http://{}", server.http_addr)),
                    server_key: Some(server.public_key().to_bytes()),
                    ..Default::default()
                })
                .unwrap()
            };
            let host_node = open(directory.path().join("host"));
            let mut host = host_node
                .host(crate::HostConfig {
                    id: Some("desk-host".into()),
                    pattern: true,
                    ..Default::default()
                })
                .await
                .unwrap();
            // The host accepts registered direct sessions but has no running KVM service.
            let controller_dir = tempfile::tempdir().unwrap();
            let controller_node = open(controller_dir.path().to_owned());
            let controller = Device::with_node(controller_dir, controller_node).await;
            controller
                .service
                .set_account_devices(vec![AccountCandidate {
                    id: host_node.session_id(),
                    name: host_node.name(),
                    platform: "macos".into(),
                    online: true,
                    same_account: false,
                }])
                .await;
            let result = controller
                .call(json!({"kind": "invite", "deviceId": host_node.session_id()}))
                .await;
            assert!(matches!(result, Err(Error::Unsupported)), "{result:?}");

            let router = server.router();
            loop {
                let mut request = Request::builder()
                    .uri("/api/platform/sessions?active=false")
                    .header("Authorization", format!("Bearer {TOKEN}"))
                    .body(Body::empty())
                    .unwrap();
                request.extensions_mut().insert(ConnectInfo(
                    "127.0.0.1:12345".parse::<std::net::SocketAddr>().unwrap(),
                ));
                let response = router.clone().oneshot(request).await.unwrap();
                assert_eq!(response.status(), 200);
                let body = to_bytes(response.into_body(), 128 * 1024).await.unwrap();
                let sessions: Value = serde_json::from_slice(&body).unwrap();
                if let Some(session) = sessions["items"].as_array().unwrap().first() {
                    assert_eq!(session["confirmed"], true);
                    assert_eq!(session["device_id"], host_node.session_id());
                    assert_eq!(session["path"], "direct");
                    assert!(!session["ended_at"].is_null());
                    break;
                }
                tokio::time::sleep(Duration::from_millis(10)).await;
            }
            host.stop().await.unwrap();
            server.shutdown().await.unwrap();
        }),
    )
    .await
    .unwrap();
}

async fn registered_pairing(service_owned: bool) {
    tokio::task::LocalSet::new()
        .run_until(async {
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
            let open = |name: &str| {
                let dir = tempfile::tempdir().unwrap();
                let node = Node::new(crate::NodeConfig {
                    data_dir: Some(dir.path().into()),
                    device_name: Some(name.into()),
                    server: Some(format!("http://{}", server.http_addr)),
                    server_key: Some(server.public_key().to_bytes()),
                    ..Default::default()
                })
                .unwrap();
                (dir, node)
            };
            let (a_dir, a_node) = open("Desk A");
            let (b_dir, b_node) = open("Desk B");
            let mut a_host = a_node
                .host(crate::HostConfig {
                    id: Some("desk-a".into()),
                    pattern: true,
                    ..Default::default()
                })
                .await
                .unwrap();
            let mut b_host = b_node
                .host(crate::HostConfig {
                    id: Some("desk-b".into()),
                    pattern: true,
                    ..Default::default()
                })
                .await
                .unwrap();
            let a = Device::with_node(a_dir, a_node).await;
            let b = Device::with_owner(b_dir, b_node, service_owned).await;
            if !service_owned {
                *b.node.kvm.service.lock().unwrap() = Some(b.service.clone());
            }
            let candidate = |node: &Node| AccountCandidate {
                id: node.session_id(),
                name: node.name(),
                platform: "macos".into(),
                online: true,
                same_account: true,
            };
            a.service
                .set_account_devices(vec![candidate(&b.node)])
                .await;
            let invitation = a.call(json!({"kind":"invite","deviceId": b.node.session_id()}));
            if service_owned {
                b.service.set_panel_devices(vec![candidate(&a.node)]);
                b.wait(|state| {
                    state["candidates"].as_array().is_some_and(|candidates| {
                        candidates.iter().any(|candidate| {
                            candidate["deviceId"] == a.node.session_id()
                                && candidate["sameAccount"] == false
                        })
                    })
                })
                .await;
                let answer = async {
                    let snapshot = b.wait(|state| state["invites"][0]["id"].is_number()).await;
                    b.call(
                        json!({"kind":"answer","id":snapshot["invites"][0]["id"],"accept":true}),
                    )
                    .await
                    .unwrap();
                };
                let (result, ()) = tokio::join!(invitation, answer);
                result.unwrap();
                assert!(b.node.near_desktop_lifetime().is_none());
                assert!(b.node.data_dir().join("input-sharing.json").is_file());
            } else {
                b.service
                    .set_account_devices(vec![candidate(&a.node)])
                    .await;
                invitation.await.unwrap();
            }
            a.wait(|state| {
                state["members"].as_array().unwrap().iter().any(|member| {
                    member["deviceId"] == b.node.session_id() && member["direct"] == true
                })
            })
            .await;
            a.switch(&b).await;
            assert!(
                b.wait(|_| true).await["invites"]
                    .as_array()
                    .unwrap()
                    .is_empty()
            );
            a.call(json!({"kind":"switchTo","deviceId":null}))
                .await
                .unwrap();
            b.role("idle").await;
            a_host.stop().await.unwrap();
            b_host.stop().await.unwrap();
            server.shutdown().await.unwrap();
        })
        .await;
}

#[test]
fn kvm_refuses_relays_and_public_direct_addresses() {
    use crate::{DirectRoute, SessionPath};
    for route in [
        SessionPath::RelayQuic,
        SessionPath::RelayWs,
        SessionPath::Direct(DirectRoute::Internet),
    ] {
        assert!(!crate::race::kvm_direct(
            route,
            Some("192.0.2.1".parse().unwrap())
        ));
    }
    assert!(crate::race::kvm_direct(
        SessionPath::Direct(DirectRoute::Lan),
        None
    ));
    assert!(crate::race::kvm_direct(
        SessionPath::Direct(DirectRoute::Overlay),
        None
    ));
}

#[tokio::test]
async fn installed_devices_pair_both_ways_with_one_registered_identity_each() {
    tokio::time::timeout(Duration::from_secs(35), tokio::task::LocalSet::new().run_until(async {
        let directory = tempfile::tempdir().unwrap();
        let server = kd_server::start(kd_server::Config {
            data_dir: directory.path().join("server"),
            http_listen: "127.0.0.1:0".parse().unwrap(),
            quic_listen: Some("127.0.0.1:0".parse().unwrap()),
            public_url: "http://127.0.0.1:0".into(),
            ..Default::default()
        }).await.unwrap();
        let open = |name: &str| {
            let dir = tempfile::tempdir().unwrap();
            let node = Node::new(crate::NodeConfig {
                data_dir: Some(dir.path().into()),
                device_name: Some(name.into()),
                server: Some(format!("http://{}", server.http_addr)),
                server_key: Some(server.public_key().to_bytes()),
                ..Default::default()
            }).unwrap();
            (dir, node)
        };
        let (_a_data, a_service) = open("Service A");
        let (_b_data, b_service) = open("Service B");
        a_service.route_near_to_desktop();
        b_service.route_near_to_desktop();
        let mut a_host = a_service.host(crate::HostConfig {
            id: Some("installed-a".into()), pattern: true, ..Default::default()
        }).await.unwrap();
        let mut b_host = b_service.host(crate::HostConfig {
            id: Some("installed-b".into()), pattern: true, ..Default::default()
        }).await.unwrap();
        let (a_dir, a_node) = open("Console A");
        let (b_dir, b_node) = open("Console B");
        a_node.set_near_service_identity(Some(a_service.near_service_identity()));
        b_node.set_near_service_identity(Some(b_service.near_service_identity()));
        let a = Device::with_node(a_dir, a_node.clone()).await;
        let b = Device::with_node(b_dir, b_node.clone()).await;
        *a.node.kvm.service.lock().unwrap() = Some(a.service.clone());
        *b.node.kvm.service.lock().unwrap() = Some(b.service.clone());
        let attach = |service: &Arc<Node>, app: Arc<Node>| {
            let endpoint = crate::near::Endpoint::new().unwrap();
            let mut attachment = service.attach_near_desktop(endpoint.key()).unwrap();
            let mut requests = app.near_dialer();
            tokio::task::spawn_local(async move {
                let mut dials = tokio::task::JoinSet::new();
                loop {
                    tokio::select! {
                        Some(offer) = attachment.next() => endpoint.adopt(&app, offer).await.unwrap(),
                        Some(request) = requests.next() => {
                            let id = request.id;
                            let work = attachment.dial(request);
                            dials.spawn_local(async move { (id, work.await) });
                        }
                        Some(Ok((id, result))) = dials.join_next(), if !dials.is_empty() => {
                            if let Err(error) = result { app.near_dial_failed(id, crate::cast::status(&error)); }
                        }
                    }
                }
            })
        };
        let a_panel = attach(&a_service, a_node);
        let candidate = |node: &Node| AccountCandidate {
            id: node.session_id(), name: node.name(), platform: "macos".into(),
            online: true, same_account: true,
        };
        a.service.set_account_devices(vec![candidate(&b_service)]).await;
        b.service.set_account_devices(vec![candidate(&a_service)]).await;
        let invitation = json!({"kind":"invite","deviceId": "installed-b"});
        let error = a.call(invitation.clone()).await.unwrap_err();
        assert_eq!(error.code(), "nearAppClosed");
        let b_panel = attach(&b_service, b_node);
        a.call(invitation).await.unwrap();
        b.wait(|state| state["members"].as_array().unwrap().len() == 2).await;
        a.wait(|state| {
            let members = state["members"].as_array().unwrap();
            members.len() == 2 && members.iter().any(|member| member["deviceId"] == "installed-b" && member["direct"] == true)
        }).await;
        b.call(json!({"kind":"switchTo","deviceId":"installed-a"})).await.unwrap();
        b.role("sending").await;
        a.role("receiving").await;
        b.call(json!({"kind":"switchTo","deviceId":null})).await.unwrap();
        a.role("idle").await;
        a_panel.abort();
        b_panel.abort();
        let _ = tokio::join!(a_panel, b_panel);
        a_host.stop().await.unwrap();
        b_host.stop().await.unwrap();
        server.shutdown().await.unwrap();
    })).await.unwrap();
}
