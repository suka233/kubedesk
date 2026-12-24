use std::{
    collections::{BTreeMap, VecDeque},
    io,
    pin::Pin,
    sync::{
        Arc, Mutex, Weak,
        atomic::{AtomicBool, AtomicU64, AtomicUsize, Ordering},
    },
    task::{Context, Poll},
    time::Duration,
};

use async_trait::async_trait;
use bytes::Bytes;
use futures::{FutureExt, task::AtomicWaker};
use hkdf::Hkdf;
use hmac::{Hmac, KeyInit, Mac};
use kd_crypto::{PublicIdentity, StreamIdGuard};
use kd_transport::{BoxRecvStream, BoxSendStream, Link, LinkMetrics};
use sha2::Sha256;
use tokio::{
    io::{AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt, ReadBuf},
    sync::{Notify, mpsc, watch},
    task::JoinHandle,
    time::Instant,
};
use zeroize::Zeroizing;

use crate::{Error, Result, Role};

const WINDOW: usize = 256 * 1024;
const CHUNK: usize = 16 * 1024;
const MAX_STREAMS: usize = 128;
const MAX_STREAM_STATES: usize = 4096;
const RECOVERY_WINDOW: Duration = Duration::from_secs(30);
const HANDSHAKE_TIMEOUT: Duration = Duration::from_secs(5);
const OVERLAY_CONFIRM_TIMEOUT: Duration = Duration::from_secs(5);
const RELAY_RTT_SAMPLES: usize = 5;
const RELAY_RTT_MAX_AGE: Duration = Duration::from_secs(6);
const DATA: u8 = 1;
const ACK: u8 = 2;
const FIN: u8 = 3;
const RESET: u8 = 4;

/// First stream header for path recovery, followed by the session identifier and challenge.
pub const RECOVERY_MAGIC: &[u8; 4] = b"KDR1";
/// Length of the complete recovery request, including its fresh challenge.
pub const RECOVERY_REQUEST_LEN: usize = 77;

/// Preference of an authenticated physical path; lower values are better.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub enum PathPreference {
    Lan,
    Public,
    Overlay,
    Relay,
}

impl PathPreference {
    fn wire(self) -> u8 {
        match self {
            Self::Lan => 0,
            Self::Overlay => 1,
            Self::Public => 2,
            Self::Relay => 3,
        }
    }
}

/// Whether the overlay saves at least 20 percent and at least five milliseconds.
pub fn overlay_is_faster(overlay: Duration, relay: Duration) -> bool {
    overlay.as_nanos() * 5 <= relay.as_nanos() * 4
        && relay.saturating_sub(overlay) >= Duration::from_millis(5)
}

/// Current physical-path state, independent of session authorization.
#[derive(Clone, Debug)]
pub struct MigrationStatus {
    pub generation: u64,
    pub connected: bool,
    /// Recovery rounds started since the current path was lost.
    pub attempt: u32,
    pub preference: PathPreference,
    pub metrics: LinkMetrics,
}

#[derive(Clone)]
struct Path {
    link: Arc<dyn Link>,
    generation: u64,
    connected: bool,
    confirm_by: Option<Instant>,
}

#[derive(Default)]
struct RttHistory {
    generation: u64,
    samples: VecDeque<(Instant, Duration)>,
}

impl RttHistory {
    fn record(&mut self, generation: u64, rtt: Duration) {
        if self.generation != generation {
            self.generation = generation;
            self.samples.clear();
        }
        if self.samples.len() == RELAY_RTT_SAMPLES {
            self.samples.pop_front();
        }
        self.samples.push_back((Instant::now(), rtt));
    }

    fn baseline(&self, generation: u64) -> Option<Duration> {
        if self.generation != generation
            || self.samples.len() != RELAY_RTT_SAMPLES
            || self.samples.front()?.0.elapsed() > RELAY_RTT_MAX_AGE
        {
            return None;
        }
        self.samples.iter().map(|&(_, rtt)| rtt).min()
    }
}

struct Registry {
    flows: BTreeMap<u64, Arc<Flow>>,
    incoming: StreamIdGuard,
    retired: BTreeMap<u64, Retired>,
}

#[derive(Clone)]
struct Retired {
    received: u64,
    owner: bool,
    video: bool,
    until: Instant,
}

pub(super) type BoundStream = (BoxSendStream, BoxRecvStream, Option<u64>);

pub(super) struct MigratingLink {
    inner: Arc<Inner>,
    accepted: tokio::sync::Mutex<mpsc::Receiver<BoundStream>>,
}

struct Inner {
    key: Zeroizing<[u8; 32]>,
    id: [u8; 32],
    role: Role,
    next: AtomicU64,
    next_generation: AtomicU64,
    path: watch::Sender<Path>,
    status: watch::Sender<MigrationStatus>,
    path_probe: watch::Sender<Option<bool>>,
    rtt: Mutex<RttHistory>,
    control_generation: watch::Sender<u64>,
    stopped: watch::Sender<bool>,
    registry: Mutex<Registry>,
    accepted: mpsc::Sender<BoundStream>,
    recovery: tokio::sync::Mutex<()>,
    handles: Mutex<Vec<JoinHandle<()>>>,
    active: Arc<AtomicUsize>,
    recoverable: AtomicBool,
    check: Notify,
}

impl Inner {
    fn spawn(&self, future: impl Future<Output = ()> + Send + 'static) {
        let mut handles = self.handles.lock().expect("migration tasks poisoned");
        if *self.stopped.borrow() {
            return;
        }
        struct Active(Arc<AtomicUsize>);
        impl Drop for Active {
            fn drop(&mut self) {
                self.0.fetch_sub(1, Ordering::SeqCst);
            }
        }
        self.active.fetch_add(1, Ordering::SeqCst);
        let active = Active(self.active.clone());
        let handle = tokio::spawn(async move {
            let _active = active;
            future.await;
        });
        handles.retain(|handle| !handle.is_finished());
        handles.push(handle);
    }

    fn close(&self, reason: &str) {
        tracing::debug!(reason, "closing resumable session link");
        self.stopped.send_replace(true);
        self.path.borrow().link.close(reason);
        for flow in self
            .registry
            .lock()
            .expect("stream registry poisoned")
            .flows
            .values()
        {
            flow.fail();
        }
    }

    fn disconnected(&self, generation: u64, reason: &'static str) {
        self.path.send_if_modified(|path| {
            if path.generation != generation || !path.connected {
                return false;
            }
            path.connected = false;
            path.link.close("physical path disconnected");
            self.status.send_modify(|status| {
                tracing::info!(role = ?self.role, generation, preference = ?status.preference, peer_addr = ?status.metrics.peer_addr, reason, "session path disconnected");
                status.connected = false;
                status.attempt = 0;
            });
            true
        });
    }

    fn confirm_control(&self, generation: u64) {
        self.control_generation.send_if_modified(|confirmed| {
            if generation <= *confirmed {
                return false;
            }
            *confirmed = generation;
            tracing::info!(role = ?self.role, generation, "session control resumed on replacement path");
            true
        });
    }

    fn mac(&self, generation: u64, role: Role, domain: &[u8], data: &[u8]) -> Hmac<Sha256> {
        let mut mac = Hmac::<Sha256>::new_from_slice(self.key.as_ref()).expect("fixed HMAC key");
        mac.update(b"kd-migration-v1");
        mac.update(&self.id);
        mac.update(&generation.to_be_bytes());
        mac.update(&[if role == Role::Controller { 0 } else { 1 }]);
        mac.update(domain);
        mac.update(data);
        mac
    }

    fn tag(&self, generation: u64, role: Role, domain: &[u8], data: &[u8]) -> [u8; 32] {
        self.mac(generation, role, domain, data)
            .finalize()
            .into_bytes()
            .into()
    }

    fn verify(&self, generation: u64, domain: &[u8], data: &[u8], tag: &[u8]) -> Result<()> {
        self.mac(generation, peer(self.role), domain, data)
            .verify_slice(tag)
            .map_err(|_| Error::Protocol("invalid migration proof"))
    }

    fn install(
        &self,
        link: Arc<dyn Link>,
        generation: u64,
        preference: PathPreference,
    ) -> Result<()> {
        // Close rejects new recovery attempts at admission. An admitted attempt
        // must still install after proving the session, since the peer may
        // already have committed to this path and retired the previous link.
        if generation <= self.path.borrow().generation {
            return Err(Error::Protocol("replayed path generation"));
        }
        let metrics = link.metrics();
        let peer_addr = metrics.peer_addr;
        let mut previous = Path {
            link,
            generation,
            connected: true,
            confirm_by: (preference == PathPreference::Overlay)
                .then(|| Instant::now() + OVERLAY_CONFIRM_TIMEOUT),
        };
        if !self.path.send_if_modified(|path| {
            if *self.stopped.borrow() {
                return false;
            }
            // Publish the generation before flow drivers can retire old video.
            // Readers must recognize those stream failures as a replacement.
            self.status.send_replace(MigrationStatus {
                generation,
                connected: true,
                attempt: 0,
                preference,
                metrics,
            });
            std::mem::swap(path, &mut previous);
            true
        }) {
            return Err(Error::Closed);
        }
        tracing::info!(role = ?self.role, from_generation = previous.generation, generation, ?preference, ?peer_addr, "session path installed");
        previous.link.close("session migrated");
        Ok(())
    }

    fn create_flow(
        self: &Arc<Self>,
        id: u64,
        video: bool,
        owner: bool,
        generation: Option<u64>,
    ) -> kd_transport::Result<(Arc<Flow>, BoxSendStream, BoxRecvStream)> {
        let mut registry = self.registry.lock().expect("stream registry poisoned");
        if *self.stopped.borrow() {
            return Err(kd_transport::Error::Closed("session stopped".into()));
        }
        registry
            .retired
            .retain(|_, retired| retired.until > Instant::now());
        if registry.flows.len() >= MAX_STREAMS
            || registry.flows.len() + registry.retired.len() >= MAX_STREAM_STATES
        {
            return Err(kd_transport::Error::StreamLimit);
        }
        if !owner {
            registry
                .incoming
                .accept(id)
                .map_err(|_| protocol("reused logical stream"))?;
        }
        let (bindings, receiver) = mpsc::channel(2);
        let flow = Arc::new(Flow {
            id,
            video,
            owner,
            bindings,
            born: generation.unwrap_or_else(|| self.path.borrow().generation),
            state: Mutex::new(FlowState::default()),
            changed: Notify::new(),
            reader: AtomicWaker::new(),
            writer: AtomicWaker::new(),
            users: AtomicUsize::new(2),
        });
        registry.flows.insert(id, flow.clone());
        drop(registry);
        let inner = self.clone();
        let driver = flow.clone();
        self.spawn(async move {
            flow_driver(inner.clone(), driver.clone(), receiver).await;
            let retired = Retired {
                received: driver
                    .state
                    .lock()
                    .expect("logical stream poisoned")
                    .received,
                owner: driver.owner,
                video: driver.video,
                until: Instant::now() + RECOVERY_WINDOW * 2,
            };
            let mut registry = inner.registry.lock().expect("stream registry poisoned");
            registry.flows.remove(&driver.id);
            registry.retired.insert(driver.id, retired);
        });
        Ok((
            flow.clone(),
            Box::new(StableSend(flow.clone())),
            Box::new(StableRecv(flow)),
        ))
    }
}

/// A weak session recovery capability. It cannot keep a dropped session alive.
#[derive(Clone)]
pub struct RecoveryHandle(Weak<Inner>);

impl RecoveryHandle {
    /// Marks an actual transport recovery round; connected path probes do not count.
    pub fn begin_attempt(&self) {
        if let Some(inner) = self.0.upgrade() {
            inner.status.send_if_modified(|status| {
                if status.connected {
                    return false;
                }
                status.attempt = status.attempt.saturating_add(1);
                true
            });
        }
    }
    /// Cancels the session immediately, without an authenticated Close exchange.
    pub fn abort(&self) {
        if let Some(inner) = self.0.upgrade() {
            inner.close("session cancelled");
        }
    }
    /// Asks a connected path for an answer now instead of waiting for the heartbeat timeout.
    pub fn check(&self) {
        if let Some(inner) = self.0.upgrade() {
            inner.check.notify_one();
        }
    }
    /// Transcript identifier used to route a replacement link to its existing session.
    pub fn id(&self) -> Option<[u8; 32]> {
        self.0.upgrade().map(|inner| inner.id)
    }

    /// Observes the latest path or returns None after the session has been dropped.
    pub fn status(&self) -> Option<MigrationStatus> {
        self.0
            .upgrade()
            .filter(|inner| !*inner.stopped.borrow() && inner.recoverable.load(Ordering::SeqCst))
            .map(|inner| {
                let mut status = inner.status.borrow().clone();
                status.metrics = inner.path.borrow().link.metrics();
                status
            })
    }

    /// Watches migrations and physical disconnections.
    pub fn subscribe(&self) -> Option<watch::Receiver<MigrationStatus>> {
        self.0.upgrade().map(|inner| inner.status.subscribe())
    }

    /// Proves the original session on a new link; only the controller initiates.
    pub async fn initiate(&self, link: Box<dyn Link>, preference: PathPreference) -> Result<()> {
        self.recover(link, Some(preference), false, None)
            .await
            .map(drop)
    }

    /// Resumes a disconnected session or authenticates a rejection with its pinned peer key.
    pub async fn resume(
        &self,
        link: Box<dyn Link>,
        preference: PathPreference,
        peer: PublicIdentity,
    ) -> Result<()> {
        self.recover(link, Some(preference), false, Some(peer))
            .await
            .map(drop)
    }

    /// Times an authenticated recovery challenge before committing an overlay upgrade.
    /// Returns false unless recent RTT samples favor moving off the connected relay.
    pub async fn try_overlay_upgrade(&self, link: Box<dyn Link>) -> Result<bool> {
        self.recover(link, Some(PathPreference::Overlay), true, None)
            .await
    }

    /// Verifies a controller's recovery without repeating user authentication.
    pub async fn accept(&self, link: Box<dyn Link>) -> Result<()> {
        self.recover(link, None, false, None).await.map(drop)
    }

    async fn recover(
        &self,
        link: Box<dyn Link>,
        preference: Option<PathPreference>,
        check_rtt: bool,
        peer: Option<PublicIdentity>,
    ) -> Result<bool> {
        let inner = self.0.upgrade().ok_or(Error::Closed)?;
        let link: Arc<dyn Link> = Arc::from(link);
        let mut guard = super::secure::CancellationGuard::new(link.clone());
        let mut stopped = inner.stopped.subscribe();
        let _recovery = inner.recovery.lock().await;
        if *stopped.borrow() || !inner.recoverable.load(Ordering::SeqCst) {
            return Err(Error::Closed);
        }
        let result = tokio::select! {
            biased;
            _ = stopped.changed() => Err(Error::Closed),
            result = tokio::time::timeout(HANDSHAKE_TIMEOUT, recovery(&inner, link.clone(), preference, check_rtt, peer)) => result.map_err(|_| Error::Timeout)?,
        };
        if matches!(result, Ok(true)) {
            guard.disarm();
        }
        result
    }
}

async fn recovery(
    inner: &Arc<Inner>,
    link: Arc<dyn Link>,
    preference: Option<PathPreference>,
    check_rtt: bool,
    peer: Option<PublicIdentity>,
) -> Result<bool> {
    if (inner.role == Role::Controller) != preference.is_some() {
        return Err(Error::Protocol("invalid recovery role"));
    }
    let mut challenge = [0; 32];
    getrandom::getrandom(&mut challenge)
        .map_err(|_| Error::Protocol("recovery entropy unavailable"))?;
    let current = inner.path.borrow().generation;
    let (mut send, mut recv) = if preference.is_some() {
        link.open_stream().await?
    } else {
        link.accept_stream().await?
    };
    let generation = if let Some(preference) = preference {
        // Even an attempt whose final acknowledgement is lost consumes its
        // generation. The responder may already have committed that attempt.
        let generation = inner
            .next_generation
            .fetch_update(Ordering::SeqCst, Ordering::SeqCst, |generation| {
                generation.checked_add(1)
            })
            .map_err(|_| Error::Protocol("path generations exhausted"))?;
        let mut hello = Vec::from(RECOVERY_MAGIC.as_slice());
        hello.extend_from_slice(&inner.id);
        hello.extend_from_slice(&generation.to_be_bytes());
        hello.push(preference.wire());
        hello.extend_from_slice(&challenge);
        let sent = Instant::now();
        send.write_all(&hello).await?;
        send.flush().await?;
        let mut response = [0; 64];
        recv.read_exact(&mut response).await?;
        hello.extend_from_slice(&response[..32]);
        if let Err(error) = inner.verify(generation, b"responder", &hello, &response[32..]) {
            if peer.is_some_and(|peer| {
                peer.verify_recovery_rejection(&hello[..RECOVERY_REQUEST_LEN], &response)
            }) {
                return Err(Error::PeerSessionLost);
            }
            return Err(error);
        }
        if check_rtt {
            let status = inner.status.borrow();
            let overlay = sent.elapsed();
            let relay = inner
                .rtt
                .lock()
                .expect("path RTT poisoned")
                .baseline(status.generation);
            let promote = status.connected
                && status.preference == PathPreference::Relay
                && relay.is_some_and(|relay| overlay_is_faster(overlay, relay));
            tracing::debug!(current_generation = status.generation, generation, ?overlay, ?relay, promote, peer_addr = ?link.metrics().peer_addr, "compared overlay with active relay");
            if !promote {
                return Ok(false);
            }
        }
        send.write_all(&inner.tag(generation, inner.role, b"controller", &hello))
            .await?;
        send.flush().await?;
        let mut committed = [0; 32];
        recv.read_exact(&mut committed).await?;
        inner.verify(generation, b"committed", &hello, &committed)?;
        inner.install(link, generation, preference)?;
        generation
    } else {
        let mut hello = [0; RECOVERY_REQUEST_LEN];
        recv.read_exact(&mut hello).await?;
        if &hello[..4] != RECOVERY_MAGIC || hello[4..36] != inner.id {
            return Err(Error::Protocol("wrong recovery session"));
        }
        let generation = u64::from_be_bytes(hello[36..44].try_into().expect("fixed generation"));
        if generation <= current {
            return Err(Error::Protocol("replayed path generation"));
        }
        let preference = match hello[44] {
            0 => PathPreference::Lan,
            1 => PathPreference::Overlay,
            2 => PathPreference::Public,
            3 => PathPreference::Relay,
            _ => return Err(Error::Protocol("invalid path preference")),
        };
        let mut transcript = hello.to_vec();
        transcript.extend_from_slice(&challenge);
        send.write_all(&challenge).await?;
        send.write_all(&inner.tag(generation, inner.role, b"responder", &transcript))
            .await?;
        send.flush().await?;
        let mut proof = [0; 32];
        recv.read_exact(&mut proof).await?;
        inner.verify(generation, b"controller", &transcript, &proof)?;
        send.write_all(&inner.tag(generation, inner.role, b"committed", &transcript))
            .await?;
        send.flush().await?;
        inner.install(link, generation, preference)?;
        generation
    };
    // Drain this stream independently of the committed path. Losing its FIN
    // must not close a link whose logical control stream can already work.
    let session = Arc::downgrade(inner);
    inner.spawn(async move {
        let drain = async {
            send.shutdown().await?;
            recv.read(&mut [0]).await
        };
        match tokio::time::timeout(HANDSHAKE_TIMEOUT, drain).await {
            Ok(Ok(0)) => {}
            Ok(Ok(_)) => {
                if let Some(inner) = session.upgrade() {
                    inner.disconnected(generation, "excess recovery data");
                }
            }
            Ok(Err(error)) => tracing::debug!(generation, %error, "recovery stream drain failed"),
            Err(_) => tracing::debug!(generation, "recovery stream drain timed out"),
        }
    });
    Ok(true)
}

impl MigratingLink {
    pub(super) fn new(
        link: Arc<dyn Link>,
        role: Role,
        id: [u8; 32],
        material: &[u8],
        control: (BoxSendStream, BoxRecvStream),
        preference: PathPreference,
        path_probe_record: Option<Vec<u8>>,
    ) -> Result<(Arc<Self>, BoxSendStream, BoxRecvStream)> {
        let mut key = Zeroizing::new([0; 32]);
        Hkdf::<Sha256>::new(Some(&id), material)
            .expand(b"kd-session-recovery-v1", key.as_mut())
            .expect("fixed HKDF length");
        let path = Path {
            link: link.clone(),
            generation: 0,
            connected: true,
            confirm_by: None,
        };
        let status = MigrationStatus {
            generation: 0,
            connected: true,
            attempt: 0,
            preference,
            metrics: link.metrics(),
        };
        let (accepted, receiver) = mpsc::channel(16);
        let inner = Arc::new(Inner {
            key,
            id,
            role,
            next: AtomicU64::new(if role == Role::Controller { 2 } else { 1 }),
            next_generation: AtomicU64::new(1),
            path: watch::channel(path).0,
            status: watch::channel(status).0,
            path_probe: watch::channel(None).0,
            rtt: Mutex::new(RttHistory::default()),
            control_generation: watch::channel(0).0,
            stopped: watch::channel(false).0,
            registry: Mutex::new(Registry {
                flows: BTreeMap::new(),
                incoming: StreamIdGuard::new(peer(role)),
                retired: BTreeMap::new(),
            }),
            accepted,
            recovery: tokio::sync::Mutex::new(()),
            handles: Mutex::new(Vec::new()),
            active: Arc::new(AtomicUsize::new(0)),
            recoverable: AtomicBool::new(true),
            check: Notify::new(),
        });
        let (flow, send, recv) = inner.create_flow(0, false, role == Role::Controller, None)?;
        let announce_path_probe = path_probe_record.is_some();
        if let Some(record) = path_probe_record {
            let mut state = flow.state.lock().expect("logical stream poisoned");
            state.next = record.len() as u64;
            state.pending.push_back(Frame {
                kind: DATA,
                offset: 0,
                data: record.into(),
            });
        }
        flow.bindings
            .try_send(Binding {
                generation: 0,
                pair: control,
                announce_path_probe,
            })
            .map_err(|_| Error::Closed)?;
        let driver = inner.clone();
        inner.spawn(async move {
            link_driver(driver).await;
        });
        Ok((
            Arc::new(Self {
                inner,
                accepted: tokio::sync::Mutex::new(receiver),
            }),
            send,
            recv,
        ))
    }

    pub(super) fn handle(&self) -> RecoveryHandle {
        RecoveryHandle(Arc::downgrade(&self.inner))
    }
    pub(super) fn status(&self) -> watch::Receiver<MigrationStatus> {
        self.inner.status.subscribe()
    }
    pub(super) fn set_initial_preference(&self, preference: PathPreference) {
        self.inner.status.send_if_modified(|status| {
            if status.generation != 0 || status.preference == preference {
                return false;
            }
            status.preference = preference;
            true
        });
    }
    pub(super) async fn peer_supports_path_probe(&self) -> bool {
        self.inner
            .path_probe
            .subscribe()
            .wait_for(Option::is_some)
            .await
            .is_ok_and(|supported| *supported == Some(true))
    }
    pub(super) fn record_rtt(&self, generation: u64, rtt: Duration) {
        self.inner
            .rtt
            .lock()
            .expect("path RTT poisoned")
            .record(generation, rtt);
    }
    pub(super) fn active_tasks(&self) -> usize {
        self.inner.active.load(Ordering::SeqCst)
    }
    pub(super) fn disable_recovery(&self) {
        self.inner.recoverable.store(false, Ordering::SeqCst);
    }
    pub(super) fn is_disconnected(&self) -> bool {
        !self.inner.path.borrow().connected
    }
    pub(super) async fn wait_for_recovery(&self) {
        drop(self.inner.recovery.lock().await);
    }
    pub(super) async fn check_requested(&self) {
        self.inner.check.notified().await;
    }
    pub(super) fn heartbeat_timed_out(&self, generation: u64) {
        self.inner
            .disconnected(generation, "session heartbeat timed out");
    }
    pub(super) async fn physical_closed(&self) {
        let link = self.inner.path.borrow().link.clone();
        link.closed().await;
    }
    pub(super) async fn stop(&self) {
        self.inner.close("session stopped");
        let handles =
            std::mem::take(&mut *self.inner.handles.lock().expect("migration tasks poisoned"));
        for handle in &handles {
            handle.abort();
        }
        for handle in handles {
            let _ = handle.await;
        }
    }

    pub(super) async fn open_channel(&self, video: bool) -> kd_transport::Result<BoundStream> {
        if *self.inner.stopped.borrow() {
            return Err(kd_transport::Error::Closed("session stopped".into()));
        }
        let id = self
            .inner
            .next
            .fetch_update(Ordering::SeqCst, Ordering::SeqCst, |id| id.checked_add(2))
            .map_err(|_| protocol("logical stream IDs exhausted"))?;
        let (flow, send, recv) = self.inner.create_flow(id, video, true, None)?;
        Ok((send, recv, video.then_some(flow.born)))
    }
    pub(super) async fn accept_channel(&self) -> kd_transport::Result<BoundStream> {
        let mut stopped = self.inner.stopped.subscribe();
        if *stopped.borrow() {
            return Err(protocol("session stopped"));
        }
        tokio::select! { pair = async { self.accepted.lock().await.recv().await } => pair.ok_or_else(|| protocol("session stopped")), _ = stopped.changed() => Err(protocol("session stopped")) }
    }
}

#[async_trait]
impl Link for MigratingLink {
    async fn open_stream(&self) -> kd_transport::Result<(BoxSendStream, BoxRecvStream)> {
        let (send, recv, _) = self.open_channel(false).await?;
        Ok((send, recv))
    }
    async fn accept_stream(&self) -> kd_transport::Result<(BoxSendStream, BoxRecvStream)> {
        let (send, recv, _) = self.accept_channel().await?;
        Ok((send, recv))
    }
    fn max_datagram_size(&self) -> Option<usize> {
        self.inner
            .path
            .borrow()
            .link
            .max_datagram_size()
            .map(|size| size.min(kd_transport::MAX_DATAGRAM_SIZE))
    }
    async fn send_datagram(&self, data: Bytes) -> kd_transport::Result<()> {
        let path = self.inner.path.borrow().clone();
        if data.len() > kd_transport::MAX_DATAGRAM_SIZE {
            return Err(kd_transport::Error::DatagramTooLarge {
                size: data.len(),
                max: kd_transport::MAX_DATAGRAM_SIZE,
            });
        }
        // Disposable updates are dropped during recovery, never queued behind input.
        if !path.connected {
            return Ok(());
        }
        if let Err(error) = path.link.send_datagram(data).await {
            if matches!(error, kd_transport::Error::DatagramTooLarge { .. }) {
                return Ok(());
            }
            self.inner
                .disconnected(path.generation, "datagram send failed");
            tracing::debug!(%error, "datagram path disconnected");
        }
        Ok(())
    }
    async fn recv_datagram(&self) -> kd_transport::Result<Bytes> {
        let mut changed = self.inner.path.subscribe();
        let mut stopped = self.inner.stopped.subscribe();
        loop {
            if *stopped.borrow() {
                return Err(protocol("session stopped"));
            }
            let path = changed.borrow_and_update().clone();
            tokio::select! {
                bytes = path.link.recv_datagram(), if path.connected => match bytes { Ok(bytes) => return Ok(bytes), Err(_) => self.inner.disconnected(path.generation, "datagram receive failed") },
                _ = changed.changed() => {}, _ = stopped.changed() => return Err(protocol("session stopped")),
            }
        }
    }
    fn metrics(&self) -> LinkMetrics {
        self.inner.path.borrow().link.metrics()
    }
    fn quic_path_stats(&self) -> Option<kd_transport::QuicPathStats> {
        self.inner.path.borrow().link.quic_path_stats()
    }
    fn close(&self, reason: &str) {
        self.inner.close(reason);
    }
    async fn closed(&self) {
        let mut stopped = self.inner.stopped.subscribe();
        while !*stopped.borrow_and_update() {
            if stopped.changed().await.is_err() {
                break;
            }
        }
    }
}

struct Binding {
    generation: u64,
    pair: (BoxSendStream, BoxRecvStream),
    announce_path_probe: bool,
}

async fn link_driver(inner: Arc<Inner>) {
    let mut path_rx = inner.path.subscribe();
    let mut stopped = inner.stopped.subscribe();
    let mut control = inner.control_generation.subscribe();
    let mut last_confirmed = 0;
    let mut recovery_deadline = None;
    loop {
        if *stopped.borrow() {
            return;
        }
        let path = path_rx.borrow_and_update().clone();
        let confirmed = *control.borrow_and_update();
        if confirmed > last_confirmed {
            last_confirmed = confirmed;
            recovery_deadline = None;
        }
        if !path.connected {
            recovery_deadline.get_or_insert_with(|| Instant::now() + RECOVERY_WINDOW);
        }
        let confirm_by = path
            .confirm_by
            .filter(|_| path.connected && confirmed < path.generation);
        tokio::select! {
            _ = async { tokio::time::sleep_until(recovery_deadline.expect("recovery deadline")).await }, if recovery_deadline.is_some() => {
                if *control.borrow() == last_confirmed {
                    tracing::info!(role = ?inner.role, generation = path.generation, "session recovery window expired");
                    inner.close("session recovery window expired");
                    return;
                }
            }
            _ = async { tokio::time::sleep_until(confirm_by.expect("confirmation deadline")).await }, if confirm_by.is_some() => {
                if *control.borrow() < path.generation {
                    inner.disconnected(path.generation, "replacement overlay did not resume the control stream");
                }
            }
            pair = path.link.accept_stream(), if path.connected => match pair {
                Ok(pair) => {
                    let inner_task = inner.clone();
                    inner.spawn(async move {
                        let result = tokio::time::timeout(HANDSHAKE_TIMEOUT, accept_binding(&inner_task, path.generation, pair)).await;
                        match result {
                            Ok(Err(kd_transport::Error::Protocol(error))) if inner_task.path.borrow().generation == path.generation => {
                                tracing::debug!(%error, "invalid logical stream binding"); inner_task.close("invalid logical stream binding");
                            }
                            Ok(Err(_)) | Err(_) => {
                                let current = inner_task.path.borrow().clone();
                                if current.generation == path.generation && current.link.closed().now_or_never().is_some() { inner_task.disconnected(path.generation, "physical path closed during stream binding"); }
                            }
                            _ => {},
                        }
                    });
                }
                Err(error) => {
                    tracing::debug!(generation = path.generation, %error, "physical stream accept failed");
                    inner.disconnected(path.generation, "physical stream accept failed");
                }
            },
            _ = path.link.closed(), if path.connected => inner.disconnected(path.generation, "physical link closed"),
            _ = control.changed() => {},
            _ = path_rx.changed() => {}, _ = stopped.changed() => return,
        }
    }
}

async fn accept_binding(
    inner: &Arc<Inner>,
    generation: u64,
    (send, mut recv): (BoxSendStream, BoxRecvStream),
) -> kd_transport::Result<()> {
    let mut header = [0; 41];
    recv.read_exact(&mut header).await?;
    inner
        .verify(generation, b"binding", &header[..9], &header[9..])
        .map_err(|_| protocol("invalid binding proof"))?;
    if inner.path.borrow().generation != generation {
        return Ok(());
    }
    let id = u64::from_be_bytes(header[..8].try_into().expect("fixed stream ID"));
    if header[8] > 1 {
        return Err(protocol("invalid stream class"));
    }
    let video = header[8] == 1;
    let existing = inner
        .registry
        .lock()
        .expect("stream registry poisoned")
        .flows
        .get(&id)
        .cloned();
    let retired = inner
        .registry
        .lock()
        .expect("stream registry poisoned")
        .retired
        .get(&id)
        .cloned();
    if let Some(retired) = retired.filter(|retired| retired.until > Instant::now()) {
        if retired.owner || retired.video != video {
            return Err(protocol("conflicting retired stream binding"));
        }
        let _ = reply_retired(inner, generation, id, retired.received, send, recv).await;
        return Ok(());
    }
    let flow = match existing {
        Some(flow) if !flow.owner && flow.video == video => flow,
        Some(_) => return Err(protocol("conflicting stream binding")),
        None => {
            let (flow, app_send, app_recv) =
                inner.create_flow(id, video, false, Some(generation))?;
            if inner
                .accepted
                .try_send((app_send, app_recv, video.then_some(flow.born)))
                .is_err()
            {
                flow.fail();
                return Ok(());
            }
            flow
        }
    };
    let binding = Binding {
        generation,
        pair: (send, recv),
        announce_path_probe: false,
    };
    match flow.bindings.try_send(binding) {
        Ok(()) => Ok(()),
        Err(mpsc::error::TrySendError::Closed(binding)) => {
            let received = flow.state.lock().expect("logical stream poisoned").received;
            let _ = reply_retired(
                inner,
                generation,
                id,
                received,
                binding.pair.0,
                binding.pair.1,
            )
            .await;
            Ok(())
        }
        Err(_) => Err(protocol("duplicate stream binding")),
    }
}

async fn reply_retired(
    inner: &Inner,
    generation: u64,
    id: u64,
    received: u64,
    mut send: BoxSendStream,
    mut recv: BoxRecvStream,
) -> kd_transport::Result<()> {
    // Keep the last receive offset after application handles disappear. A FIN
    // acknowledgement may have been lost with the previous physical path.
    for frame in [
        Frame {
            kind: ACK,
            offset: received,
            data: Bytes::new(),
        },
        Frame {
            kind: RESET,
            offset: 0,
            data: Bytes::new(),
        },
    ] {
        write_frame(inner, id, generation, &frame, &mut send).await?;
    }
    send.shutdown().await?;
    let mut chunk = [0; 8192];
    while recv.read(&mut chunk).await? != 0 {}
    Ok(())
}

struct Flow {
    id: u64,
    video: bool,
    owner: bool,
    born: u64,
    state: Mutex<FlowState>,
    changed: Notify,
    reader: AtomicWaker,
    writer: AtomicWaker,
    users: AtomicUsize,
    bindings: mpsc::Sender<Binding>,
}

#[derive(Default)]
struct FlowState {
    pending: VecDeque<Frame>,
    next: u64,
    acked: u64,
    written: u64,
    incoming: VecDeque<Bytes>,
    buffered: usize,
    received: u64,
    sent_fin: bool,
    received_fin: bool,
    failed: bool,
}

#[derive(Clone)]
struct Frame {
    kind: u8,
    offset: u64,
    data: Bytes,
}
impl Frame {
    fn end(&self) -> u64 {
        self.offset
            + if self.kind == FIN {
                1
            } else {
                self.data.len() as u64
            }
    }
}

impl Flow {
    fn fail(&self) {
        self.state.lock().expect("logical stream poisoned").failed = true;
        self.reader.wake();
        self.writer.wake();
        self.changed.notify_waiters();
    }
    fn release(&self) {
        if self.users.fetch_sub(1, Ordering::SeqCst) == 1 {
            self.fail();
        }
    }
}

struct StableSend(Arc<Flow>);
impl AsyncWrite for StableSend {
    fn poll_write(
        self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        bytes: &[u8],
    ) -> Poll<io::Result<usize>> {
        let flow = &self.0;
        flow.writer.register(cx.waker());
        let mut state = flow.state.lock().expect("logical stream poisoned");
        if state.failed || state.sent_fin {
            return Poll::Ready(Err(stream_closed()));
        }
        if bytes.is_empty() {
            return Poll::Ready(Ok(0));
        }
        let available = WINDOW.saturating_sub((state.next - state.acked) as usize);
        if available == 0 {
            return Poll::Pending;
        }
        let length = bytes.len().min(CHUNK).min(available);
        let offset = state.next;
        let Some(next) = offset.checked_add(length as u64) else {
            return Poll::Ready(Err(stream_closed()));
        };
        state.next = next;
        state.pending.push_back(Frame {
            kind: DATA,
            offset,
            data: Bytes::copy_from_slice(&bytes[..length]),
        });
        drop(state);
        flow.changed.notify_waiters();
        Poll::Ready(Ok(length))
    }
    fn poll_flush(self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<io::Result<()>> {
        self.0.writer.register(cx.waker());
        let state = self.0.state.lock().expect("logical stream poisoned");
        if state.written == state.next {
            Poll::Ready(Ok(()))
        } else if state.failed {
            Poll::Ready(Err(stream_closed()))
        } else {
            Poll::Pending
        }
    }
    fn poll_shutdown(self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<io::Result<()>> {
        let flow = &self.0;
        flow.writer.register(cx.waker());
        let mut state = flow.state.lock().expect("logical stream poisoned");
        if state.sent_fin {
            return if state.acked == state.next {
                Poll::Ready(Ok(()))
            } else if state.failed {
                Poll::Ready(Err(stream_closed()))
            } else {
                Poll::Pending
            };
        }
        if state.failed {
            return Poll::Ready(Err(stream_closed()));
        }
        if state.next - state.acked >= WINDOW as u64 {
            return Poll::Pending;
        }
        let offset = state.next;
        state.next = state.next.checked_add(1).ok_or_else(stream_closed)?;
        state.sent_fin = true;
        state.pending.push_back(Frame {
            kind: FIN,
            offset,
            data: Bytes::new(),
        });
        drop(state);
        flow.changed.notify_waiters();
        Poll::Pending
    }
}
impl Drop for StableSend {
    fn drop(&mut self) {
        self.0.release();
    }
}

struct StableRecv(Arc<Flow>);
impl AsyncRead for StableRecv {
    fn poll_read(
        self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        output: &mut ReadBuf<'_>,
    ) -> Poll<io::Result<()>> {
        let flow = &self.0;
        flow.reader.register(cx.waker());
        let mut state = flow.state.lock().expect("logical stream poisoned");
        if output.remaining() == 0 {
            return Poll::Ready(Ok(()));
        }
        if let Some(bytes) = state.incoming.front_mut() {
            let length = output.remaining().min(bytes.len());
            output.put_slice(&bytes.split_to(length));
            if bytes.is_empty() {
                state.incoming.pop_front();
            }
            state.buffered -= length;
            drop(state);
            flow.changed.notify_waiters();
            return Poll::Ready(Ok(()));
        }
        if state.received_fin {
            Poll::Ready(Ok(()))
        } else if state.failed {
            Poll::Ready(Err(stream_closed()))
        } else {
            Poll::Pending
        }
    }
}
impl Drop for StableRecv {
    fn drop(&mut self) {
        self.0.release();
    }
}

async fn flow_driver(inner: Arc<Inner>, flow: Arc<Flow>, mut bindings: mpsc::Receiver<Binding>) {
    let mut changed = inner.path.subscribe();
    let mut stopped = inner.stopped.subscribe();
    let mut initial = true;
    loop {
        if *stopped.borrow() {
            break;
        }
        let path = changed.borrow_and_update().clone();
        if flow.state.lock().expect("logical stream poisoned").failed
            || (flow.video && flow.born != path.generation)
        {
            break;
        }
        let binding = if initial && flow.id == 0 {
            initial = false;
            bindings.recv().await
        } else if flow.owner && path.connected {
            let bind = async {
                let (mut send, recv) = path.link.open_stream().await?;
                let mut header = flow.id.to_be_bytes().to_vec();
                header.push(u8::from(flow.video));
                let tag = inner.tag(path.generation, inner.role, b"binding", &header);
                send.write_all(&header).await?;
                send.write_all(&tag).await?;
                send.flush().await?;
                Ok::<_, kd_transport::Error>(Binding {
                    generation: path.generation,
                    pair: (send, recv),
                    announce_path_probe: false,
                })
            };
            tokio::select! {
                result = bind => match result { Ok(binding) => Some(binding), Err(_) => { inner.disconnected(path.generation, "physical stream open failed"); None } },
                _ = changed.changed() => continue, _ = stopped.changed() => break,
            }
        } else {
            tokio::select! { binding = bindings.recv() => binding, _ = changed.changed() => continue, _ = stopped.changed() => break, _ = flow.changed.notified() => continue }
        };
        let Some(binding) = binding else {
            continue;
        };
        // A peer's binding can arrive before this driver has seen the path that
        // carries it. Mark that path seen, so its notification cannot abandon it.
        let path = changed.borrow_and_update().clone();
        if binding.generation != path.generation {
            continue;
        }
        let generation = binding.generation;
        tracing::trace!(
            stream = flow.id,
            generation,
            owner = flow.owner,
            "binding reliable channel"
        );
        let (mut send, mut recv) = binding.pair;
        let io = async {
            tokio::try_join!(
                write_frames(
                    &inner,
                    &flow,
                    generation,
                    binding.announce_path_probe,
                    &mut send
                ),
                read_frames(&inner, &flow, generation, &mut recv)
            )
            .map(|_| ())
        };
        tokio::select! {
            result = io => {
                if inner.path.borrow().generation != generation { continue; }
                if flow.state.lock().expect("logical stream poisoned").failed { break; }
                match result {
                    Err(kd_transport::Error::Protocol(error)) => { tracing::debug!(stream = flow.id, %error, "reliable channel rejected"); inner.close("invalid reliable channel frame"); },
                    Err(_) => {
                        if path.link.closed().now_or_never().is_some() { inner.disconnected(generation, "physical link closed during stream I/O"); }
                        else if flow.id == 0 && path.confirm_by.is_some() && *inner.control_generation.borrow() < generation {
                            inner.disconnected(generation, "replacement overlay control stream failed before confirmation");
                        }
                        else {
                            // A peer that moves to another path drops its streams on this one,
                            // which can arrive before the new path does.
                            tokio::select! {
                                _ = changed.changed() => {}
                                _ = path.link.closed() => inner.disconnected(generation, "physical link closed during stream I/O"),
                                _ = stopped.changed() => break,
                                _ = tokio::time::sleep(HANDSHAKE_TIMEOUT) => { flow.fail(); break; }
                            }
                        }
                    },
                    Ok(()) => break,
                }
            }
            _ = changed.changed() => {}, _ = stopped.changed() => break,
        }
        // A failed physical path is retried only after a new generation arrives.
        if !inner.path.borrow().connected {
            tokio::select! { _ = changed.changed() => {}, _ = stopped.changed() => break, _ = flow.changed.notified() => {} }
        }
    }
    flow.fail();
}

async fn write_frames(
    inner: &Inner,
    flow: &Flow,
    generation: u64,
    mut announce_path_probe: bool,
    send: &mut BoxSendStream,
) -> kd_transport::Result<()> {
    let mut cursor = flow.state.lock().expect("logical stream poisoned").acked;
    let mut last_ack = None;
    loop {
        let changed = flow.changed.notified();
        tokio::pin!(changed);
        changed.as_mut().enable();
        let frame = {
            let state = flow.state.lock().expect("logical stream poisoned");
            if announce_path_probe {
                // Legacy senders start with ACK. An empty encrypted record sent
                // first is consumed transparently by a legacy Control decoder.
                announce_path_probe = false;
                state.pending.front().cloned()
            } else if last_ack != Some(state.received) {
                Some(Frame {
                    kind: ACK,
                    offset: state.received,
                    data: Bytes::new(),
                })
            } else if state.failed {
                Some(Frame {
                    kind: RESET,
                    offset: 0,
                    data: Bytes::new(),
                })
            } else {
                state
                    .pending
                    .iter()
                    .find(|frame| frame.end() > cursor)
                    .cloned()
            }
        };
        if let Some(frame) = frame {
            tracing::trace!(
                stream = flow.id,
                generation,
                kind = frame.kind,
                offset = frame.offset,
                size = frame.data.len(),
                "writing reliable frame"
            );
            write_frame(inner, flow.id, generation, &frame, send).await?;
            match frame.kind {
                ACK => last_ack = Some(frame.offset),
                RESET => {
                    send.shutdown().await?;
                    return Ok(());
                }
                _ => {
                    cursor = frame.end();
                    let mut state = flow.state.lock().expect("logical stream poisoned");
                    state.written = state.written.max(cursor);
                    flow.writer.wake();
                }
            }
            tokio::task::yield_now().await;
        } else {
            changed.await;
        }
    }
}

async fn write_frame(
    inner: &Inner,
    id: u64,
    generation: u64,
    frame: &Frame,
    send: &mut BoxSendStream,
) -> kd_transport::Result<()> {
    let mut bytes = id.to_be_bytes().to_vec();
    bytes.push(frame.kind);
    bytes.extend_from_slice(&frame.offset.to_be_bytes());
    bytes.extend_from_slice(&(frame.data.len() as u32).to_be_bytes());
    bytes.extend_from_slice(&frame.data);
    let tag = inner.tag(generation, inner.role, b"frame", &bytes);
    send.write_all(&bytes[8..]).await?;
    send.write_all(&tag).await?;
    send.flush().await?;
    Ok(())
}

async fn read_frames(
    inner: &Inner,
    flow: &Flow,
    generation: u64,
    recv: &mut BoxRecvStream,
) -> kd_transport::Result<()> {
    let mut read_path_probe = flow.id == 0 && generation == 0 && inner.role == Role::Controller;
    loop {
        let mut header = [0; 13];
        if let Err(error) = recv.read_exact(&mut header).await {
            return if flow.state.lock().expect("logical stream poisoned").failed {
                Ok(())
            } else {
                Err(error.into())
            };
        }
        let kind = header[0];
        let offset = u64::from_be_bytes(header[1..9].try_into().expect("fixed offset"));
        let length = u32::from_be_bytes(header[9..].try_into().expect("fixed length")) as usize;
        if length > CHUNK
            || !matches!(kind, DATA | ACK | FIN | RESET)
            || (kind != DATA && length != 0)
            || (kind == DATA && length == 0)
        {
            return Err(protocol("invalid reliable frame"));
        }
        let mut data = vec![0; length];
        recv.read_exact(&mut data).await?;
        let mut tag = [0; 32];
        recv.read_exact(&mut tag).await?;
        let mut authenticated = flow.id.to_be_bytes().to_vec();
        authenticated.extend_from_slice(&header);
        authenticated.extend_from_slice(&data);
        inner
            .verify(generation, b"frame", &authenticated, &tag)
            .map_err(|_| protocol("invalid reliable frame MAC"))?;
        if read_path_probe {
            read_path_probe = false;
            inner.path_probe.send_replace(Some(kind == DATA));
        }
        tracing::trace!(
            stream = flow.id,
            generation,
            kind,
            offset,
            length,
            "received reliable frame"
        );
        loop {
            let changed = flow.changed.notified();
            tokio::pin!(changed);
            changed.as_mut().enable();
            let processed = process_frame(flow, kind, offset, &data)?;
            if processed {
                break;
            }
            changed.await;
        }
        if flow.id == 0 && kind == ACK && generation != 0 {
            inner.confirm_control(generation);
        }
        tokio::task::yield_now().await;
    }
}

fn process_frame(flow: &Flow, kind: u8, offset: u64, data: &[u8]) -> kd_transport::Result<bool> {
    let mut state = flow.state.lock().expect("logical stream poisoned");
    if state.failed {
        return Ok(true);
    }
    match kind {
        ACK => {
            if offset > state.next {
                return Err(protocol("acknowledgement exceeds sent bytes"));
            }
            if offset > state.acked {
                state.acked = offset;
                while state
                    .pending
                    .front()
                    .is_some_and(|frame| frame.end() <= offset)
                {
                    state.pending.pop_front();
                }
                if let Some(frame) = state.pending.front_mut()
                    && frame.offset < offset
                {
                    let _ = frame.data.split_to((offset - frame.offset) as usize);
                    frame.offset = offset;
                }
                flow.writer.wake();
            }
        }
        DATA | FIN => {
            if offset > state.received {
                return Err(protocol("gap in reliable channel"));
            }
            let end = offset
                .checked_add(if kind == FIN { 1 } else { data.len() as u64 })
                .ok_or_else(|| protocol("reliable offset overflow"))?;
            if end > state.received {
                if state.received_fin {
                    return Err(protocol("data after channel FIN"));
                }
                if kind == FIN {
                    state.received_fin = true;
                } else {
                    let remaining = &data[(state.received - offset) as usize..];
                    if state.buffered + remaining.len() > WINDOW {
                        return Ok(false);
                    }
                    state.incoming.push_back(Bytes::copy_from_slice(remaining));
                    state.buffered += remaining.len();
                }
                state.received = end;
                flow.reader.wake();
            }
        }
        RESET => {
            drop(state);
            flow.fail();
            return Ok(true);
        }
        _ => return Err(protocol("unknown reliable frame")),
    }
    drop(state);
    flow.changed.notify_waiters();
    Ok(true)
}

fn peer(role: Role) -> Role {
    if role == Role::Controller {
        Role::Device
    } else {
        Role::Controller
    }
}
fn protocol(message: &str) -> kd_transport::Error {
    kd_transport::Error::Protocol(message.into())
}
fn stream_closed() -> io::Error {
    io::Error::new(io::ErrorKind::BrokenPipe, "logical channel closed")
}

pub(super) async fn next_status(
    status: &mut Option<watch::Receiver<MigrationStatus>>,
) -> MigrationStatus {
    match status {
        None => std::future::pending().await,
        Some(status) => {
            if status.changed().await.is_err() {
                std::future::pending::<()>().await;
            }
            status.borrow_and_update().clone()
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use futures::FutureExt;

    #[tokio::test]
    async fn recovery_rejection_requires_the_pinned_key_and_current_request() {
        let (left, right) = kd_testkit::memory_link_pair(Default::default()).unwrap();
        let (control, _remote) = tokio::join!(left.open_stream(), right.accept_stream());
        let (controller, _send, _recv) = MigratingLink::new(
            Arc::from(left),
            Role::Controller,
            [1; 32],
            b"test recovery material",
            control.unwrap(),
            PathPreference::Relay,
            None,
        )
        .unwrap();
        let peer = kd_crypto::DeviceIdentity::from_seed([2; 32]);
        let other = kd_crypto::DeviceIdentity::from_seed([3; 32]);
        let mut previous_request = [0; RECOVERY_REQUEST_LEN];
        for (signer, replay, expected) in [
            (&other, false, false),
            (&peer, true, false),
            (&peer, false, true),
        ] {
            let (left, right) = kd_testkit::memory_link_pair(Default::default()).unwrap();
            let handle = controller.handle();
            let proof = async {
                let (mut send, mut recv) = right.accept_stream().await.unwrap();
                let mut request = [0; RECOVERY_REQUEST_LEN];
                recv.read_exact(&mut request).await.unwrap();
                let signature = signer.sign_recovery_rejection(if replay {
                    &previous_request
                } else {
                    &request
                });
                previous_request = request;
                send.write_all(&signature).await.unwrap();
                send.flush().await.unwrap();
            };
            let (result, ()) = tokio::join!(
                handle.resume(left, PathPreference::Relay, peer.public_identity()),
                proof
            );
            assert_eq!(matches!(result, Err(Error::PeerSessionLost)), expected);
            assert!(result.is_err());
        }
        controller.stop().await;
    }

    /// The peer drops its streams on the old path before this side knows the new one.
    #[tokio::test(start_paused = true)]
    async fn channels_survive_a_peer_that_moves_first() {
        let (a, b) = kd_testkit::memory_link_pair(Default::default()).unwrap();
        let (control_a, control_b) = tokio::join!(a.open_stream(), b.accept_stream());
        let old: Arc<dyn Link> = Arc::from(b);
        let start = |link, role, control: kd_transport::Result<_>| {
            let (id, key) = ([1; 32], b"test recovery material");
            let control = control.unwrap();
            MigratingLink::new(link, role, id, key, control, PathPreference::Relay, None).unwrap()
        };
        let (controller, _send_a, _recv_a) = start(Arc::from(a), Role::Controller, control_a);
        let (device, _send_b, _recv_b) = start(old.clone(), Role::Device, control_b);
        let (mut send, _reply) = controller.open_stream().await.unwrap();
        send.write_all(b"before").await.unwrap();
        let (_answer, mut recv) = device.accept_stream().await.unwrap();
        let mut text = [0; 6];
        recv.read_exact(&mut text).await.unwrap();

        let (a, b) = kd_testkit::memory_link_pair(Default::default()).unwrap();
        // The old link stays open for as long as its close is on the way.
        device.inner.path.send_modify(|path| {
            path.link = Arc::from(b);
            path.generation = 1;
        });
        tokio::time::sleep(Duration::from_millis(100)).await;
        let link = Arc::from(a);
        controller
            .inner
            .install(link, 1, PathPreference::Lan)
            .unwrap();
        send.write_all(b"after!").await.unwrap();
        recv.read_exact(&mut text).await.unwrap();
        assert_eq!(&text, b"after!");
        drop(old);
        tokio::join!(controller.stop(), device.stop());
    }

    #[test]
    fn overlay_upgrade_requires_both_exact_thresholds() {
        let ms = Duration::from_millis;
        let ns = Duration::from_nanos(1);
        assert!(overlay_is_faster(ms(20), ms(25)));
        assert!(!overlay_is_faster(ms(20) + ns, ms(25)));
        assert!(overlay_is_faster(ms(5), ms(10)));
        assert!(!overlay_is_faster(ms(5) + ns, ms(10)));
        assert!(overlay_is_faster(ms(80), ms(100)));
        assert!(!overlay_is_faster(ms(80) + ns, ms(100)));
        assert!(!overlay_is_faster(ms(20), ms(19)));
    }

    #[tokio::test(start_paused = true)]
    async fn overlay_challenge_commits_only_when_authentic_and_materially_faster() {
        let (a, b) = kd_testkit::memory_link_pair(Default::default()).unwrap();
        let (control_a, control_b) = tokio::join!(a.open_stream(), b.accept_stream());
        let id = [1; 32];
        let key = b"test recovery material";
        let (controller, _send_a, _recv_a) = MigratingLink::new(
            Arc::from(a),
            Role::Controller,
            id,
            key,
            control_a.unwrap(),
            PathPreference::Relay,
            None,
        )
        .unwrap();
        let (device, _send_b, _recv_b) = MigratingLink::new(
            Arc::from(b),
            Role::Device,
            id,
            key,
            control_b.unwrap(),
            PathPreference::Relay,
            None,
        )
        .unwrap();
        assert!(!controller.peer_supports_path_probe().await);
        let (controller_handle, device_handle) = (controller.handle(), device.handle());
        for (relay_samples, latency, migrated) in [
            (&[][..], 5, false),
            (&[45, 45, 45, 45, 561][..], 20, false),
            (&[100; RELAY_RTT_SAMPLES][..], 47, false),
            (&[100; RELAY_RTT_SAMPLES][..], 10, true),
        ] {
            for &rtt in relay_samples {
                controller.record_rtt(0, Duration::from_millis(rtt));
                tokio::time::sleep(Duration::from_millis(500)).await;
            }
            let (a, b) = kd_testkit::memory_link_pair(kd_testkit::MemoryOptions {
                one_way_latency: Duration::from_millis(latency),
                ..Default::default()
            })
            .unwrap();
            let (tried, accepted) = tokio::join!(
                controller_handle.try_overlay_upgrade(a),
                device_handle.accept(b)
            );
            assert_eq!(tried.unwrap(), migrated);
            assert_eq!(accepted.is_ok(), migrated);
            for side in [&controller_handle, &device_handle] {
                let status = side.status().unwrap();
                assert!(status.connected);
                assert_eq!(
                    status.preference,
                    if migrated {
                        PathPreference::Overlay
                    } else {
                        PathPreference::Relay
                    }
                );
                assert_eq!(status.generation == 0, !migrated);
            }
        }
        tokio::join!(controller.stop(), device.stop());
    }

    #[tokio::test(start_paused = true)]
    async fn relay_rtt_baseline_ignores_stale_and_previous_path_samples() {
        let mut history = RttHistory::default();
        let rtt = Duration::from_millis(45);
        for _ in 0..RELAY_RTT_SAMPLES - 1 {
            history.record(0, rtt);
        }
        assert!(history.baseline(0).is_none());
        history.record(0, rtt * 10);
        assert_eq!(history.baseline(0), Some(rtt));
        assert!(history.baseline(1).is_none());
        tokio::time::advance(RELAY_RTT_MAX_AGE + Duration::from_millis(1)).await;
        assert!(history.baseline(0).is_none());
        history.record(1, rtt);
        assert!(history.baseline(1).is_none());
    }

    fn flow() -> Arc<Flow> {
        let (bindings, _) = mpsc::channel(2);
        Arc::new(Flow {
            id: 2,
            video: false,
            owner: true,
            born: 0,
            state: Mutex::new(FlowState::default()),
            changed: Notify::new(),
            reader: AtomicWaker::new(),
            writer: AtomicWaker::new(),
            users: AtomicUsize::new(2),
            bindings,
        })
    }

    #[test]
    fn cumulative_offsets_suppress_duplicates_and_reject_gaps_and_impossible_acks() {
        let flow = flow();
        assert!(process_frame(&flow, DATA, 0, b"abc").unwrap());
        assert!(process_frame(&flow, DATA, 0, b"abc").unwrap());
        assert!(process_frame(&flow, DATA, 1, b"bcdef").unwrap());
        {
            let state = flow.state.lock().unwrap();
            assert_eq!(state.received, 6);
            assert_eq!(state.buffered, 6);
            assert_eq!(
                state.incoming.iter().flatten().copied().collect::<Vec<_>>(),
                b"abcdef"
            );
        }
        assert!(process_frame(&flow, DATA, 7, b"gap").is_err());
        assert!(process_frame(&flow, FIN, 6, b"").unwrap());
        assert!(process_frame(&flow, FIN, 6, b"").unwrap());
        assert!(process_frame(&flow, DATA, 7, b"after FIN").is_err());
        let mut state = flow.state.lock().unwrap();
        state.next = 8;
        state.pending.push_back(Frame {
            kind: DATA,
            offset: 0,
            data: Bytes::from_static(b"abcdefgh"),
        });
        drop(state);
        assert!(process_frame(&flow, ACK, 9, b"").is_err());
        assert!(process_frame(&flow, ACK, 3, b"").unwrap());
        assert!(process_frame(&flow, ACK, 2, b"").unwrap());
        let state = flow.state.lock().unwrap();
        assert_eq!(state.acked, 3);
        assert_eq!(state.pending[0].offset, 3);
        assert_eq!(state.pending[0].data, b"defgh".as_slice());
    }

    #[tokio::test]
    async fn persistent_receive_window_backpressures_without_acknowledging_unstored_bytes() {
        let flow = flow();
        let bytes = vec![1; CHUNK];
        for offset in (0..WINDOW).step_by(CHUNK) {
            assert!(process_frame(&flow, DATA, offset as u64, &bytes).unwrap());
        }
        assert!(!process_frame(&flow, DATA, WINDOW as u64, &bytes).unwrap());
        assert_eq!(flow.state.lock().unwrap().received, WINDOW as u64);
        let mut receiver = StableRecv(flow.clone());
        let mut chunk = vec![0; CHUNK];
        receiver.read_exact(&mut chunk).await.unwrap();
        assert!(process_frame(&flow, DATA, WINDOW as u64, &bytes).unwrap());
        assert_eq!(flow.state.lock().unwrap().buffered, WINDOW);
        assert_eq!(chunk, bytes);
    }

    #[tokio::test]
    async fn flush_tracks_physical_writes_fin_waits_for_ack_and_reset_preserves_received_tail() {
        let flow = flow();
        let mut sender = StableSend(flow.clone());
        sender.write_all(b"tail").await.unwrap();
        assert!(sender.flush().now_or_never().is_none());
        flow.state.lock().unwrap().written = 4;
        sender.flush().await.unwrap();
        assert!(sender.shutdown().now_or_never().is_none());
        process_frame(&flow, ACK, 5, b"").unwrap();
        sender.shutdown().await.unwrap();
        process_frame(&flow, DATA, 0, b"tail").unwrap();
        process_frame(&flow, FIN, 4, b"").unwrap();
        process_frame(&flow, RESET, 0, b"").unwrap();
        let mut receiver = StableRecv(flow.clone());
        let mut bytes = [0; 4];
        receiver.read_exact(&mut bytes).await.unwrap();
        assert_eq!(&bytes, b"tail");
        assert_eq!(receiver.read(&mut [0]).await.unwrap(), 0);
        sender.shutdown().await.unwrap();
    }

    #[tokio::test]
    async fn retired_stream_acknowledges_a_replayed_fin_without_opening_an_application_channel() {
        let (a, b) = kd_testkit::memory_link_pair(Default::default()).unwrap();
        let (control_a, control_b) = tokio::join!(a.open_stream(), b.accept_stream());
        let (left, _send_a, _recv_a) = MigratingLink::new(
            Arc::from(a),
            Role::Controller,
            [1; 32],
            b"test recovery material",
            control_a.unwrap(),
            PathPreference::Relay,
            None,
        )
        .unwrap();
        let (right, _send_b, _recv_b) = MigratingLink::new(
            Arc::from(b),
            Role::Device,
            [1; 32],
            b"test recovery material",
            control_b.unwrap(),
            PathPreference::Relay,
            None,
        )
        .unwrap();
        {
            let mut registry = right.inner.registry.lock().unwrap();
            registry.incoming.accept(2).unwrap();
            registry.retired.insert(
                2,
                Retired {
                    received: 4,
                    owner: false,
                    video: false,
                    until: Instant::now() + RECOVERY_WINDOW * 2,
                },
            );
        }
        let (mut sender, _receiver) = left.open_stream().await.unwrap();
        sender.write_all(b"end").await.unwrap();
        tokio::time::timeout(Duration::from_secs(1), sender.shutdown())
            .await
            .unwrap()
            .unwrap();
        assert!(
            tokio::time::timeout(Duration::from_millis(20), right.accept_stream())
                .await
                .is_err()
        );
        tokio::join!(left.stop(), right.stop());
        assert_eq!(left.active_tasks(), 0);
        assert_eq!(right.active_tasks(), 0);
    }

    #[tokio::test]
    async fn resetting_one_logical_stream_keeps_other_streams_and_the_physical_path_alive() {
        let (a, b) = kd_testkit::memory_link_pair(Default::default()).unwrap();
        let (control_a, control_b) = tokio::join!(a.open_stream(), b.accept_stream());
        let (left, _send_a, _recv_a) = MigratingLink::new(
            Arc::from(a),
            Role::Controller,
            [1; 32],
            b"test recovery material",
            control_a.unwrap(),
            PathPreference::Relay,
            None,
        )
        .unwrap();
        let (right, _send_b, _recv_b) = MigratingLink::new(
            Arc::from(b),
            Role::Device,
            [1; 32],
            b"test recovery material",
            control_b.unwrap(),
            PathPreference::Relay,
            None,
        )
        .unwrap();
        tokio::time::timeout(Duration::from_secs(2), async {
            let (mut sender, receiver) = left.open_stream().await.unwrap();
            sender.write_all(b"old").await.unwrap();
            sender.flush().await.unwrap();
            let (reply, mut received) = right.accept_stream().await.unwrap();
            let mut old = [0; 3];
            received.read_exact(&mut old).await.unwrap();
            assert_eq!(&old, b"old");
            drop((sender, receiver));
            assert!(received.read(&mut [0]).await.is_err());
            drop((reply, received));
            let (mut sender, _receiver) = left.open_stream().await.unwrap();
            sender.write_all(b"still live").await.unwrap();
            sender.flush().await.unwrap();
            let (_reply, mut received) = right.accept_stream().await.unwrap();
            let mut bytes = [0; 10];
            received.read_exact(&mut bytes).await.unwrap();
            assert_eq!(&bytes, b"still live");
            assert!(left.handle().status().unwrap().connected);
            assert_eq!(left.handle().status().unwrap().generation, 0);
        })
        .await
        .unwrap();
        tokio::join!(left.stop(), right.stop());
        assert_eq!(left.active_tasks(), 0);
        assert_eq!(right.active_tasks(), 0);
    }
}
