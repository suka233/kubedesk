use std::sync::Arc;

use async_trait::async_trait;
use bytes::Bytes;
use kd_server::{Config, RunningServer};
use kd_transport::{BoxRecvStream, BoxSendStream, LinkMetrics, TransportKind};
use tokio::sync::oneshot;

use super::*;

struct ObservedLink {
    inner: Box<dyn Link>,
    peer_addr: Option<SocketAddr>,
    kind: TransportKind,
}

#[async_trait]
impl Link for ObservedLink {
    async fn open_stream(&self) -> kd_transport::Result<(BoxSendStream, BoxRecvStream)> {
        self.inner.open_stream().await
    }

    async fn accept_stream(&self) -> kd_transport::Result<(BoxSendStream, BoxRecvStream)> {
        self.inner.accept_stream().await
    }

    fn max_datagram_size(&self) -> Option<usize> {
        self.inner.max_datagram_size()
    }

    async fn send_datagram(&self, bytes: Bytes) -> kd_transport::Result<()> {
        self.inner.send_datagram(bytes).await
    }

    async fn recv_datagram(&self) -> kd_transport::Result<Bytes> {
        self.inner.recv_datagram().await
    }

    fn metrics(&self) -> LinkMetrics {
        LinkMetrics {
            peer_addr: self.peer_addr,
            kind: self.kind,
            ..self.inner.metrics()
        }
    }

    fn close(&self, reason: &str) {
        self.inner.close(reason);
    }

    async fn closed(&self) {
        self.inner.closed().await;
    }
}

fn observed_link(
    inner: Box<dyn Link>,
    kind: TransportKind,
    peer_ip: Option<&str>,
) -> Box<dyn Link> {
    Box::new(ObservedLink {
        inner,
        kind,
        peer_addr: peer_ip.map(|ip| SocketAddr::new(ip.parse().unwrap(), 1234)),
    })
}

fn lan_interface() -> InterfaceAddress {
    InterfaceAddress {
        name: "ethernet".into(),
        address: "10.1.0.5".parse().unwrap(),
        prefix_len: 24,
    }
}

async fn choose_jobs<'a>(
    node: &'a Node,
    attempt: &'a Attempt<'a>,
    incoming: &mut mpsc::Receiver<QuicLink>,
    jobs: &mut FuturesUnordered<CandidateJob<'a>>,
) -> Result<Candidate> {
    choose(node, attempt, incoming, jobs, &mut None, false).await
}

struct Lab {
    _directory: tempfile::TempDir,
    server: RunningServer,
    controller: Arc<Node>,
    device: Arc<Node>,
    controller_control: Arc<ControlConnection>,
    device_control: Arc<ControlConnection>,
}

impl Lab {
    async fn new() -> Self {
        let directory = tempfile::tempdir().unwrap();
        let server = kd_server::start(Config {
            data_dir: directory.path().join("server"),
            http_listen: "127.0.0.1:0".parse().unwrap(),
            quic_listen: Some("127.0.0.1:0".parse().unwrap()),
            public_url: "http://127.0.0.1:0".into(),
            ..Default::default()
        })
        .await
        .unwrap();
        let node = |name| {
            Node::new(crate::NodeConfig {
                data_dir: Some(directory.path().join(name)),
                server: Some(format!("http://{}", server.http_addr)),
                server_key: Some(server.public_key().to_bytes()),
                listen: "127.0.0.1:0".parse().unwrap(),
                ..Default::default()
            })
            .unwrap()
        };
        let controller = node("controller");
        let device = node("device");
        controller.initialize().await.unwrap();
        device.initialize().await.unwrap();
        let controller_control = controller.server_control().await.unwrap();
        let device_control = device.server_control().await.unwrap();
        Self {
            _directory: directory,
            server,
            controller,
            device,
            controller_control,
            device_control,
        }
    }

    fn attempt(&self, role: Role) -> Attempt<'_> {
        let (peer, control) = if role == Role::Controller {
            (&self.device, &self.controller_control)
        } else {
            (&self.controller, &self.device_control)
        };
        Attempt {
            role,
            token: [0; 16],
            peer_key: peer.identity.public_identity(),
            peer_id: "",
            candidates: &[],
            interfaces: &[],
            control,
            path: ConnectionPath::Auto,
            scope: "local",
            session_id: "",
        }
    }

    async fn candidates(
        &self,
        preferred_direct: Option<usize>,
    ) -> (Vec<Candidate>, Vec<Candidate>) {
        let mut controllers = Vec::new();
        let mut devices = Vec::new();
        // Model both QUIC initiation directions and the simultaneous relay.
        for index in 0..3 {
            let path = if index == 2 {
                SessionPath::RelayQuic
            } else if Some(index) == preferred_direct {
                LAN
            } else {
                INTERNET
            };
            let (controller, device) = self.path_pair(path, 0, true).await;
            controllers.push(controller);
            devices.push(device);
        }
        (controllers, devices)
    }

    async fn path_pair(
        &self,
        path: SessionPath,
        latency_ms: u64,
        supports_probe: bool,
    ) -> (Candidate, Candidate) {
        let (peer_ip, kind) = match path {
            LAN => (Some("10.1.0.9"), TransportKind::Quic),
            OVERLAY => (Some("100.96.0.1"), TransportKind::Quic),
            INTERNET => (Some("192.0.2.1"), TransportKind::Quic),
            SessionPath::RelayQuic => (None, TransportKind::Quic),
            SessionPath::RelayWs => (None, TransportKind::WebSocket),
        };
        self.observed_pair(
            peer_ip,
            kind,
            &[lan_interface()],
            if peer_ip.is_some() {
                LinkOrigin::Dialed
            } else {
                LinkOrigin::Relay
            },
            latency_ms,
            supports_probe,
        )
        .await
    }

    async fn observed_pair(
        &self,
        peer_ip: Option<&str>,
        kind: TransportKind,
        controller_interfaces: &[InterfaceAddress],
        origin: LinkOrigin,
        latency_ms: u64,
        supports_probe: bool,
    ) -> (Candidate, Candidate) {
        let (a, b) = kd_testkit::memory_link_pair(kd_testkit::MemoryOptions {
            one_way_latency: Duration::from_millis(latency_ms),
            ..Default::default()
        })
        .unwrap();
        let a = observed_link(a, kind, peer_ip);
        let device_peer = peer_ip.map(|_| "10.1.0.5");
        let b = observed_link(b, kind, device_peer);
        let device_interfaces = [InterfaceAddress {
            address: "10.2.0.5".parse().unwrap(),
            ..lan_interface()
        }];
        let controller_attempt = Attempt {
            interfaces: controller_interfaces,
            ..self.attempt(Role::Controller)
        };
        let (controller, device) = tokio::join!(
            finish_candidate(&self.controller, a, &controller_attempt, origin),
            async {
                if supports_probe {
                    return handshake(
                        &self.device,
                        b,
                        Role::Device,
                        "",
                        Some(self.controller.identity.public_identity()),
                        "local",
                        device_peer.map(|_| device_interfaces.as_slice()),
                    )
                    .await;
                }
                let session = SecureSession::establish(
                    b,
                    Role::Device,
                    SessionIdentity {
                        key: &self.device.identity,
                        id: &self.device.session_id(),
                        name: "Device",
                    },
                    ExpectedPeer {
                        id: "",
                        public_key: Some(self.controller.identity.public_identity()),
                    },
                    &mut MemoryKnownPeers::new(),
                )
                .await?;
                let preference = if let Some(ip) = device_peer {
                    preference(Some(ip.parse().unwrap()), &device_interfaces)
                } else {
                    PathPreference::Relay
                };
                Ok(Candidate {
                    session,
                    path: *SessionPath::from_preference(preference, kind),
                    source_ip: None,
                    probes: Vec::new(),
                    mode: ConnectionPath::Auto,
                    kvm: false,
                    desktop_handoff: false,
                    companion_display: None,
                })
            }
        );
        (controller.unwrap(), device.unwrap())
    }
}

const OVERLAY: SessionPath = SessionPath::Direct(DirectRoute::Overlay);
const INTERNET: SessionPath = SessionPath::Direct(DirectRoute::Internet);
const LAN: SessionPath = SessionPath::Direct(DirectRoute::Lan);

async fn elect(
    lab: &Lab,
    controllers: Vec<Candidate>,
    relay: Option<CandidateJob<'static>>,
    mut devices: FuturesUnordered<CandidateJob<'static>>,
) -> (Candidate, Candidate) {
    let attempt = lab.attempt(Role::Controller);
    let mut controllers = controllers
        .into_iter()
        .map(|candidate| async { Ok(candidate) }.boxed_local())
        .collect();
    let (_controller_tx, mut controller_rx) = mpsc::channel(1);
    let mut relay = relay;
    let (controller, device) = tokio::time::timeout(Duration::from_secs(5), async {
        tokio::join!(
            choose(
                &lab.controller,
                &attempt,
                &mut controller_rx,
                &mut controllers,
                &mut relay,
                false,
            ),
            async {
                while let Some(result) = devices.next().await {
                    if result.is_ok() {
                        return result;
                    }
                }
                Err(Error::Closed)
            },
        )
    })
    .await
    .unwrap();
    (controller.unwrap(), device.unwrap())
}

fn reject_probe(candidate: Candidate, allow_selection: bool) -> CandidateJob<'static> {
    async move {
        let message = candidate.session.recv_control().await?;
        assert!(allow_selection && matches!(message.payload, Some(Payload::Ping(ping)) if ping.timestamp_us == SELECT_NONCE));
        pong(&candidate.session, SELECT_NONCE).await?;
        Ok(candidate)
    }.boxed_local()
}

#[tokio::test]
async fn overlay_and_relay_use_end_to_end_rtt_but_websocket_ranks_after_overlay() {
    let lab = Lab::new().await;
    tokio::time::pause();
    for (overlay_latency, relay_latency, relay_path, expected) in [
        (10, 45, SessionPath::RelayQuic, OVERLAY),
        (40, 20, SessionPath::RelayQuic, SessionPath::RelayQuic),
        (40, 20, SessionPath::RelayWs, OVERLAY),
    ] {
        let (overlay, overlay_host) = lab.path_pair(OVERLAY, overlay_latency, true).await;
        let (relay, relay_host) = lab.path_pair(relay_path, relay_latency, true).await;
        let (controller, device) = elect(
            &lab,
            vec![overlay],
            Some(async { Ok(relay) }.boxed_local()),
            responders(vec![overlay_host, relay_host]),
        )
        .await;
        assert_eq!(controller.path, expected);
        assert_eq!(device.path, expected);
        let expected_hash = controller.session.info().handshake_hash;
        verify_pair(controller, device, expected_hash).await;
    }
    tokio::time::resume();
    lab.server.shutdown().await.unwrap();
}

#[tokio::test]
async fn direct_candidates_compete_with_quic_relay_according_to_their_route() {
    let lab = Lab::new().await;
    tokio::time::pause();
    let snapshot = [lan_interface()];
    for (peer_ip, interfaces, origin, direct_path) in [
        ("10.2.0.9", snapshot.as_slice(), LinkOrigin::Dialed, OVERLAY),
        ("10.2.0.9", &[], LinkOrigin::Dialed, OVERLAY),
        (
            "10.2.0.9",
            snapshot.as_slice(),
            LinkOrigin::Accepted,
            OVERLAY,
        ),
        (
            "10.1.0.5",
            snapshot.as_slice(),
            LinkOrigin::Accepted,
            OVERLAY,
        ),
        (
            "192.0.2.1",
            snapshot.as_slice(),
            LinkOrigin::Dialed,
            INTERNET,
        ),
    ] {
        for with_relay in [true, false] {
            let (direct, host) = lab
                .observed_pair(
                    Some(peer_ip),
                    TransportKind::Quic,
                    interfaces,
                    origin,
                    40,
                    true,
                )
                .await;
            assert_eq!(direct.path, direct_path);
            let direct_hash = direct.session.info().handshake_hash;
            let mut devices = responders(vec![host]);
            let (relay, expected, expected_hash) = if with_relay {
                let (relay, host) = lab.path_pair(SessionPath::RelayQuic, 10, true).await;
                devices.extend(responders(vec![host]));
                let (path, hash) = if direct_path == OVERLAY {
                    (SessionPath::RelayQuic, relay.session.info().handshake_hash)
                } else {
                    (direct_path, direct_hash)
                };
                (Some(async move { Ok(relay) }.boxed_local()), path, hash)
            } else {
                (None, direct_path, direct_hash)
            };
            let (controller, device) = elect(&lab, vec![direct], relay, devices).await;
            assert_eq!(controller.path, expected);
            assert_eq!(device.path, expected);
            verify_pair(controller, device, expected_hash).await;
        }
    }
    tokio::time::resume();
    lab.server.shutdown().await.unwrap();
}

#[tokio::test]
async fn dialed_lan_wins_against_a_ready_accepted_path_without_waiting_for_relay() {
    let lab = Lab::new().await;
    tokio::time::pause();
    let snapshot = [lan_interface()];
    for accepted_first in [true, false] {
        let (dialed, dialed_host) = lab.path_pair(LAN, 0, true).await;
        let (accepted, accepted_host) = lab
            .observed_pair(
                Some("127.0.0.1"),
                TransportKind::Quic,
                &snapshot,
                LinkOrigin::Accepted,
                0,
                true,
            )
            .await;
        let expected_hash = dialed.session.info().handshake_hash;
        let mut ready = vec![dialed, accepted];
        if accepted_first {
            ready.swap(0, 1);
        }
        let started = Instant::now();
        let (controller, device) = elect(
            &lab,
            ready,
            Some(std::future::pending().boxed_local()),
            responders(vec![dialed_host, accepted_host]),
        )
        .await;
        assert_eq!(controller.path, LAN);
        assert_eq!(device.path, LAN);
        assert!(started.elapsed() < RELAY_WINDOW);
        verify_pair(controller, device, expected_hash).await;
    }
    tokio::time::resume();
    lab.server.shutdown().await.unwrap();
}

#[tokio::test]
async fn accepted_loopback_links_remain_overlay_in_the_initial_race() {
    let lab = Lab::new().await;
    let snapshot = [lan_interface()];
    let candidate = |node: &Node| {
        let address = node.local_addr().unwrap();
        AddressCandidate {
            address: address.ip().to_string(),
            port: address.port().into(),
        }
    };
    let from_controller = [candidate(&lab.device)];
    let from_device = [candidate(&lab.controller)];
    for (controller_candidates, device_candidates, expected) in [
        (from_controller.as_slice(), &[][..], LAN),
        (&[][..], from_device.as_slice(), OVERLAY),
    ] {
        let controller_attempt = Attempt {
            token: [1; 16],
            interfaces: &snapshot,
            path: ConnectionPath::DirectOnly,
            candidates: controller_candidates,
            ..lab.attempt(Role::Controller)
        };
        let device_attempt = Attempt {
            token: controller_attempt.token,
            interfaces: &snapshot,
            path: ConnectionPath::DirectOnly,
            candidates: device_candidates,
            ..lab.attempt(Role::Device)
        };
        let (controller, device) = tokio::time::timeout(Duration::from_secs(5), async {
            tokio::join!(
                race(&lab.controller, controller_attempt),
                race(&lab.device, device_attempt),
            )
        })
        .await
        .unwrap();
        let controller = controller.unwrap();
        let device = device.unwrap();
        assert_eq!(controller.path, expected);
        assert_eq!(device.path, expected);
        let expected_hash = controller.session.info().handshake_hash;
        verify_pair(controller, device, expected_hash).await;
    }
    lab.server.shutdown().await.unwrap();
}

#[tokio::test]
async fn accepted_controller_links_require_a_non_overlay_subnet_and_a_distinct_peer() {
    let lab = Lab::new().await;
    let interfaces = [
        InterfaceAddress {
            name: "ethernet".into(),
            address: "192.0.2.5".parse().unwrap(),
            prefix_len: 26,
        },
        InterfaceAddress {
            name: "zt-example".into(),
            address: "192.0.2.69".parse().unwrap(),
            prefix_len: 26,
        },
    ];
    for (peer_ip, expected) in [
        (Some("192.0.2.9"), LAN),
        (Some("::ffff:192.0.2.9"), LAN),
        (Some("::ffff:192.0.2.5"), OVERLAY),
        (Some("::ffff:127.0.0.1"), OVERLAY),
        (Some("192.0.2.70"), OVERLAY),
        (Some("192.0.2.134"), INTERNET),
        (Some("10.2.0.9"), OVERLAY),
    ] {
        let (controller, mut device) = lab
            .observed_pair(
                peer_ip,
                TransportKind::Quic,
                &interfaces,
                LinkOrigin::Accepted,
                0,
                true,
            )
            .await;
        assert_eq!(controller.path, expected, "{peer_ip:?}");
        let (selected, announced) = tokio::join!(
            select_single(&controller.session, controller.path),
            await_selection(&mut device),
        );
        selected.unwrap();
        announced.unwrap();
        assert_eq!(device.path, expected);
    }
    assert_eq!(
        accepted_direct_preference(None, &interfaces),
        PathPreference::Overlay
    );
    lab.server.shutdown().await.unwrap();
}

#[tokio::test]
async fn accepted_device_link_keeps_its_observed_route_without_a_selection_route() {
    let lab = Lab::new().await;
    let snapshot = [lan_interface()];
    let controller_attempt = Attempt {
        interfaces: &snapshot,
        ..lab.attempt(Role::Controller)
    };
    let device_attempt = Attempt {
        interfaces: &snapshot,
        ..lab.attempt(Role::Device)
    };
    for (peer_ip, expected) in [("10.1.0.9", LAN), ("10.2.0.9", OVERLAY)] {
        let (controller, device) = kd_testkit::memory_link_pair(Default::default()).unwrap();
        let controller = observed_link(controller, TransportKind::Quic, Some("10.1.0.9"));
        let device = observed_link(device, TransportKind::Quic, Some(peer_ip));
        let old_controller = async {
            let candidate = finish_candidate(
                &lab.controller,
                controller,
                &controller_attempt,
                LinkOrigin::Dialed,
            )
            .await
            .unwrap();
            ping(&candidate.session, SELECT_NONCE, WireRoute::Unspecified)
                .await
                .unwrap();
            assert!(matches!(
                candidate.session.recv_control().await.unwrap().payload,
                Some(Payload::Pong(pong)) if pong.timestamp_us == SELECT_NONCE
            ));
            candidate
        };
        let (controller, device) = tokio::join!(
            old_controller,
            finish_candidate(&lab.device, device, &device_attempt, LinkOrigin::Accepted),
        );
        let device = device.unwrap();
        assert_eq!(device.path, expected);
        let expected_hash = controller.session.info().handshake_hash;
        verify_pair(controller, device, expected_hash).await;
    }
    lab.server.shutdown().await.unwrap();
}

#[tokio::test]
async fn ready_lan_and_public_paths_take_priority_without_relay_probes() {
    let lab = Lab::new().await;
    tokio::time::pause();
    for expected in [INTERNET, LAN] {
        let (overlay, overlay_host) = lab.path_pair(OVERLAY, 0, true).await;
        let (relay, relay_host) = lab.path_pair(SessionPath::RelayQuic, 0, true).await;
        let (public, public_host) = lab.path_pair(INTERNET, 0, true).await;
        let mut jobs = vec![overlay, public];
        let mut devices = responders(Vec::new());
        devices.push(reject_probe(overlay_host, false));
        devices.push(reject_probe(relay_host, false));
        if expected == LAN {
            let (lan, lan_host) = lab.path_pair(LAN, 0, true).await;
            jobs.push(lan);
            devices.extend(responders(vec![lan_host]));
            devices.push(reject_probe(public_host, false));
        } else {
            devices.extend(responders(vec![public_host]));
        }
        let (controller, device) =
            elect(&lab, jobs, Some(async { Ok(relay) }.boxed_local()), devices).await;
        assert_eq!(controller.path, expected);
        assert_eq!(device.path, expected);
    }
    tokio::time::resume();
    lab.server.shutdown().await.unwrap();
}

#[tokio::test]
async fn overlay_waits_at_most_one_second_for_relay_and_skips_an_absent_relay() {
    let lab = Lab::new().await;
    tokio::time::pause();
    for relay_pending in [false, true] {
        let (overlay, host) = lab.path_pair(OVERLAY, 0, true).await;
        let relay = relay_pending.then(|| std::future::pending().boxed_local());
        let started = Instant::now();
        let (controller, _) = elect(&lab, vec![overlay], relay, responders(vec![host])).await;
        assert_eq!(controller.path, OVERLAY);
        let elapsed = started.elapsed();
        if relay_pending {
            assert!(
                (RELAY_WINDOW..RELAY_WINDOW + Duration::from_millis(10)).contains(&elapsed),
                "{elapsed:?}"
            );
        } else {
            assert!(elapsed < Duration::from_millis(10), "{elapsed:?}");
        }
    }
    tokio::time::resume();
    lab.server.shutdown().await.unwrap();
}

#[tokio::test]
async fn legacy_hosts_receive_only_the_selection_ping() {
    let lab = Lab::new().await;
    let (overlay, overlay_host) = lab.path_pair(OVERLAY, 5, false).await;
    let (relay, relay_host) = lab.path_pair(SessionPath::RelayQuic, 0, false).await;
    let devices = [
        reject_probe(overlay_host, true),
        reject_probe(relay_host, false),
    ]
    .into_iter()
    .collect();
    let (controller, _) = elect(
        &lab,
        vec![overlay],
        Some(async { Ok(relay) }.boxed_local()),
        devices,
    )
    .await;
    assert_eq!(controller.path, OVERLAY);
    drop(controller);
    lab.server.shutdown().await.unwrap();
}

#[tokio::test]
async fn measurement_uses_the_lowest_round_trip_and_does_not_select_the_path() {
    let lab = Lab::new().await;
    tokio::time::pause();
    let (candidate, device) = lab.path_pair(OVERLAY, 0, true).await;
    let delays = [
        Duration::from_millis(120),
        Duration::from_millis(15),
        Duration::from_millis(60),
    ];
    let (measured, ()) = tokio::join!(
        measure(ReadyCandidate {
            candidate,
            probe: None,
            log_index: 0
        }),
        async {
            for (nonce, delay) in PROBE_NONCES.zip(delays) {
                assert!(
                    matches!(device.session.recv_control().await.unwrap().payload, Some(Payload::Ping(ping)) if ping.timestamp_us == nonce)
                );
                tokio::time::sleep(delay).await;
                pong(&device.session, nonce).await.unwrap();
            }
        },
    );
    let Some(Probe::Sampled(Some(rtt))) = measured.probe else {
        panic!("expected RTT sample")
    };
    assert!((delays[1]..delays[2]).contains(&rtt), "{rtt:?}");
    let mut device = device;
    let (controller, host) = tokio::join!(
        select(&measured.candidate.session, OVERLAY, false),
        await_selection(&mut device)
    );
    controller.unwrap();
    host.unwrap();
    assert_eq!(device.path, OVERLAY);
    tokio::time::resume();
    lab.server.shutdown().await.unwrap();
}

fn responders<'a>(
    candidates: Vec<Candidate>,
) -> FuturesUnordered<LocalBoxFuture<'a, Result<Candidate>>> {
    candidates
        .into_iter()
        .map(|candidate| {
            async move {
                let mut candidate = candidate;
                await_selection(&mut candidate).await?;
                Ok(candidate)
            }
            .boxed_local()
        })
        .collect()
}

async fn verify_pair(controller: Candidate, device: Candidate, expected: [u8; 32]) {
    assert_eq!(controller.session.info().handshake_hash, expected);
    assert_eq!(device.session.info().handshake_hash, expected);
    // The selection exchange must leave the next application message untouched.
    controller
        .session
        .control_sender()
        .send_wait(message(Payload::Ping(Ping {
            timestamp_us: 17,
            ..Default::default()
        })))
        .await
        .unwrap();
    assert_eq!(
        device.session.recv_control().await.unwrap().payload,
        Some(Payload::Ping(Ping {
            timestamp_us: 17,
            ..Default::default()
        }))
    );
}

#[tokio::test]
async fn either_simultaneous_direct_candidate_can_be_selected_with_a_relay_ready() {
    let lab = Lab::new().await;
    for preferred in 0..2 {
        let controller_attempt = lab.attempt(Role::Controller);
        let device_attempt = lab.attempt(Role::Device);
        let (controllers, devices) = lab.candidates(Some(preferred)).await;
        let expected = controllers[preferred].session.info().handshake_hash;
        let mut controllers = controllers
            .into_iter()
            .map(|candidate| futures::future::ready(Ok(candidate)).boxed_local())
            .collect();
        let mut devices = responders(devices);
        let (_controller_tx, mut controller_rx) = mpsc::channel(1);
        let (_device_tx, mut device_rx) = mpsc::channel(1);
        let (controller, device) = tokio::time::timeout(Duration::from_secs(3), async {
            tokio::join!(
                choose_jobs(
                    &lab.controller,
                    &controller_attempt,
                    &mut controller_rx,
                    &mut controllers
                ),
                choose_jobs(&lab.device, &device_attempt, &mut device_rx, &mut devices),
            )
        })
        .await
        .unwrap();
        verify_pair(controller.unwrap(), device.unwrap(), expected).await;
    }
    lab.server.shutdown().await.unwrap();
}

#[tokio::test]
async fn rejected_selection_falls_back_to_the_other_direct_candidate_or_relay() {
    let lab = Lab::new().await;
    for rejected in 1..=2 {
        let controller_attempt = lab.attempt(Role::Controller);
        let device_attempt = lab.attempt(Role::Device);
        let (controllers, devices) = lab.candidates(None).await;
        let expected = controllers[rejected].session.info().handshake_hash;
        let mut controllers = controllers
            .into_iter()
            .map(|candidate| futures::future::ready(Ok(candidate)).boxed_local())
            .collect();
        let mut devices = devices
            .into_iter()
            .enumerate()
            .map(|(index, candidate)| {
                async move {
                    let mut candidate = candidate;
                    if index < rejected {
                        assert!(matches!(
                            candidate.session.recv_control().await?.payload,
                            Some(Payload::Ping(ping)) if ping.timestamp_us == SELECT_NONCE
                        ));
                        candidate
                            .session
                            .control_sender()
                            .send_wait(message(Payload::Pong(Pong {
                                timestamp_us: SELECT_NONCE - 1,
                            })))
                            .await?;
                        std::future::pending::<()>().await;
                        return Ok(candidate);
                    }
                    await_selection(&mut candidate).await?;
                    Ok(candidate)
                }
                .boxed_local()
            })
            .collect();
        let (_controller_tx, mut controller_rx) = mpsc::channel(1);
        let (_device_tx, mut device_rx) = mpsc::channel(1);
        let (controller, device) = tokio::time::timeout(Duration::from_secs(3), async {
            tokio::join!(
                choose_jobs(
                    &lab.controller,
                    &controller_attempt,
                    &mut controller_rx,
                    &mut controllers
                ),
                choose_jobs(&lab.device, &device_attempt, &mut device_rx, &mut devices),
            )
        })
        .await
        .unwrap();
        verify_pair(controller.unwrap(), device.unwrap(), expected).await;
    }
    lab.server.shutdown().await.unwrap();
}

#[tokio::test]
async fn selection_timeout_keeps_advancing_other_handshakes_before_falling_back() {
    let lab = Lab::new().await;
    let controller_attempt = lab.attempt(Role::Controller);
    let device_attempt = lab.attempt(Role::Device);
    let (mut controllers, mut devices) = lab.candidates(Some(0)).await;
    let expected = controllers[1].session.info().handshake_hash;
    let stalled = devices.remove(0);
    let (selected, selecting) = oneshot::channel();
    let (progress, progressed) = oneshot::channel();
    let later = controllers.remove(1);
    let mut controllers: FuturesUnordered<LocalBoxFuture<'_, Result<Candidate>>> = controllers
        .into_iter()
        .map(|candidate| futures::future::ready(Ok(candidate)).boxed_local())
        .collect();
    controllers.push(
        async move {
            selecting.await.unwrap();
            progress.send(()).unwrap();
            Ok(later)
        }
        .boxed_local(),
    );
    let mut devices = responders(devices);
    devices.push(
        async move {
            assert!(matches!(
                stalled.session.recv_control().await?.payload,
                Some(Payload::Ping(ping)) if ping.timestamp_us == SELECT_NONCE
            ));
            selected.send(()).unwrap();
            // Keep this valid encrypted candidate open but never acknowledge it.
            std::future::pending::<()>().await;
            Ok(stalled)
        }
        .boxed_local(),
    );
    let (_controller_tx, mut controller_rx) = mpsc::channel(1);
    let (_device_tx, mut device_rx) = mpsc::channel(1);
    let (controller, device, ()) = tokio::time::timeout(Duration::from_secs(8), async {
        tokio::join!(
            choose_jobs(
                &lab.controller,
                &controller_attempt,
                &mut controller_rx,
                &mut controllers
            ),
            choose_jobs(&lab.device, &device_attempt, &mut device_rx, &mut devices),
            async {
                tokio::time::timeout(Duration::from_secs(2), progressed)
                    .await
                    .expect("other handshakes stopped while awaiting selection")
                    .unwrap();
            },
        )
    })
    .await
    .unwrap();
    verify_pair(controller.unwrap(), device.unwrap(), expected).await;
    drop(controllers);
    drop(devices);
    lab.server.shutdown().await.unwrap();
}

#[tokio::test]
async fn bound_relay_does_not_prevent_either_direct_candidate_from_being_selected() {
    let lab = Lab::new().await;
    for preferred in 0..2 {
        let plan = lab
            .controller_control
            .connect_request(&lab.device.session_id(), vec![])
            .await
            .unwrap();
        let (relay_controller, relay_device) = tokio::join!(
            lab.controller_control
                .relay_bind(&plan.token, PeerRole::Controller),
            lab.device_control.relay_bind(&plan.token, PeerRole::Device),
        );
        let mut links = (0..2)
            .map(|_| kd_testkit::memory_link_pair(Default::default()).unwrap())
            .collect::<Vec<_>>();
        links.push((relay_controller.unwrap(), relay_device.unwrap()));
        let mut controller_attempt = lab.attempt(Role::Controller);
        let mut device_attempt = lab.attempt(Role::Device);
        let interfaces = [lan_interface()];
        controller_attempt.interfaces = &interfaces;
        controller_attempt.session_id = &plan.session_id;
        device_attempt.session_id = &plan.session_id;
        let mut controllers: FuturesUnordered<LocalBoxFuture<'_, Result<Candidate>>> =
            FuturesUnordered::new();
        let mut devices = FuturesUnordered::new();
        for (index, (controller, device)) in links.into_iter().enumerate() {
            let attempt = &controller_attempt;
            let node = &*lab.controller;
            let controller = if index < 2 {
                let ip = if index == preferred {
                    "10.1.0.9"
                } else {
                    "192.0.2.1"
                };
                observed_link(controller, TransportKind::Quic, Some(ip))
            } else {
                controller
            };
            let (controller_origin, device_origin) = if index < 2 {
                (LinkOrigin::Dialed, LinkOrigin::Accepted)
            } else {
                (LinkOrigin::Relay, LinkOrigin::Relay)
            };
            controllers
                .push(finish_candidate(node, controller, attempt, controller_origin).boxed_local());
            devices.push(
                finish_candidate(&lab.device, device, &device_attempt, device_origin).boxed_local(),
            );
        }
        let (_controller_tx, mut controller_rx) = mpsc::channel(1);
        let (_device_tx, mut device_rx) = mpsc::channel(1);
        let (controller, device) = tokio::time::timeout(Duration::from_secs(3), async {
            tokio::join!(
                choose_jobs(
                    &lab.controller,
                    &controller_attempt,
                    &mut controller_rx,
                    &mut controllers
                ),
                choose_jobs(&lab.device, &device_attempt, &mut device_rx, &mut devices),
            )
        })
        .await
        .unwrap();
        let controller = controller.unwrap();
        let device = device.unwrap();
        assert!(matches!(controller.path, SessionPath::Direct(_)));
        let expected = controller.session.info().handshake_hash;
        verify_pair(controller, device, expected).await;
        // Discarding the losing relay must not disconnect device registration.
        drop(controllers);
        drop(devices);
        lab.device_control
            .register(
                lab.device.registered_id(),
                lab.device.name(),
                crate::node::platform(),
                vec![],
            )
            .await
            .unwrap();
    }
    lab.server.shutdown().await.unwrap();
}
