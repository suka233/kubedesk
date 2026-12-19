use std::{
    net::{IpAddr, SocketAddr},
    sync::Arc,
    time::Duration,
};

use futures::{FutureExt, StreamExt, future::LocalBoxFuture, stream::FuturesUnordered};
use kd_crypto::{KnownPeers, MemoryKnownPeers, PublicIdentity};
use kd_overlay::{InterfaceAddress, OverlayProvider};
use kd_proto::v1::{
    AddressCandidate, DirectRoute as WireRoute, PeerRole, Ping, Pong, SessionMessage,
    session_message::Payload,
};
use kd_rendezvous::ControlConnection;
use kd_session::{
    Role, SecureSession,
    runtime::{ExpectedPeer, PathPreference, SessionIdentity, overlay_is_faster},
};
use kd_transport::{Link, quic::QuicLink};
use tokio::{sync::mpsc, time::Instant};

use crate::{
    ConnectionPath, DirectRoute, Error, Node, Result, SessionPath, node::direct_prelude,
    state::Peers,
};

const SELECT_NONCE: u64 = u64::MAX;
const PROBE_NONCES: std::ops::RangeInclusive<u64> = (u64::MAX - 4)..=(u64::MAX - 2);
pub(crate) const DIRECT_WINDOW: Duration = Duration::from_millis(300);
const RELAY_WINDOW: Duration = Duration::from_secs(1);
const PROBE_WINDOW: Duration = Duration::from_secs(1);

type CandidateJob<'a> = LocalBoxFuture<'a, Result<Candidate>>;

#[derive(Clone, Copy)]
enum LinkOrigin {
    Dialed,
    Accepted,
    Relay,
}

pub(crate) struct Attempt<'a> {
    pub role: Role,
    pub token: [u8; 16],
    pub peer_key: PublicIdentity,
    pub peer_id: &'a str,
    pub candidates: &'a [AddressCandidate],
    pub interfaces: &'a [InterfaceAddress],
    pub control: &'a Arc<ControlConnection>,
    pub path: ConnectionPath,
    pub scope: &'a str,
    pub session_id: &'a str,
}

pub(crate) struct Candidate {
    pub session: SecureSession,
    pub source_ip: Option<IpAddr>,
    pub path: SessionPath,
    pub probes: Vec<SocketAddr>,
    pub mode: ConnectionPath,
    pub kvm: bool,
    pub desktop_handoff: bool,
    pub companion_display: Option<crate::second_screen::PhysicalScreen>,
}

struct CandidatePeers {
    source: Peers,
    pending: MemoryKnownPeers,
}
impl KnownPeers for CandidatePeers {
    fn get(&self, id: &str) -> kd_crypto::Result<Option<PublicIdentity>> {
        Ok(self.source.get(id)?.or(self.pending.get(id)?))
    }
    fn put(&mut self, id: &str, key: PublicIdentity) -> kd_crypto::Result<()> {
        self.pending.put(id, key)
    }
}

pub(crate) async fn handshake(
    node: &Node,
    link: Box<dyn Link>,
    role: Role,
    peer_id: &str,
    key: Option<PublicIdentity>,
    scope: &str,
    direct_interfaces: Option<&[InterfaceAddress]>,
) -> Result<Candidate> {
    let link = if role == Role::Device {
        crate::paths::inspect_incoming(node, link).await?
    } else {
        link
    };
    let metrics = link.metrics();
    let peer_addr = metrics.peer_addr.filter(|_| direct_interfaces.is_some());
    let mut peers = CandidatePeers {
        source: node.peer_store(scope),
        pending: MemoryKnownPeers::new(),
    };
    let id = node.session_id();
    let name = node.name();
    let preference = if let Some(interfaces) = direct_interfaces {
        preference(peer_addr.map(|address| address.ip()), interfaces)
    } else {
        PathPreference::Relay
    };
    let path = *SessionPath::from_preference(preference, metrics.kind);
    let session = SecureSession::establish_resumable(
        link,
        role,
        SessionIdentity {
            key: &node.identity,
            id: &id,
            name: &name,
        },
        ExpectedPeer {
            id: peer_id,
            public_key: key,
        },
        &mut peers,
        preference,
    )
    .await
    .map_err(key_error)?;
    Ok(Candidate {
        source_ip: peer_addr.map(|address| address.ip()),
        session,
        path,
        probes: peer_addr.into_iter().collect(),
        mode: ConnectionPath::Auto,
        kvm: false,
        desktop_handoff: false,
        companion_display: None,
    })
}

pub(crate) async fn race(node: &Node, attempt: Attempt<'_>) -> Result<Candidate> {
    race_inner(node, attempt, false).await
}

#[cfg(feature = "assist")]
pub(crate) async fn race_kvm(node: &Node, attempt: Attempt<'_>) -> Result<Candidate> {
    race_inner(node, attempt, true).await
}

async fn race_inner(node: &Node, mut attempt: Attempt<'_>, kvm: bool) -> Result<Candidate> {
    if node.proxy().is_some() {
        attempt.path = ConnectionPath::RelayOnly;
        attempt.candidates = &[];
    }
    let (_route, mut incoming) = node.route(attempt.token, attempt.peer_key)?;
    let mut jobs = FuturesUnordered::<CandidateJob<'_>>::new();
    let mut probes = Vec::new();
    if attempt.path != ConnectionPath::RelayOnly {
        let endpoint = node.direct_endpoint()?;
        let addresses = attempt
            .candidates
            .iter()
            .map(|candidate| {
                let ip = candidate
                    .address
                    .parse::<IpAddr>()
                    .map_err(|_| Error::Connection("invalid peer candidate".into()))?;
                let port = u16::try_from(candidate.port)
                    .ok()
                    .filter(|port| *port != 0)
                    .ok_or_else(|| Error::Connection("invalid peer port".into()))?;
                Ok(SocketAddr::new(ip, port))
            })
            .collect::<Result<Vec<_>>>()?;
        for (address, preference) in ranked_addresses(&addresses, attempt.interfaces) {
            probes.push(address);
            let attempt = &attempt;
            jobs.push(
                async move {
                    let delay = match preference {
                        PathPreference::Lan => 0,
                        PathPreference::Public => 25,
                        _ => 50,
                    };
                    tokio::time::sleep(Duration::from_millis(delay)).await;
                    let link = endpoint
                        .connect(address, attempt.peer_key.to_bytes())
                        .await?;
                    direct_prelude(&link, attempt.token).await?;
                    finish_candidate(node, Box::new(link), attempt, LinkOrigin::Dialed).await
                }
                .boxed_local(),
            );
        }
    }
    let mut relay = (attempt.path != ConnectionPath::DirectOnly).then(|| {
        let attempt = &attempt;
        async move {
            if !attempt.candidates.is_empty() {
                tokio::time::sleep(Duration::from_millis(200)).await;
            }
            let role = if attempt.role == Role::Controller {
                PeerRole::Controller
            } else {
                PeerRole::Device
            };
            let link = attempt.control.relay_bind(&attempt.token, role).await?;
            finish_candidate(node, link, attempt, LinkOrigin::Relay).await
        }
        .boxed_local()
    });
    let result = tokio::time::timeout(
        Duration::from_secs(50),
        choose(node, &attempt, &mut incoming, &mut jobs, &mut relay, kvm),
    )
    .await
    .map_err(|_| Error::Connection("no authenticated path before deadline".into()))?;
    // Cancelling unfinished handshakes closes their links; completed losing sessions
    // are dropped as well. Only the controller elects, so both sides retain one link.
    drop(jobs);
    drop(relay);
    #[cfg(feature = "assist")]
    if let Ok(candidate) = &result
        && attempt.role == Role::Device
        && candidate.kvm
        && !attempt.session_id.is_empty()
    {
        crate::kvm::report_registered(
            node,
            &candidate.session,
            attempt.session_id,
            attempt.control.clone(),
        );
    }
    result.map(|mut candidate| {
        candidate.probes = probes;
        candidate.mode = attempt.path;
        candidate
    })
}

async fn finish_candidate(
    node: &Node,
    link: Box<dyn Link>,
    attempt: &Attempt<'_>,
    origin: LinkOrigin,
) -> Result<Candidate> {
    let direct = !matches!(origin, LinkOrigin::Relay);
    let mut candidate = handshake(
        node,
        link,
        attempt.role,
        attempt.peer_id,
        Some(attempt.peer_key),
        attempt.scope,
        direct.then_some(attempt.interfaces),
    )
    .await?;
    if attempt.role == Role::Controller && matches!(origin, LinkOrigin::Accepted) {
        let preference = accepted_direct_preference(candidate.source_ip, attempt.interfaces);
        candidate.path =
            *SessionPath::from_preference(preference, candidate.session.metrics().kind);
        candidate.session.set_initial_path_preference(preference);
    }
    tracing::debug!(role = ?attempt.role, path = ?candidate.path, "candidate handshake completed");
    if attempt.role == Role::Device {
        receive_selection(&mut candidate).await?;
        // Registered KVM links report only once the device has elected a candidate.
        if !candidate.kvm && !attempt.session_id.is_empty() {
            tracing::debug!(path = ?candidate.path, "reporting selected candidate");
            let report = attempt.control.report_session(kd_proto::v1::SessionReport {
                session_id: attempt.session_id.into(),
                ended: false,
                path: if direct { "direct" } else { "relay" }.into(),
                bytes: candidate.session.transferred_bytes(),
                ..Default::default()
            });
            if direct {
                // Acknowledge the authenticated direct path even when the server
                // cannot confirm it within the peer's selection deadline.
                if !matches!(
                    tokio::time::timeout(Duration::from_secs(1), report).await,
                    Ok(Ok(()))
                ) {
                    tracing::debug!("direct path report deferred");
                }
            } else {
                report.await?;
            }
        }
        pong(&candidate.session, SELECT_NONCE).await?;
    }
    Ok(candidate)
}

#[derive(Clone, Copy)]
enum Probe {
    Unsupported,
    Sampled(Option<Duration>),
}

struct ReadyCandidate {
    candidate: Candidate,
    probe: Option<Probe>,
    log_index: usize,
}

fn best_candidate(ready: &[ReadyCandidate]) -> Option<usize> {
    let (fixed, first) = ready.iter().enumerate().min_by_key(|(_, item)| {
        let path = item.candidate.path;
        (path.preference(), path == SessionPath::RelayWs)
    })?;
    if first.candidate.path != SessionPath::Direct(DirectRoute::Overlay) {
        return Some(fixed);
    }
    let Some((relay, Probe::Sampled(relay_rtt))) = ready
        .iter()
        .enumerate()
        .find(|(_, item)| item.candidate.path == SessionPath::RelayQuic)
        .and_then(|(index, item)| item.probe.map(|probe| (index, probe)))
    else {
        return Some(fixed);
    };
    let overlays = ready.iter().enumerate().filter_map(|(index, item)| {
        if item.candidate.path == SessionPath::Direct(DirectRoute::Overlay)
            && let Some(Probe::Sampled(rtt)) = item.probe
        {
            return Some((index, rtt));
        }
        None
    });
    let Some((overlay, overlay_rtt)) = overlays.min_by_key(|(_, rtt)| (rtt.is_none(), *rtt)) else {
        return Some(fixed);
    };
    Some(match (overlay_rtt, relay_rtt) {
        (Some(overlay_rtt), Some(relay_rtt)) if overlay_is_faster(overlay_rtt, relay_rtt) => {
            overlay
        }
        _ => relay,
    })
}

async fn choose<'a>(
    node: &'a Node,
    attempt: &'a Attempt<'a>,
    incoming: &mut mpsc::Receiver<QuicLink>,
    jobs: &mut FuturesUnordered<CandidateJob<'a>>,
    relay: &mut Option<CandidateJob<'_>>,
    kvm: bool,
) -> Result<Candidate> {
    let mut ready: Vec<ReadyCandidate> = Vec::new();
    let mut measurements = FuturesUnordered::<LocalBoxFuture<'static, ReadyCandidate>>::new();
    let mut selection: Option<LocalBoxFuture<'static, (Candidate, Result<()>)>> = None;
    let mut candidates = Vec::new();
    let mut direct_until = None;
    let mut relay_until = None;
    let mut wait_until = None;
    let mut incoming_open = true;
    let mut last_error = None;
    loop {
        let mut completed = Vec::new();
        tokio::select! {
            link = incoming.recv(), if incoming_open && attempt.path != ConnectionPath::RelayOnly => {
                match link {
                    Some(link) => jobs.push(finish_candidate(node, Box::new(link), attempt, LinkOrigin::Accepted).boxed_local()),
                    None => incoming_open = false,
                }
            }
            Some(result) = jobs.next() => completed.push(result),
            result = async { relay.as_mut().expect("active relay").await }, if relay.is_some() => {
                *relay = None;
                completed.push(result);
            }
            Some(item) = measurements.next(), if selection.is_none() => {
                if let Some(Probe::Sampled(Some(rtt))) = item.probe {
                    candidates[item.log_index] = (item.candidate.path.detail(), Some(rtt.as_secs_f64() * 1000.0));
                }
                ready.push(item);
            }
            (candidate, result) = async { selection.as_mut().expect("active selection").await }, if selection.is_some() => {
                selection = None;
                match result {
                    Ok(()) => {
                        log_selected(candidate.path, &candidates);
                        return Ok(candidate);
                    }
                    Err(error) => {
                        tracing::debug!(%error, path = ?candidate.path, "candidate selection failed; trying another path");
                        remember_error(&mut last_error, error);
                    }
                }
            }
            _ = async {
                if let Some(deadline) = wait_until {
                    tokio::time::sleep_until(deadline).await;
                } else {
                    std::future::pending().await
                }
            } => {},
        }
        // Compare every handshake that is ready in this turn before electing.
        while let Some(Some(result)) = jobs.next().now_or_never() {
            completed.push(result);
        }
        if let Some(result) = relay.as_mut().and_then(|job| job.as_mut().now_or_never()) {
            *relay = None;
            completed.push(result);
        }
        let now = Instant::now();
        for result in completed {
            match result {
                Ok(candidate) => {
                    if attempt.role == Role::Device {
                        return Ok(candidate);
                    }
                    if candidate.path == SessionPath::Direct(DirectRoute::Overlay) {
                        relay_until.get_or_insert(now + RELAY_WINDOW);
                    }
                    if candidate.path.preference() == PathPreference::Relay {
                        direct_until.get_or_insert(now + DIRECT_WINDOW);
                    }
                    let log_index = candidates.len();
                    candidates.push((candidate.path.detail(), None));
                    ready.push(ReadyCandidate {
                        candidate,
                        probe: None,
                        log_index,
                    });
                }
                Err(error) => {
                    if matches!(error, Error::SessionResumed { .. }) {
                        return Err(error);
                    }
                    tracing::debug!(%error, "connection candidate failed");
                    remember_error(&mut last_error, error);
                }
            }
        }

        wait_until = None;
        if selection.is_none()
            && let Some(index) = best_candidate(&ready)
        {
            let path = ready[index].candidate.path;
            if path.preference() >= PathPreference::Overlay {
                if !measurements.is_empty() {
                    continue;
                }
                let overlay_ready = ready
                    .iter()
                    .any(|item| item.candidate.path == SessionPath::Direct(DirectRoute::Overlay));
                let relay_ready = ready
                    .iter()
                    .any(|item| item.candidate.path == SessionPath::RelayQuic);
                if overlay_ready
                    && relay_ready
                    && relay_until.is_some_and(|deadline| now <= deadline)
                {
                    for item in ready.extract_if(.., |item| {
                        item.probe.is_none()
                            && matches!(
                                item.candidate.path,
                                SessionPath::Direct(DirectRoute::Overlay) | SessionPath::RelayQuic
                            )
                    }) {
                        measurements.push(measure(item).boxed_local());
                    }
                    if !measurements.is_empty() {
                        continue;
                    }
                } else if overlay_ready && relay.is_some() {
                    wait_until = relay_until.filter(|deadline| *deadline > now);
                } else if !overlay_ready && attempt.path == ConnectionPath::Auto {
                    wait_until = direct_until.filter(|deadline| *deadline > now);
                }
            }
            if wait_until.is_none() {
                let candidate = ready.remove(index).candidate;
                // Keep polling other handshakes while selection is acknowledged.
                selection = Some(
                    async move {
                        let result = select(&candidate.session, candidate.path, kvm).await;
                        (candidate, result)
                    }
                    .boxed_local(),
                );
            }
        }
        // Inbound direct attempts can still arrive when outgoing attempts fail.
        if jobs.is_empty()
            && relay.is_none()
            && ready.is_empty()
            && selection.is_none()
            && measurements.is_empty()
        {
            if attempt.path == ConnectionPath::RelayOnly || !incoming_open {
                return Err(last_error.unwrap_or_else(|| {
                    Error::Connection("no authenticated path available".into())
                }));
            }
            if matches!(last_error, Some(Error::PeerKeyChanged { .. })) {
                return Err(last_error.expect("identity failure"));
            }
        }
    }
}

fn remember_error(last: &mut Option<Error>, error: Error) {
    if !matches!(last, Some(Error::PeerKeyChanged { .. })) {
        *last = Some(error);
    }
}

fn log_selected(path: SessionPath, candidates: &[(&str, Option<f64>)]) {
    tracing::info!(selected = path.detail(), candidates_rtt_ms = ?candidates, "selected session path");
}

async fn measure(mut item: ReadyCandidate) -> ReadyCandidate {
    let session = &item.candidate.session;
    let deadline = Instant::now() + PROBE_WINDOW;
    if !matches!(
        tokio::time::timeout_at(deadline, session.peer_supports_path_probe()).await,
        Ok(true)
    ) {
        item.probe = Some(Probe::Unsupported);
        return item;
    }
    let mut best = None;
    let _ = tokio::time::timeout_at(deadline, async {
        for nonce in PROBE_NONCES {
            let started = Instant::now();
            ping(session, nonce, WireRoute::Unspecified).await?;
            match session.recv_control().await?.payload {
                Some(Payload::Pong(pong)) if pong.timestamp_us == nonce => {
                    let elapsed = started.elapsed();
                    best = Some(best.map_or(elapsed, |previous: Duration| previous.min(elapsed)));
                }
                _ => break,
            }
        }
        Ok::<_, Error>(())
    })
    .await;
    item.probe = Some(Probe::Sampled(best));
    item
}

async fn ping(session: &SecureSession, nonce: u64, route: WireRoute) -> Result<()> {
    Ok(session
        .control_sender()
        .send_wait(message(Payload::Ping(Ping {
            timestamp_us: nonce,
            direct_route: route as i32,
        })))
        .await?)
}

async fn pong(session: &SecureSession, nonce: u64) -> Result<()> {
    Ok(session
        .control_sender()
        .send_wait(message(Payload::Pong(Pong {
            timestamp_us: nonce,
        })))
        .await?)
}

pub(crate) async fn select_single(session: &SecureSession, path: SessionPath) -> Result<()> {
    select(session, path, false).await?;
    log_selected(path, &[(path.detail(), None)]);
    Ok(())
}

#[cfg(feature = "assist")]
pub(crate) async fn select_kvm(session: &SecureSession, path: SessionPath) -> Result<()> {
    select(session, path, true).await
}

pub(crate) fn kvm_direct(path: SessionPath, peer: Option<IpAddr>) -> bool {
    matches!(
        path,
        SessionPath::Direct(DirectRoute::Lan | DirectRoute::Overlay)
    ) || path.direct_route().is_some() && peer.is_some_and(|ip| ip.to_canonical().is_loopback())
}

async fn select(session: &SecureSession, path: SessionPath, kvm: bool) -> Result<()> {
    let exchange = async {
        let route = match path.direct_route() {
            Some(DirectRoute::Lan) => WireRoute::Lan,
            Some(DirectRoute::Overlay) => WireRoute::Overlay,
            Some(DirectRoute::Internet) => WireRoute::Internet,
            None => WireRoute::Unspecified,
        };
        if kvm {
            if !kvm_direct(
                path,
                session.metrics().peer_addr.map(|address| address.ip()),
            ) {
                return Err(Error::Connection(
                    "keyboard and mouse sharing needs a local direct link".into(),
                ));
            }
            let open = kd_proto::v1::KvmPacket {
                transfer_id: 0,
                action: Some(kd_proto::v1::kvm_packet::Action::Open(
                    kd_proto::v1::KvmAck {
                        accepted: true,
                        ..Default::default()
                    },
                )),
            };
            session
                .control_sender()
                .send_wait(message(Payload::Kvm(open)))
                .await?;
        } else {
            ping(session, SELECT_NONCE, route).await?;
        }
        loop {
            match session.recv_control().await?.payload {
                Some(Payload::Pong(pong)) if pong.timestamp_us == SELECT_NONCE => return Ok(()),
                // A bounded RTT trial can finish before its last reply arrives.
                Some(Payload::Pong(pong)) if PROBE_NONCES.contains(&pong.timestamp_us) => {}
                _ => {
                    return Err(Error::Connection(
                        "path selection was not acknowledged".into(),
                    ));
                }
            }
        }
    };
    // Include writes in the deadline: a stalled candidate must not prevent fallback.
    tokio::time::timeout(Duration::from_secs(5), exchange)
        .await
        .map_err(|_| Error::Connection("path selection was not acknowledged".into()))?
}

pub(crate) async fn await_selection(candidate: &mut Candidate) -> Result<()> {
    receive_selection(candidate).await?;
    pong(&candidate.session, SELECT_NONCE).await
}

async fn receive_selection(candidate: &mut Candidate) -> Result<()> {
    loop {
        match candidate.session.recv_control().await?.payload {
            #[cfg(feature = "assist")]
            Some(Payload::Kvm(open))
                if open.transfer_id == 0
                    && matches!(&open.action, Some(kd_proto::v1::kvm_packet::Action::Open(ack)) if ack.accepted) =>
            {
                if !kvm_direct(candidate.path, candidate.source_ip) {
                    return Err(Error::Connection(
                        "keyboard and mouse sharing needs a local direct link".into(),
                    ));
                }
                candidate.kvm = true;
                return Ok(());
            }
            Some(Payload::Ping(ping)) if ping.timestamp_us == SELECT_NONCE => {
                if candidate.path.direct_route().is_some() {
                    let route = match WireRoute::try_from(ping.direct_route) {
                        Ok(WireRoute::Lan) => Some(DirectRoute::Lan),
                        Ok(WireRoute::Overlay) => Some(DirectRoute::Overlay),
                        Ok(WireRoute::Internet) => Some(DirectRoute::Internet),
                        _ => None,
                    };
                    if let Some(route) = route {
                        candidate.path = SessionPath::Direct(route);
                        candidate
                            .session
                            .set_initial_path_preference(candidate.path.preference());
                    }
                }
                return Ok(());
            }
            Some(Payload::Ping(ping)) if PROBE_NONCES.contains(&ping.timestamp_us) => {
                pong(&candidate.session, ping.timestamp_us).await?;
            }
            _ => {
                return Err(Error::Connection(
                    "expected authenticated path selection".into(),
                ));
            }
        }
    }
}

pub(crate) fn key_error(error: kd_session::Error) -> Error {
    match error {
        kd_session::Error::PeerKeyChanged { cached, presented } => Error::PeerKeyChanged {
            cached: cached.fingerprint(),
            presented: presented.fingerprint(),
        },
        kd_session::Error::Crypto(kd_crypto::Error::PeerKeyMismatch {
            expected,
            presented,
        }) => Error::PeerKeyChanged {
            cached: expected.fingerprint(),
            presented: presented.fingerprint(),
        },
        error => error.into(),
    }
}

pub(crate) fn message(payload: Payload) -> SessionMessage {
    SessionMessage {
        payload: Some(payload),
    }
}

pub(crate) fn preference(ip: Option<IpAddr>, interfaces: &[InterfaceAddress]) -> PathPreference {
    match ip.map(|ip| kd_overlay::classify_remote(ip, interfaces)) {
        Some(kd_overlay::CandidateSource::Lan) => PathPreference::Lan,
        Some(kd_overlay::CandidateSource::Overlay) => PathPreference::Overlay,
        _ => PathPreference::Public,
    }
}

fn accepted_direct_preference(
    ip: Option<IpAddr>,
    interfaces: &[InterfaceAddress],
) -> PathPreference {
    let Some(ip) = ip.map(|ip| ip.to_canonical()) else {
        return PathPreference::Overlay;
    };
    // A local forwarder can supply the observed address of an accepted link.
    if ip.is_loopback()
        || ip.is_unspecified()
        || ip.is_multicast()
        || kd_overlay::is_tailscale(&ip)
        || interfaces
            .iter()
            .any(|entry| entry.address.to_canonical() == ip)
    {
        return PathPreference::Overlay;
    }
    let overlays = kd_overlay::ZeroTierProvider.addresses(interfaces);
    let is_overlay = |entry: &InterfaceAddress| {
        let local = entry.address.to_canonical();
        local.is_loopback()
            || local.is_unspecified()
            || kd_overlay::is_tailscale(&local)
            || overlays.contains(&entry.address)
    };
    let (overlay, local): (Vec<_>, Vec<_>) = interfaces.iter().partition(|entry| is_overlay(entry));
    if local.iter().any(|entry| in_subnet(entry, ip)) {
        PathPreference::Lan
    } else if kd_overlay::classify(ip) == kd_overlay::CandidateSource::Public
        && !overlay.iter().any(|entry| in_subnet(entry, ip))
    {
        // A punched public path keeps its internet label.
        PathPreference::Public
    } else {
        PathPreference::Overlay
    }
}

fn in_subnet(entry: &InterfaceAddress, ip: IpAddr) -> bool {
    let local = entry.address.to_canonical();
    let prefix = if local.is_ipv4() && entry.address.is_ipv6() {
        entry.prefix_len.saturating_sub(96)
    } else {
        entry.prefix_len
    };
    let shared_bits = match (local, ip) {
        (IpAddr::V4(local), IpAddr::V4(peer)) => (local.to_bits() ^ peer.to_bits()).leading_zeros(),
        (IpAddr::V6(local), IpAddr::V6(peer)) => (local.to_bits() ^ peer.to_bits()).leading_zeros(),
        _ => return false,
    };
    shared_bits >= u32::from(prefix)
}

pub(crate) fn ranked_addresses(
    addresses: &[SocketAddr],
    interfaces: &[InterfaceAddress],
) -> Vec<(SocketAddr, PathPreference)> {
    let mut ranked: Vec<_> = addresses
        .iter()
        .map(|&address| (address, preference(Some(address.ip()), interfaces)))
        .collect();
    ranked.sort_unstable_by_key(|&(address, preference)| (preference, address));
    ranked.dedup();
    ranked
}

/// A shared identifier for a session that has no rendezvous registration.
pub(crate) fn local_session_id(session: &SecureSession) -> String {
    format!(
        "local-{}",
        base64::Engine::encode(
            &base64::prelude::BASE64_URL_SAFE_NO_PAD,
            &session.info().handshake_hash[..16]
        )
    )
}

#[cfg(test)]
mod tests;
