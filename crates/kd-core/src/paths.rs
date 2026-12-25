use std::{
    collections::HashMap,
    net::SocketAddr,
    sync::{
        Arc, Mutex,
        atomic::{AtomicBool, Ordering},
    },
    time::Duration,
};

use async_trait::async_trait;
use bytes::Bytes;
use futures::{
    FutureExt, StreamExt,
    future::{BoxFuture, Fuse},
    stream::FuturesUnordered,
};
use kd_crypto::PublicIdentity;
use kd_proto::v1::PeerRole;
use kd_session::{
    Role, SecureSession,
    runtime::{PathPreference, RECOVERY_MAGIC, RECOVERY_REQUEST_LEN, RecoveryHandle},
};
use kd_transport::{BoxRecvStream, BoxSendStream, Link, LinkMetrics, quic::QuicEndpoint};
use tokio::{
    io::{AsyncReadExt, AsyncWriteExt},
    sync::mpsc,
    task::JoinHandle,
    time::Instant,
};

use crate::{
    ConnectionPath, Error, Node, Result,
    node::{OFFLINE_TOKEN, RouteGuard, direct_prelude},
    race::ranked_addresses,
};

pub(crate) type ServerSessionId = Arc<Mutex<Option<String>>>;

#[derive(Clone)]
pub(crate) struct RecoveryRegistration {
    pub handle: RecoveryHandle,
    pub server_id: ServerSessionId,
    pub logical_id: String,
}

type Recoveries = Arc<Mutex<HashMap<[u8; 32], RecoveryRegistration>>>;

pub(crate) struct PathMonitor {
    task: JoinHandle<()>,
    registry: Recoveries,
    id: [u8; 32],
    _route: RouteGuard,
    server_id: ServerSessionId,
    policy_ended: Arc<AtomicBool>,
    peer_session_lost: Arc<AtomicBool>,
}

impl PathMonitor {
    pub(crate) fn recovery_id(&self) -> [u8; 32] {
        self.id
    }
    pub(crate) fn ended_by_policy(&self) -> bool {
        self.policy_ended.load(Ordering::Acquire)
    }
    pub(crate) fn peer_session_lost(&self) -> bool {
        self.peer_session_lost.load(Ordering::Acquire)
    }
    pub(crate) fn server_session_id(&self) -> Option<String> {
        self.server_id
            .lock()
            .expect("server session ID poisoned")
            .clone()
    }
}

impl Drop for PathMonitor {
    fn drop(&mut self) {
        self.task.abort();
        self.registry
            .lock()
            .expect("recovery registry poisoned")
            .remove(&self.id);
    }
}

pub(crate) async fn start(
    node: &Arc<Node>,
    session: &SecureSession,
    candidates: Vec<SocketAddr>,
    mode: ConnectionPath,
    session_id: &str,
    server_id: ServerSessionId,
) -> Result<Option<PathMonitor>> {
    let Some(recovery) = session.recovery_handle() else {
        return Ok(None);
    };
    let id = recovery.id().ok_or(Error::Closed)?;
    let server_events = node
        .control
        .lock()
        .await
        .as_ref()
        .map(|control| control.events());
    let token: [u8; 16] = id[..16].try_into().expect("fixed routing token");
    let peer_key = session.info().peer_identity;
    let (route, incoming) = node.route(token, peer_key)?;
    let policy_ended = Arc::new(AtomicBool::new(false));
    let peer_session_lost = Arc::new(AtomicBool::new(false));
    node.recoveries
        .lock()
        .expect("recovery registry poisoned")
        .insert(
            id,
            RecoveryRegistration {
                logical_id: session_id.to_owned(),
                handle: recovery.clone(),
                server_id: server_id.clone(),
            },
        );
    let node_task = node.clone();
    let role = session.transport_role();
    let peer_id = session.info().peer.id.clone();
    let session_id = session_id.to_owned();
    let monitored_id = server_id.clone();
    let monitored_policy = policy_ended.clone();
    let monitored_loss = peer_session_lost.clone();
    let task = tokio::spawn(async move {
        monitor(
            node_task,
            recovery,
            incoming,
            server_events,
            MonitorOptions {
                role,
                candidates,
                mode,
                peer_id,
                peer_key,
                token,
                session_id,
                server_id: monitored_id,
                policy_ended: monitored_policy,
                peer_session_lost: monitored_loss,
            },
        )
        .await;
    });
    Ok(Some(PathMonitor {
        task,
        registry: node.recoveries.clone(),
        id,
        _route: route,
        server_id,
        policy_ended,
        peer_session_lost,
    }))
}

struct MonitorOptions {
    role: Role,
    candidates: Vec<SocketAddr>,
    mode: ConnectionPath,
    peer_id: String,
    peer_key: PublicIdentity,
    token: [u8; 16],
    session_id: String,
    server_id: ServerSessionId,
    policy_ended: Arc<AtomicBool>,
    peer_session_lost: Arc<AtomicBool>,
}

struct ProposedLink {
    link: Option<Box<dyn Link>>,
    preference: PathPreference,
    candidates: Vec<SocketAddr>,
    server_id: Option<String>,
}

const OVERLAY_UPGRADE_COOLDOWN: Duration = Duration::from_secs(30);
/// Long enough for a checked path to turn out to be dead.
const CHECKED_FOR: Duration = Duration::from_secs(5);

impl ProposedLink {
    async fn try_install(
        &mut self,
        recovery: &RecoveryHandle,
        peer: PublicIdentity,
    ) -> kd_session::Result<bool> {
        let Some(status) = recovery
            .status()
            .filter(|status| !status.connected || self.preference < status.preference)
        else {
            return Ok(false);
        };
        let link = self.link.take().expect("proposed link");
        if !status.connected {
            recovery
                .resume(link, self.preference, peer)
                .await
                .map(|()| true)
        } else if self.preference == PathPreference::Overlay {
            recovery.try_overlay_upgrade(link).await
        } else {
            recovery
                .initiate(link, self.preference)
                .await
                .map(|()| true)
        }
    }
}

impl Drop for ProposedLink {
    fn drop(&mut self) {
        if let Some(link) = &self.link {
            link.close("unused replacement path");
        }
    }
}

async fn monitor(
    node: Arc<Node>,
    recovery: RecoveryHandle,
    mut incoming: mpsc::Receiver<kd_transport::quic::QuicLink>,
    mut server_events: Option<tokio::sync::broadcast::Receiver<kd_rendezvous::Event>>,
    mut options: MonitorOptions,
) {
    let Some(mut status) = recovery.subscribe() else {
        return;
    };
    let mut tick = tokio::time::interval(Duration::from_secs(2));
    tick.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
    let mut attempts = FuturesUnordered::<BoxFuture<'static, Result<ProposedLink>>>::new();
    let mut observed_path = None;
    let mut overlay_upgrade_after = None;
    let mut checks = node.connection_checks();
    let mut checked_until = None;
    let mut report = Fuse::terminated();
    loop {
        let Some(current) = recovery.status() else {
            return;
        };
        let path = (current.generation, current.connected);
        if observed_path.replace(path) != Some(path) {
            // A probe launched before the outage must not win the relay recovery round.
            attempts.clear();
            if options.role == Role::Device
                && current.connected
                && current.generation > 0
                && current.preference != PathPreference::Relay
            {
                let id = options
                    .server_id
                    .lock()
                    .expect("server session ID poisoned")
                    .clone();
                report = report_direct_path(node.clone(), id).boxed().fuse();
            }
            if !current.connected && current.preference == PathPreference::Overlay {
                overlay_upgrade_after = Some(Instant::now() + OVERLAY_UPGRADE_COOLDOWN);
            }
            if !current.connected && checked_until.is_some_and(|until| until > Instant::now()) {
                tick.reset_immediately();
            }
        }
        tokio::select! {
            event = async { match &mut server_events { Some(events) => events.recv().await, None => std::future::pending().await } } => {
                match event {
                    Ok(kd_rendezvous::Event::TerminateSession(request)) => {
                        // Let the host finish authenticated Close on a working
                        // direct link. A severed relay must not enter recovery.
                        let matches = request.session_id == options.session_id || options.server_id.lock().expect("server session ID poisoned").as_deref() == Some(&request.session_id);
                        if matches {
                            options.policy_ended.store(true, Ordering::Release);
                            tokio::time::sleep(Duration::from_millis(500)).await;
                            if recovery.status().is_some() { recovery.abort(); }
                            return;
                        }
                    }
                    Err(tokio::sync::broadcast::error::RecvError::Lagged(_)) => { recovery.abort(); return; }
                    Err(tokio::sync::broadcast::error::RecvError::Closed) => return,
                    _ => {},
                }
            }
            link = incoming.recv() => {
                let Some(link) = link else { return; };
                if options.role == Role::Device {
                    if let Err(error) = recovery.accept(Box::new(link)).await { tracing::debug!(%error, "replacement direct path rejected"); }
                } else { link.close("controller initiates path recovery"); }
            }
            Ok(()) = checks.changed(), if options.role == Role::Controller => {
                // Attempts from before a suspension would only hold up a fresh round.
                attempts.clear();
                recovery.check();
                checked_until = Some(Instant::now() + CHECKED_FOR);
                if !current.connected { tick.reset_immediately(); }
            }
            Some(result) = attempts.next(), if !attempts.is_empty() => {
                match result {
                    Ok(mut proposed) => {
                        if !proposed.candidates.is_empty() { options.candidates = std::mem::take(&mut proposed.candidates); }
                        match proposed.try_install(&recovery, options.peer_key).await {
                            Ok(true) => if let Some(id) = proposed.server_id.take() { *options.server_id.lock().expect("server session ID poisoned") = Some(id); },
                            Ok(false) => {},
                            Err(kd_session::Error::PeerSessionLost) if recovery.status().is_some_and(|status| !status.connected) => {
                                options.peer_session_lost.store(true, Ordering::Release);
                                recovery.abort();
                                return;
                            }
                            Err(error) => tracing::debug!(%error, "replacement path failed"),
                        }
                    }
                    Err(error) => tracing::debug!(%error, "path probe failed"),
                }
            }
            () = &mut report => {}
            _ = tick.tick() => {
                if options.role != Role::Controller || !attempts.is_empty() { continue; }
                let reconnect_relay = node.server.is_some() && !current.connected && options.mode != ConnectionPath::DirectOnly;
                // Give a relay one round before retrying a lost overlay. The next
                // round can still use direct candidates if that relay is unreachable.
                let relay_first = reconnect_relay && current.attempt == 0 && current.preference >= PathPreference::Overlay;
                if !current.connected {
                    tracing::info!(generation = current.generation, preference = ?current.preference, attempt = current.attempt.saturating_add(1), relay_first, "starting session path recovery round");
                }
                if !current.connected { recovery.begin_attempt(); }
                let endpoint = node.endpoint.as_ref().filter(|_| {
                    !relay_first && options.mode != ConnectionPath::RelayOnly
                        && !options.candidates.is_empty()
                        && (!current.connected || current.preference > PathPreference::Lan)
                });
                if endpoint.is_none() && !reconnect_relay { continue; }

                let interfaces = node.read_interface_snapshot().await;
                if let Some(endpoint) = endpoint {
                    for (address, preference) in ranked_addresses(&options.candidates, &interfaces).into_iter().take(64) {
                        if current.connected && (preference >= current.preference
                            || (preference == PathPreference::Overlay && overlay_upgrade_after.is_some_and(|after| after > Instant::now()))) { continue; }
                        let endpoint = endpoint.clone();
                        let key = options.peer_key.to_bytes();
                        let token = options.token;
                        attempts.push(async move {
                            match probe_direct(endpoint.clone(), address, preference, key, token).await {
                                Err(_) if !current.connected => {
                                    // A restarted host has no route for the old token. Its regular
                                    // listener can still prove whether the logical session exists.
                                    probe_direct(endpoint, address, preference, key, OFFLINE_TOKEN).await
                                }
                                result => result,
                            }
                        }.boxed());
                    }
                }
                if reconnect_relay {
                    let node = node.clone(); let peer_id = options.peer_id.clone(); let expected = options.peer_key.to_bytes();
                    attempts.push(async move {
                        tokio::time::timeout(Duration::from_secs(10), async {
                            let control = node.server_control().await?;
                            let plan = control.connect_request(&peer_id, node.candidates_from_interfaces(&interfaces)?).await?;
                            if plan.device_public_key != expected { return Err(Error::Connection("recovery peer identity changed".into())); }
                            let link = control.relay_bind(&plan.token, PeerRole::Controller).await?;
                            let candidates = plan.device_candidates.iter().filter_map(|candidate| {
                                let ip = candidate.address.parse().ok()?;
                                let port = u16::try_from(candidate.port).ok().filter(|port| *port != 0)?;
                                Some(SocketAddr::new(ip, port))
                            }).collect();
                            Ok(ProposedLink { link: Some(link), preference: PathPreference::Relay, candidates, server_id: Some(plan.session_id) })
                        }).await.map_err(|_| Error::Connection("relay recovery timed out".into()))?
                    }.boxed());
                }
            }
            result = status.changed() => { if result.is_err() { return; } },
        }
    }
}

/// Keeps the server's record of a session open after the relay that it came with.
async fn report_direct_path(node: Arc<Node>, session_id: Option<String>) {
    let Some(session_id) = session_id else { return };
    let control = node.control.lock().await.clone();
    let report = kd_proto::v1::SessionReport {
        session_id,
        path: "direct".into(),
        ..Default::default()
    };
    crate::host::report_session_start(control.as_deref(), report).await;
}

async fn probe_direct(
    endpoint: QuicEndpoint,
    address: SocketAddr,
    preference: PathPreference,
    key: [u8; 32],
    token: [u8; 16],
) -> Result<ProposedLink> {
    tokio::time::timeout(Duration::from_secs(2), async {
        let link = endpoint.connect(address, key).await?;
        // The prelude routes a pinned QUIC link before recovery proves the session key.
        direct_prelude(&link, token).await?;
        Ok(ProposedLink {
            link: Some(Box::new(link)),
            preference,
            candidates: Vec::new(),
            server_id: None,
        })
    })
    .await
    .map_err(|_| Error::Connection("direct path probe timed out".into()))?
}

/// Peeks only the first stream, preserving every byte for the selected protocol.
/// Noise's bounded length header cannot collide with the recovery magic.
pub(crate) async fn inspect_incoming(node: &Node, link: Box<dyn Link>) -> Result<Box<dyn Link>> {
    let link: Arc<dyn Link> = Arc::from(link);
    let mut guard = RawGuard(Some(link.clone()));
    let (mut send, mut recv) = tokio::time::timeout(Duration::from_secs(10), link.accept_stream())
        .await
        .map_err(|_| Error::Connection("session stream timed out".into()))??;
    let mut prefix = vec![0; 4];
    tokio::time::timeout(Duration::from_secs(5), recv.read_exact(&mut prefix))
        .await
        .map_err(|_| Error::Connection("session preamble timed out".into()))??;
    let recovery = if prefix == RECOVERY_MAGIC {
        let mut id = [0; 32];
        tokio::time::timeout(Duration::from_secs(5), recv.read_exact(&mut id))
            .await
            .map_err(|_| Error::Connection("recovery identifier timed out".into()))??;
        prefix.extend_from_slice(&id);
        let registration = node
            .recoveries
            .lock()
            .expect("recovery registry poisoned")
            .get(&id)
            .cloned();
        let Some(registration) = registration else {
            tokio::time::timeout(Duration::from_secs(5), async {
                prefix.resize(RECOVERY_REQUEST_LEN, 0);
                recv.read_exact(&mut prefix[RECOVERY_MAGIC.len() + id.len()..])
                    .await?;
                send.write_all(&node.identity.sign_recovery_rejection(&prefix))
                    .await?;
                send.shutdown().await?;
                // Keep the transport open until the controller has read the proof.
                link.closed().await;
                Ok::<_, std::io::Error>(())
            })
            .await
            .map_err(|_| Error::Connection("recovery rejection timed out".into()))??;
            return Err(Error::Connection("unknown recovery session".into()));
        };
        Some(registration)
    } else {
        None
    };
    let recv = Box::new(std::io::Cursor::new(prefix).chain(recv));
    let cached = Box::new(Preopened {
        link: link.clone(),
        first: tokio::sync::Mutex::new(Some((send, recv))),
    });
    if let Some(recovery) = recovery {
        let recovery_id = recovery.handle.id().ok_or(Error::Closed)?;
        recovery.handle.accept(cached).await?;
        guard.0 = None;
        return Err(Error::SessionResumed { recovery_id });
    }
    guard.0 = None;
    Ok(cached)
}

struct RawGuard(Option<Arc<dyn Link>>);
impl Drop for RawGuard {
    fn drop(&mut self) {
        if let Some(link) = &self.0 {
            link.close("session preamble cancelled");
        }
    }
}

struct Preopened {
    link: Arc<dyn Link>,
    first: tokio::sync::Mutex<Option<(BoxSendStream, BoxRecvStream)>>,
}
#[async_trait]
impl Link for Preopened {
    async fn open_stream(&self) -> kd_transport::Result<(BoxSendStream, BoxRecvStream)> {
        self.link.open_stream().await
    }
    async fn accept_stream(&self) -> kd_transport::Result<(BoxSendStream, BoxRecvStream)> {
        if let Some(pair) = self.first.lock().await.take() {
            return Ok(pair);
        }
        self.link.accept_stream().await
    }
    fn max_datagram_size(&self) -> Option<usize> {
        self.link.max_datagram_size()
    }
    async fn send_datagram(&self, bytes: Bytes) -> kd_transport::Result<()> {
        self.link.send_datagram(bytes).await
    }
    async fn recv_datagram(&self) -> kd_transport::Result<Bytes> {
        self.link.recv_datagram().await
    }
    fn metrics(&self) -> LinkMetrics {
        self.link.metrics()
    }
    fn quic_path_stats(&self) -> Option<kd_transport::QuicPathStats> {
        self.link.quic_path_stats()
    }
    fn close(&self, reason: &str) {
        self.link.close(reason);
    }
    async fn closed(&self) {
        self.link.closed().await;
    }
}

#[cfg(all(test, feature = "screen", feature = "input"))]
pub(crate) fn shared_test_link(link: Arc<dyn Link>) -> Box<dyn Link> {
    Box::new(Preopened {
        link,
        first: Default::default(),
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use kd_overlay::InterfaceAddress;
    use kd_proto::v1::{self as wire, SessionMessage, session_message::Payload};
    use kd_session::{
        core::{ApprovalDecision, AuthPolicy, Password},
        runtime::{
            ApprovalRequest, HostDelegate, RegistryEncoderFactory, SessionInfo, ViewerDelegate,
            ViewerSession, host_hello, viewer_hello,
        },
    };
    use std::sync::atomic::{AtomicUsize, Ordering};

    struct Approve(AtomicUsize);
    #[async_trait(?Send)]
    impl HostDelegate for Approve {
        async fn approve(&self, request: ApprovalRequest) -> ApprovalDecision {
            self.0.fetch_add(1, Ordering::SeqCst);
            ApprovalDecision::Allow(request.requested_permissions)
        }
    }
    #[async_trait(?Send)]
    impl ViewerDelegate for Approve {
        async fn password(&self, _: &[wire::PasswordKind]) -> Option<Password> {
            None
        }
        async fn show_sas(&self, _: &SessionInfo) {}
    }

    fn nodes(directory: &tempfile::TempDir) -> (Arc<Node>, Arc<Node>) {
        let node = |name| {
            Node::new(crate::NodeConfig {
                data_dir: Some(directory.path().join(name)),
                listen: "127.0.0.1:0".parse().unwrap(),
                ..Default::default()
            })
            .unwrap()
        };
        (node("controller"), node("device"))
    }

    async fn authenticated_pair(
        controller: &Node,
        device: &Node,
        preference: PathPreference,
        latency: Duration,
        callback: &Approve,
    ) -> (SecureSession, SecureSession) {
        let (a, b) = kd_testkit::memory_link_pair(kd_testkit::MemoryOptions {
            one_way_latency: latency,
            ..Default::default()
        })
        .unwrap();
        let controller_id = controller.session_id();
        let device_id = device.session_id();
        let (a, b) = tokio::join!(
            crate::race::handshake(
                controller,
                a,
                Role::Controller,
                &device_id,
                Some(device.identity.public_identity()),
                "local",
                None
            ),
            crate::race::handshake(
                device,
                b,
                Role::Device,
                &controller_id,
                Some(controller.identity.public_identity()),
                "local",
                None
            ),
        );
        let mut a = a.unwrap().session;
        let mut b = b.unwrap().session;
        a.set_initial_path_preference(preference);
        b.set_initial_path_preference(preference);
        let policy = Arc::new(Mutex::new(AuthPolicy {
            permissions: vec![wire::Permission::Chat],
            ..Default::default()
        }));
        let mut peers = kd_crypto::MemoryKnownPeers::new();
        let (host, viewer) = tokio::join!(
            b.authenticate_host(host_hello(&RegistryEncoderFactory), policy, callback),
            a.authenticate_viewer(
                viewer_hello(&[wire::Permission::Chat]),
                callback,
                &mut peers
            )
        );
        host.unwrap();
        viewer.unwrap();
        (a, b)
    }

    #[tokio::test]
    async fn coordinator_upgrades_overlay_to_public_without_reapproval() {
        let directory = tempfile::tempdir().unwrap();
        let (controller, device) = nodes(&directory);
        let callback = Approve(AtomicUsize::new(0));
        let (a, b) = authenticated_pair(
            &controller,
            &device,
            PathPreference::Overlay,
            Duration::ZERO,
            &callback,
        )
        .await;
        let recovery = a.recovery_handle().unwrap();
        let host_paths = start(
            &device,
            &b,
            Vec::new(),
            ConnectionPath::Auto,
            "",
            ServerSessionId::default(),
        )
        .await
        .unwrap();
        let viewer_paths = start(
            &controller,
            &a,
            Vec::new(),
            ConnectionPath::Auto,
            "",
            ServerSessionId::default(),
        )
        .await
        .unwrap();
        let address = device.local_addr().unwrap();
        // Classify a documentation address and use loopback to open the QUIC link.
        let public_address = SocketAddr::new("192.0.2.1".parse().unwrap(), address.port());
        let preference = ranked_addresses(&[public_address], &[])[0].1;
        let token = recovery.id().unwrap()[..16].try_into().unwrap();
        let (sender, _keepalive) = a
            .open_channel(kd_session::core::ChannelKind::Chat)
            .await
            .unwrap();
        let (_, _reply, mut receiver) = b.accept_channel().await.unwrap();
        let send = async {
            for index in 0..100 {
                sender
                    .send_wait(SessionMessage {
                        payload: Some(Payload::ChatMessage(wire::ChatMessage {
                            text: index.to_string(),
                        })),
                    })
                    .await
                    .unwrap();
                tokio::time::sleep(Duration::from_millis(2)).await;
            }
        };
        let receive = async {
            for index in 0..100 {
                assert_eq!(
                    receiver.recv().await.unwrap().payload,
                    Some(Payload::ChatMessage(wire::ChatMessage {
                        text: index.to_string()
                    }))
                );
            }
        };
        tokio::time::timeout(Duration::from_secs(5), async {
            let upgrade = async {
                let mut proposed = probe_direct(
                    controller.direct_endpoint().unwrap().clone(),
                    address,
                    preference,
                    device.public_key(),
                    token,
                )
                .await
                .unwrap();
                assert!(
                    proposed
                        .try_install(&recovery, device.identity.public_identity())
                        .await
                        .unwrap()
                );
            };
            tokio::join!(send, receive, upgrade);
        })
        .await
        .unwrap();
        let status = recovery.status().unwrap();
        assert_eq!(status.preference, PathPreference::Public);
        assert_eq!(
            b.recovery_handle().unwrap().status().unwrap().preference,
            PathPreference::Public
        );
        assert_eq!(status.metrics.kind, kd_transport::TransportKind::Quic);
        assert_eq!(callback.0.load(Ordering::SeqCst), 1);
        let (closed, remote) = tokio::join!(a.close(wire::CloseReason::Normal), b.recv_control());
        closed.unwrap();
        remote.unwrap();
        tokio::join!(a.shutdown(), b.shutdown());
        drop(viewer_paths);
        drop(host_paths);
        assert!(controller.routes.map.lock().unwrap().is_empty());
        assert!(device.routes.map.lock().unwrap().is_empty());
        eprintln!("coordinator: overlay to public path, 100 exact messages, approval count=1");
    }

    #[tokio::test]
    async fn losing_overlay_recovers_over_a_fresh_relay_before_retrying_direct_paths() {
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
        let make_node = |name| {
            Node::new(crate::NodeConfig {
                data_dir: Some(directory.path().join(name)),
                listen: "127.0.0.1:0".parse().unwrap(),
                server: Some(format!("http://{}", server.http_addr)),
                server_key: Some(server.public_key().to_bytes()),
                server_transport: crate::ServerTransport::WebSocket,
                ..Default::default()
            })
            .unwrap()
        };
        let controller = make_node("controller");
        let device = make_node("device");
        device
            .register_host(Some("device-path-recovery".into()))
            .await
            .unwrap();
        let device_control = device.server_control().await.unwrap();
        let mut invitations = device_control.events();
        let controller_control = controller.server_control().await.unwrap();
        controller
            .register_viewer(&controller_control, &[])
            .await
            .unwrap();

        let callback = Approve(AtomicUsize::new(0));
        let (a, b) = authenticated_pair(
            &controller,
            &device,
            PathPreference::Relay,
            Duration::ZERO,
            &callback,
        )
        .await;
        let recovery = a.recovery_handle().unwrap();
        let host_recovery = b.recovery_handle().unwrap();
        let host_paths = start(
            &device,
            &b,
            Vec::new(),
            ConnectionPath::Auto,
            "initial",
            // The server issued no record that the device could report on.
            ServerSessionId::default(),
        )
        .await
        .unwrap()
        .unwrap();
        let (outgoing, incoming) = kd_testkit::memory_link_pair(Default::default()).unwrap();
        let overlay: Arc<dyn Link> = Arc::from(outgoing);
        let (viewer_result, host_result) = tokio::join!(
            recovery.initiate(
                Box::new(Preopened {
                    link: overlay.clone(),
                    first: Default::default()
                }),
                PathPreference::Overlay
            ),
            host_recovery.accept(incoming),
        );
        viewer_result.unwrap();
        host_result.unwrap();
        overlay.close("simulated overlay loss");

        let mut status = recovery.subscribe().unwrap();
        tokio::time::timeout(Duration::from_secs(10), async {
            status.wait_for(|path| !path.connected).await.unwrap();
            let viewer_paths = start(
                &controller,
                &a,
                vec![device.local_addr().unwrap()],
                ConnectionPath::Auto,
                "initial",
                Arc::new(Mutex::new(Some("initial".into()))),
            )
            .await
            .unwrap()
            .unwrap();
            let accept_relay = async {
                let invitation = loop {
                    if let kd_rendezvous::Event::IncomingConnection(invitation) =
                        invitations.recv().await.unwrap()
                    {
                        break invitation;
                    }
                };
                // The competing loopback candidate can finish before relay binding.
                tokio::time::sleep(Duration::from_millis(300)).await;
                let link = device_control
                    .relay_bind(&invitation.token, PeerRole::Device)
                    .await
                    .unwrap();
                assert!(matches!(
                    inspect_incoming(&device, link).await,
                    Err(Error::SessionResumed { .. })
                ));
            };
            let resumed = async {
                let path = status
                    .wait_for(|path| path.connected && path.generation > 1)
                    .await
                    .unwrap()
                    .clone();
                assert_eq!(path.preference, PathPreference::Relay);
                let ping = crate::race::message(Payload::Ping(wire::Ping {
                    timestamp_us: 7,
                    ..Default::default()
                }));
                a.control_sender().send(ping.clone()).await.unwrap();
                assert_eq!(b.recv_control().await.unwrap(), ping);
            };
            tokio::join!(accept_relay, resumed);
            assert_eq!(callback.0.load(Ordering::SeqCst), 1);
            let (closed, remote) =
                tokio::join!(a.close(wire::CloseReason::Normal), b.recv_control());
            closed.unwrap();
            remote.unwrap();
            drop(viewer_paths);
        })
        .await
        .unwrap();
        drop(host_paths);
        tokio::join!(a.shutdown(), b.shutdown());
        tokio::join!(controller.disconnect_server(), device.disconnect_server());
        server.shutdown().await.unwrap();
    }

    #[tokio::test]
    async fn server_records_follow_a_session_between_paths() {
        Records::exercise(false, ConnectionPath::DirectOnly, async |records| {
            let direct = records.session.server_session_id().unwrap();
            assert_eq!(records.get(&direct).await["path"], "direct");

            let relay = records.move_to_relay().await;
            assert_eq!(records.get(&relay).await["path"], "relay");
            records.move_to_direct_path().await;
            records
                .wait(&relay, |record| record["path"] == "direct")
                .await;
            assert!(records.get(&relay).await["ended_at"].is_null());

            // Only the first record and the current one describe the session.
            let last = records.move_to_relay().await;
            records.wait_ended(&relay).await;
            assert!(records.get(&direct).await["ended_at"].is_null());
            assert!(records.get(&last).await["ended_at"].is_null());

            records.session.close().await.unwrap();
            assert_eq!(records.wait_ended(&last).await["path"], "relay");
            assert_eq!(records.wait_ended(&direct).await["path"], "direct");
        })
        .await;
    }

    #[tokio::test]
    async fn server_record_of_a_session_that_left_its_relay_ends_as_direct() {
        Records::exercise(false, ConnectionPath::RelayOnly, async |records| {
            let id = records.session.server_session_id().unwrap();
            assert_eq!(records.get(&id).await["path"], "relay");
            records.move_to_direct_path().await;
            records.wait(&id, |record| record["path"] == "direct").await;
            records.session.close().await.unwrap();
            assert_eq!(records.wait_ended(&id).await["path"], "direct");
        })
        .await;
    }

    #[tokio::test]
    async fn platforms_account_for_every_relay_of_a_session() {
        Records::exercise(true, ConnectionPath::DirectOnly, async |records| {
            let left = records.move_to_relay().await;
            // The server drops relays that the device does not confirm.
            records.wait_confirmed(&left).await;
            records.move_to_direct_path().await;
            let last = records.move_to_relay().await;
            records.wait_confirmed(&last).await;
            records.session.close().await.unwrap();
            for relay in [left, last] {
                let record = records.wait_ended(&relay).await;
                assert_eq!(record["path"], "relay");
                assert!(record["bytes"].as_u64().unwrap() > 0, "{record}");
            }
        })
        .await;
    }

    #[tokio::test]
    async fn administrators_can_end_a_session_that_left_its_relay() {
        Records::exercise(false, ConnectionPath::DirectOnly, async |records| {
            let relay = records.move_to_relay().await;
            records.move_to_direct_path().await;
            records
                .wait(&relay, |record| record["path"] == "direct")
                .await;
            let address = format!("{}/api/v1/sessions/{relay}/terminate", records.address);
            let request = records.http.post(address).bearer_auth(&records.token);
            request.send().await.unwrap().error_for_status().unwrap();
            records.session.wait_closed().await;
            assert_eq!(records.session.close_reason(), Some("ended_by_policy"));
            records.wait_ended(&relay).await;
        })
        .await;
    }

    /// A session through a server, and the records that the server keeps of it.
    struct Records {
        address: String,
        http: reqwest::Client,
        token: String,
        platform: bool,
        device: Arc<Node>,
        controller: Arc<Node>,
        session: crate::RemoteSession,
    }

    impl Records {
        async fn exercise(
            platform: bool,
            path: ConnectionPath,
            check: impl AsyncFnOnce(&mut Records),
        ) {
            let exercise = async {
                let directory = tempfile::tempdir().unwrap();
                let token_file = directory.path().join("platform-token");
                std::fs::write(&token_file, "example-platform-token").unwrap();
                let config = kd_server::Config {
                    data_dir: directory.path().join("server"),
                    http_listen: "127.0.0.1:0".parse().unwrap(),
                    quic_listen: Some("127.0.0.1:0".parse().unwrap()),
                    public_url: "http://127.0.0.1:0".into(),
                    platform_token_file: platform.then_some(token_file),
                    ..Default::default()
                };
                kd_server::create_admin(&config, "example-admin".into(), "example-password".into())
                    .await
                    .unwrap();
                let server = kd_server::start(config).await.unwrap();
                let address = format!("http://{}", server.http_addr);
                let node = |name| {
                    Node::new(crate::NodeConfig {
                        data_dir: Some(directory.path().join(name)),
                        listen: "127.0.0.1:0".parse().unwrap(),
                        server: Some(address.clone()),
                        ..Default::default()
                    })
                    .unwrap()
                };
                let (device, controller) = (node("device"), node("controller"));
                let mut host = device
                    .host(crate::HostConfig {
                        id: Some("device-records".into()),
                        approval: crate::Approval::Auto,
                        pattern: true,
                        ..Default::default()
                    })
                    .await
                    .unwrap();
                let config = crate::ConnectConfig {
                    path,
                    permissions: vec![crate::Permission::Chat],
                    ..Default::default()
                };
                let session = controller.connect("device-records", config).await.unwrap();

                let _ = rustls::crypto::ring::default_provider().install_default();
                let http = reqwest::Client::builder().no_proxy().build().unwrap();
                let login: serde_json::Value = http
                    .post(format!("{address}/api/v1/auth/login"))
                    .json(&serde_json::json!({"username": "example-admin", "password": "example-password"}))
                    .send()
                    .await
                    .unwrap()
                    .json()
                    .await
                    .unwrap();
                let mut records = Records {
                    address,
                    http,
                    token: login["access_token"].as_str().unwrap().into(),
                    platform,
                    device,
                    controller,
                    session,
                };
                records.forbid_direct_paths().await;
                check(&mut records).await;
                host.stop().await.unwrap();
                server.shutdown().await.unwrap();
            };
            let local = tokio::task::LocalSet::new();
            tokio::time::timeout(Duration::from_secs(40), local.run_until(exercise))
                .await
                .unwrap();
        }

        /// Keeps the controller from moving back to a direct path by itself.
        async fn forbid_direct_paths(&self) {
            while self.device.recoveries.lock().unwrap().is_empty() {
                tokio::time::sleep(Duration::from_millis(5)).await;
            }
            for route in self.device.routes.map.lock().unwrap().values_mut() {
                route.key = self.device.identity.public_identity();
            }
        }

        fn recovery(node: &Node) -> RecoveryRegistration {
            let recoveries = node.recoveries.lock().unwrap();
            recoveries.values().next().unwrap().clone()
        }

        /// Takes the same steps as a controller that lost its direct path. Returns the record
        /// that comes with the relay.
        async fn move_to_relay(&self) -> String {
            let control = self.controller.server_control().await.unwrap();
            let plan = control
                .connect_request("device-records", Vec::new())
                .await
                .unwrap();
            let link = control
                .relay_bind(&plan.token, PeerRole::Controller)
                .await
                .unwrap();
            Self::recovery(&self.controller)
                .handle
                .initiate(link, PathPreference::Relay)
                .await
                .unwrap();
            let device = Self::recovery(&self.device);
            while device.server_id.lock().unwrap().as_ref() != Some(&plan.session_id) {
                tokio::time::sleep(Duration::from_millis(5)).await;
            }
            plan.session_id
        }

        async fn move_to_direct_path(&self) {
            let (near, far) = kd_testkit::memory_link_pair(Default::default()).unwrap();
            let controller = Self::recovery(&self.controller).handle;
            let device = Self::recovery(&self.device).handle;
            let (moved, accepted) = tokio::join!(
                controller.initiate(near, PathPreference::Public),
                device.accept(far),
            );
            moved.unwrap();
            accepted.unwrap();
        }

        async fn get(&self, id: &str) -> serde_json::Value {
            let (path, token) = if self.platform {
                ("api/platform/sessions", "example-platform-token")
            } else {
                ("api/v1/sessions", self.token.as_str())
            };
            let sessions: serde_json::Value = self
                .http
                .get(format!("{}/{path}", self.address))
                .bearer_auth(token)
                .send()
                .await
                .unwrap()
                .json()
                .await
                .unwrap();
            let items = sessions["items"].as_array().unwrap();
            items.iter().find(|item| item["id"] == id).unwrap().clone()
        }

        async fn wait(
            &self,
            id: &str,
            done: impl Fn(&serde_json::Value) -> bool,
        ) -> serde_json::Value {
            let mut record = self.get(id).await;
            for _ in 0..250 {
                if done(&record) {
                    return record;
                }
                tokio::time::sleep(Duration::from_millis(20)).await;
                record = self.get(id).await;
            }
            panic!("unexpected session record: {record}");
        }

        async fn wait_ended(&self, id: &str) -> serde_json::Value {
            self.wait(id, |record| !record["ended_at"].is_null()).await
        }

        async fn wait_confirmed(&self, id: &str) {
            self.wait(id, |record| record["confirmed"] == true).await;
        }
    }

    #[tokio::test]
    async fn off_subnet_probe_only_replaces_the_relay_when_measured_faster() {
        let directory = tempfile::tempdir().unwrap();
        let (controller, device) = nodes(&directory);
        let callback = Approve(AtomicUsize::new(0));
        let (a, b) = authenticated_pair(
            &controller,
            &device,
            PathPreference::Relay,
            Duration::from_millis(20),
            &callback,
        )
        .await;
        let controller_recovery = a.recovery_handle().unwrap();
        let device_recovery = b.recovery_handle().unwrap();
        let (driver, viewer, _frames) = ViewerSession::new(a).unwrap();
        let respond = async {
            loop {
                match b.recv_control().await.unwrap().payload {
                    Some(Payload::Ping(ping)) => b
                        .control_sender()
                        .send_wait(SessionMessage {
                            payload: Some(Payload::Pong(wire::Pong {
                                timestamp_us: ping.timestamp_us,
                            })),
                        })
                        .await
                        .unwrap(),
                    Some(Payload::Close(_)) => break,
                    _ => {}
                }
            }
            b.shutdown().await;
        };
        let compare = async {
            while viewer.stats().rtt.is_zero() {
                tokio::time::sleep(Duration::from_millis(5)).await;
            }
            // Leave time for the sustained relay baseline to include five pongs.
            tokio::time::sleep(Duration::from_secs(3)).await;
            let addresses = ["10.2.0.9:1234".parse().unwrap()];
            let mut interface = InterfaceAddress {
                name: "ethernet".into(),
                address: "10.2.0.5".parse().unwrap(),
                prefix_len: 24,
            };
            assert_eq!(
                ranked_addresses(&addresses, std::slice::from_ref(&interface))[0].1,
                PathPreference::Lan
            );
            interface.address = "10.1.0.5".parse().unwrap();
            let preference = ranked_addresses(&addresses, &[interface])[0].1;
            assert_eq!(preference, PathPreference::Overlay);

            for (latency_ms, upgraded) in [(120, false), (1, true)] {
                let (replacement, incoming) =
                    kd_testkit::memory_link_pair(kd_testkit::MemoryOptions {
                        one_way_latency: Duration::from_millis(latency_ms),
                        ..Default::default()
                    })
                    .unwrap();
                let mut proposed = ProposedLink {
                    link: Some(replacement),
                    preference,
                    candidates: Vec::new(),
                    server_id: None,
                };
                let (installed, accepted) = tokio::join!(
                    proposed.try_install(&controller_recovery, device.identity.public_identity()),
                    device_recovery.accept(incoming),
                );
                assert_eq!(installed.unwrap(), upgraded);
                assert_eq!(accepted.is_ok(), upgraded);
                for recovery in [&controller_recovery, &device_recovery] {
                    let status = recovery.status().unwrap();
                    assert_eq!(status.generation > 0, upgraded);
                    let path =
                        crate::SessionPath::from_preference(status.preference, status.metrics.kind);
                    assert_eq!(
                        path.detail(),
                        if upgraded { "overlay" } else { "relay-quic" }
                    );
                }
            }
            viewer.close(wire::CloseReason::Normal).await.unwrap();
        };
        let (result, (), ()) = tokio::time::timeout(Duration::from_secs(8), async {
            tokio::join!(driver.run(), respond, compare)
        })
        .await
        .unwrap();
        result.unwrap();
        assert_eq!(callback.0.load(Ordering::SeqCst), 1);
    }
}
