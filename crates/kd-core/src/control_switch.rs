use std::{
    collections::HashMap,
    future::Future,
    net::SocketAddr,
    sync::{
        Arc, Mutex,
        atomic::{AtomicU64, Ordering},
    },
    time::{Duration, SystemTime},
};

use kd_crypto::PublicIdentity;
use kd_proto::v1::{
    self as wire, ControlSwitch, SwitchOffer, SwitchOutcome, control_switch::Payload,
    switch_offer::Target,
};
use kd_session::runtime::{
    SWITCH_PERMISSIONS, SessionEnd, SwitchChannel, ViewerHandle, WindowsSessionPhase,
    windows_console_user,
};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use tokio::{
    sync::{broadcast, oneshot, watch},
    time::{Instant, timeout_at},
};
use zeroize::Zeroizing;

use crate::{Approval, HostEvent, Node, PeerInfo};

mod handoff;
pub use handoff::{SwitchEndpoint, SwitchEndpointAddress};

const DECISION_TTL: Duration = Duration::from_secs(30);
const CREDENTIAL_TTL: Duration = Duration::from_secs(60);
const SEND_TIMEOUT: Duration = Duration::from_secs(3);

type SwitchResult<T> = std::result::Result<T, SwitchError>;

/// Outcome of a role-switch attempt, or the reason it cannot start.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize, thiserror::Error)]
#[serde(rename_all = "snake_case")]
pub enum SwitchError {
    /// The local client does not implement desktop role switching.
    #[error("This client cannot switch control direction")]
    UnsupportedPlatform,
    /// The peer did not advertise the capability on this session.
    #[error("The peer cannot switch control direction in this session")]
    PeerUnsupported,
    /// The local host cannot accept the reverse session under its current policy.
    #[error("The local host is unavailable for reverse control")]
    HostUnavailable,
    /// Another request or a local operation already owns the session.
    #[error("A control switch is already in progress")]
    Busy,
    /// The local user at the receiving desktop rejected the request.
    #[error("The request was declined")]
    Declined,
    /// The consent exchange exceeded its deadline.
    #[error("The request timed out")]
    TimedOut,
    /// The desktop or original session is no longer available.
    #[error("The peer desktop is unavailable")]
    Unavailable,
    /// The credential was presented after its monotonic deadline.
    #[error("The one-use credential expired")]
    CredentialExpired,
    /// The credential, device identity or replacement session could not be verified.
    #[error("The one-use credential was rejected")]
    CredentialRejected,
    /// The new viewer could not establish a usable session.
    #[error("The reverse connection failed")]
    ConnectionFailed,
    /// Another participant holds control of the affected desktop.
    #[error("only the current operator can use this action")]
    ControlRequired,
}

impl SwitchError {
    /// Stable code for bridge clients and local diagnostics.
    pub fn code(self) -> &'static str {
        match self {
            Self::UnsupportedPlatform => "unsupported_platform",
            Self::PeerUnsupported => "peer_unsupported",
            Self::HostUnavailable => "host_unavailable",
            Self::Busy => "busy",
            Self::Declined => "declined",
            Self::TimedOut => "timed_out",
            Self::Unavailable => "unavailable",
            Self::CredentialExpired => "credential_expired",
            Self::CredentialRejected => "credential_rejected",
            Self::ConnectionFailed => "connection_failed",
            Self::ControlRequired => "control_required",
        }
    }

    fn wire(self) -> wire::SwitchFailure {
        use wire::SwitchFailure as Failure;
        match self {
            Self::Declined => Failure::Declined,
            Self::TimedOut => Failure::TimedOut,
            Self::Unavailable | Self::HostUnavailable => Failure::Unavailable,
            Self::CredentialExpired => Failure::CredentialExpired,
            Self::CredentialRejected => Failure::CredentialRejected,
            Self::ControlRequired => Failure::ControlRequired,
            _ => Failure::ConnectionFailed,
        }
    }

    fn from_wire(value: i32) -> Option<Self> {
        use wire::SwitchFailure as Failure;
        match Failure::try_from(value) {
            Ok(Failure::Unspecified) => None,
            Ok(Failure::Declined) => Some(Self::Declined),
            Ok(Failure::TimedOut) => Some(Self::TimedOut),
            Ok(Failure::Unavailable) => Some(Self::Unavailable),
            Ok(Failure::CredentialExpired) => Some(Self::CredentialExpired),
            Ok(Failure::CredentialRejected) => Some(Self::CredentialRejected),
            Ok(Failure::ControlRequired) => Some(Self::ControlRequired),
            _ => Some(Self::ConnectionFailed),
        }
    }

    /// Maps authentication and transport failures to a safe status for the peer.
    pub fn from_connection(error: &crate::Error) -> Self {
        match error {
            crate::Error::Session(kd_session::Error::Authentication(
                wire::AuthStatus::TimedOut,
            )) => Self::CredentialExpired,
            crate::Error::Session(kd_session::Error::Authentication(
                wire::AuthStatus::InvalidCredentials,
            ))
            | crate::Error::PeerKeyChanged { .. } => Self::CredentialRejected,
            _ => Self::ConnectionFailed,
        }
    }
}

/// Public routing information for the local machine accepting the reverse connection.
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct SwitchDestination {
    /// Host device key to pin before presenting the credential.
    pub public_key: [u8; 32],
    /// Registered address when the original peer used a rendezvous server.
    pub device_id: String,
    /// Host UDP port for a direct connection to the observed peer address.
    pub port: Option<u16>,
}

/// The hosting backend used by an original controller in its local desktop app.
pub trait SwitchIssuer {
    /// Registers the digest of a fresh secret against the authenticated peer.
    fn issue(
        &self,
        digest: [u8; 32],
        peer: [u8; 32],
        direct: bool,
    ) -> impl Future<Output = SwitchResult<SwitchDestination>>;
    /// Verifies a live reverse session authenticated with this grant, then commits it.
    fn commit(&self, digest: [u8; 32], session_id: &str) -> impl Future<Output = SwitchResult<()>>;
    /// Revokes a failed attempt and closes its provisional reverse session.
    fn revoke(&self, digest: [u8; 32]) -> impl Future<Output = ()>;
}

/// State transitions published on the original session.
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(tag = "state", rename_all = "snake_case")]
pub enum SwitchState {
    /// The original controller has started a request.
    Requested,
    /// The original host must ask the desktop user to decide.
    Incoming {
        /// Verified device label on the original control stream.
        peer_id: String,
        /// Display name on the authenticated original stream.
        peer_name: String,
        /// Local confirmation deadline, in Unix milliseconds.
        expires_at_ms: u64,
    },
    /// The desktop accepted and a replacement connection is being prepared.
    Connecting,
    /// The replacement session was confirmed over the original control stream.
    Completed {
        /// Authenticated identifier of the new session on both peers.
        new_session_id: String,
    },
    /// The attempt ended without switching control.
    Failed {
        /// Safe machine-readable reason.
        reason: SwitchError,
    },
}

/// Status of one request, scoped to its original authenticated session.
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct SwitchEvent {
    /// Original session on this endpoint.
    pub session_id: String,
    /// Sequence number scoped to the original session.
    pub request_id: u64,
    /// Latest transition for this request.
    #[serde(flatten)]
    pub state: SwitchState,
}

/// A target pinned by the original controller's encrypted offer.
#[derive(Clone)]
pub(crate) enum ReverseRoute {
    Device(String),
    Direct(SocketAddr),
}

/// Move-only reverse connection parameters held by the accepting desktop backend.
pub struct SwitchTarget {
    pub(crate) route: ReverseRoute,
    pub(crate) host_key: PublicIdentity,
    pub(crate) credential: Zeroizing<Vec<u8>>,
}

impl SwitchTarget {
    fn from_offer(
        mut offer: SwitchOffer,
        peer_address: Option<SocketAddr>,
        direct: bool,
    ) -> SwitchResult<Self> {
        let credential = Zeroizing::new(std::mem::take(&mut offer.credential));
        let host_key = offer
            .host_public_key
            .try_into()
            .ok()
            .and_then(|key| PublicIdentity::from_bytes(key).ok())
            .ok_or(SwitchError::CredentialRejected)?;
        let route = match offer.target {
            Some(Target::DeviceId(id)) if !direct && kd_proto::validate_device_id(&id).is_ok() => {
                ReverseRoute::Device(id)
            }
            Some(Target::DirectPort(port)) if direct => {
                let port = u16::try_from(port)
                    .ok()
                    .filter(|p| *p != 0)
                    .ok_or(SwitchError::Unavailable)?;
                let ip = peer_address.ok_or(SwitchError::Unavailable)?.ip();
                ReverseRoute::Direct(SocketAddr::new(ip, port))
            }
            _ => return Err(SwitchError::Unavailable),
        };
        if credential.len() != 32 {
            return Err(SwitchError::CredentialRejected);
        }
        Ok(Self {
            route,
            host_key,
            credential,
        })
    }
}

/// Controller-side role-switch operation for one active session.
#[derive(Clone)]
pub struct SwitchInitiator {
    pub(crate) channel: SwitchChannel,
    pub(crate) peer: PublicIdentity,
    pub(crate) direct: bool,
    pub(crate) session_id: String,
    pub(crate) viewer: ViewerHandle,
    pub(crate) running: Arc<tokio::sync::Mutex<()>>,
    pub(crate) next_id: Arc<AtomicU64>,
}

impl SwitchInitiator {
    /// True for a connection addressed directly to a socket, without rendezvous.
    pub fn is_direct(&self) -> bool {
        self.direct
    }

    /// True while this controller has an outstanding switch request.
    pub fn is_pending(&self) -> bool {
        self.running.try_lock().is_err()
    }

    /// Whether the remote desktop can route a request to its local App.
    pub fn peer_desktop_available(&self) -> bool {
        self.viewer.windows_sessions().is_none_or(|windows| {
            let windows = windows.borrow();
            windows.status.phase() == WindowsSessionPhase::Active
                && windows.current().is_some_and(windows_console_user)
        })
    }

    /// Requests consent and closes the original session once its replacement is ready.
    pub async fn request(
        &self,
        issuer: &impl SwitchIssuer,
        notify: impl Fn(SwitchEvent),
    ) -> SwitchResult<()> {
        let _guard = self.running.try_lock().map_err(|_| SwitchError::Busy)?;
        self.request_inner(issuer, notify).await
    }

    /// Reserves a request for a desktop actor and publishes its progress on the current LocalSet.
    pub fn start(
        &self,
        issuer: impl SwitchIssuer + 'static,
        notify: impl Fn(SwitchEvent) + 'static,
    ) -> SwitchResult<()> {
        let reservation = self
            .running
            .clone()
            .try_lock_owned()
            .map_err(|_| SwitchError::Busy)?;
        let switch = self.clone();
        tokio::task::spawn_local(async move {
            let _reservation = reservation;
            let _ = switch.request_inner(&issuer, notify).await;
        });
        Ok(())
    }

    async fn request_inner(
        &self,
        issuer: &impl SwitchIssuer,
        notify: impl Fn(SwitchEvent),
    ) -> SwitchResult<()> {
        let id = self.next_id.fetch_add(1, Ordering::Relaxed);
        let report = |state| {
            notify(SwitchEvent {
                session_id: self.session_id.clone(),
                request_id: id,
                state,
            })
        };
        report(SwitchState::Requested);
        let result = self.exchange(id, issuer, &report).await;
        match result {
            Ok(new_session_id) => {
                report(SwitchState::Completed { new_session_id });
                let _ = self.viewer.close(wire::CloseReason::Normal).await;
                Ok(())
            }
            Err(reason) => {
                report(SwitchState::Failed { reason });
                let _ = send(&self.channel, id, outcome(Err(reason))).await;
                Err(reason)
            }
        }
    }

    async fn exchange(
        &self,
        id: u64,
        issuer: &impl SwitchIssuer,
        report: &impl Fn(SwitchState),
    ) -> SwitchResult<String> {
        send(&self.channel, id, Payload::Request(wire::SwitchRequest {})).await?;
        let deadline = Instant::now() + DECISION_TTL + SEND_TIMEOUT;
        let answer = receive(&self.channel, id, deadline, SwitchError::TimedOut).await?;
        let answer = match answer {
            Payload::Decision(answer) => answer,
            payload => {
                return Err(read_outcome(payload)
                    .err()
                    .unwrap_or(SwitchError::ConnectionFailed));
            }
        };
        if let Some(reason) = SwitchError::from_wire(answer) {
            return Err(reason);
        }
        report(SwitchState::Connecting);
        let mut secret = Zeroizing::new([0; 32]);
        getrandom::getrandom(secret.as_mut()).map_err(|_| SwitchError::ConnectionFailed)?;
        let digest = hash(secret.as_ref());
        let destination = issuer
            .issue(digest, self.peer.to_bytes(), self.direct)
            .await?;
        let target = if self.direct {
            destination.port.map(|port| Target::DirectPort(port.into()))
        } else {
            Some(Target::DeviceId(destination.device_id))
        };
        let result = async {
            let deadline = Instant::now() + CREDENTIAL_TTL;
            send(
                &self.channel,
                id,
                Payload::Offer(SwitchOffer {
                    credential: secret.to_vec(),
                    host_public_key: destination.public_key.to_vec(),
                    target,
                }),
            )
            .await?;
            drop(secret);
            let session_id = read_outcome(
                receive(&self.channel, id, deadline, SwitchError::CredentialExpired).await?,
            )?;
            issuer.commit(digest, &session_id).await?;
            send(&self.channel, id, outcome(Ok(session_id.clone()))).await?;
            Ok(session_id)
        }
        .await;
        if result.is_err() {
            issuer.revoke(digest).await;
        }
        result
    }
}

fn hash(bytes: &[u8]) -> [u8; 32] {
    Sha256::digest(bytes).into()
}

/// Instance-owned authorization state for the local reverse host.
#[derive(Clone)]
pub struct LocalSwitchIssuer {
    pub(crate) node: Arc<Node>,
    pub(crate) tickets: Arc<Tickets>,
    pub(crate) approval: watch::Sender<Approval>,
    pub(crate) effective: watch::Sender<crate::EffectiveHostPolicy>,
    pub(crate) stopped: watch::Receiver<bool>,
    pub(crate) console: Option<SwitchResponder>,
}

impl LocalSwitchIssuer {
    /// Checks that the running host can honor the base grants for this route.
    pub fn check(&self, direct: bool) -> SwitchResult<SwitchDestination> {
        self.check_policy()?;
        let mut destination = SwitchDestination {
            public_key: self.node.public_key(),
            device_id: String::new(),
            port: None,
        };
        if direct {
            destination.port = Some(
                self.node
                    .local_addr()
                    .map_err(|_| SwitchError::HostUnavailable)?
                    .port(),
            );
        } else {
            destination.device_id = self
                .node
                .registered_id()
                .ok_or(SwitchError::HostUnavailable)?;
        }
        Ok(destination)
    }

    fn check_policy(&self) -> SwitchResult<()> {
        let policy = self.effective.borrow();
        if *self.stopped.borrow()
            || matches!(*self.approval.borrow(), Approval::Deny)
            || policy.recording_required
            || !SWITCH_PERMISSIONS
                .iter()
                .all(|p| policy.permissions.contains(p))
        {
            return Err(SwitchError::HostUnavailable);
        }
        self.console_login()?;
        Ok(())
    }

    fn console_login(&self) -> SwitchResult<Option<u64>> {
        self.console
            .as_ref()
            .map(|desktop| desktop.console_login().ok_or(SwitchError::HostUnavailable))
            .transpose()
    }

    /// Retires authorizations that are still pending when the desktop disconnects.
    pub fn revoke_pending(&self) {
        self.tickets
            .0
            .lock()
            .expect("switch tickets poisoned")
            .retain(|_, ticket| ticket.committed);
    }
}

impl SwitchIssuer for LocalSwitchIssuer {
    async fn issue(
        &self,
        digest: [u8; 32],
        peer: [u8; 32],
        direct: bool,
    ) -> SwitchResult<SwitchDestination> {
        let destination = self.check(direct)?;
        let peer = PublicIdentity::from_bytes(peer).map_err(|_| SwitchError::CredentialRejected)?;
        self.tickets.issue(digest, peer, self.console_login()?)?;
        Ok(destination)
    }

    async fn commit(&self, digest: [u8; 32], session_id: &str) -> SwitchResult<()> {
        self.check_policy()?;
        self.tickets
            .commit(digest, session_id, self.console_login()?)
    }

    async fn revoke(&self, digest: [u8; 32]) {
        self.tickets.revoke(&digest);
    }
}

pub(crate) struct Claim {
    pub session_id: String,
    pub started: bool,
    pub end: watch::Receiver<SessionEnd>,
    pub abort: watch::Sender<bool>,
}

struct Ticket {
    peer: PublicIdentity,
    console_login: Option<u64>,
    deadline: Instant,
    claim: Option<Claim>,
    committed: bool,
}

impl Drop for Ticket {
    fn drop(&mut self) {
        if !self.committed
            && let Some(claim) = &self.claim
        {
            claim.abort.send_replace(true);
        }
    }
}

#[derive(Default)]
pub(crate) struct Tickets(Mutex<HashMap<[u8; 32], Ticket>>);

impl Tickets {
    fn issue(
        self: &Arc<Self>,
        digest: [u8; 32],
        peer: PublicIdentity,
        console_login: Option<u64>,
    ) -> SwitchResult<()> {
        let deadline = Instant::now() + CREDENTIAL_TTL;
        let mut tickets = self.0.lock().expect("switch tickets poisoned");
        tickets.retain(|_, ticket| ticket.deadline + SEND_TIMEOUT > Instant::now());
        if tickets.len() >= 16 || tickets.contains_key(&digest) {
            return Err(SwitchError::Busy);
        }
        tickets.insert(
            digest,
            Ticket {
                peer,
                console_login,
                deadline,
                claim: None,
                committed: false,
            },
        );
        let tickets = Arc::downgrade(self);
        tokio::spawn(async move {
            tokio::time::sleep_until(deadline + SEND_TIMEOUT).await;
            if let Some(tickets) = tickets.upgrade() {
                let mut tickets = tickets.0.lock().expect("switch tickets poisoned");
                if tickets
                    .get(&digest)
                    .is_some_and(|ticket| ticket.deadline == deadline)
                {
                    tickets.remove(&digest);
                }
            }
        });
        Ok(())
    }

    pub fn redeem(
        &self,
        credential: &[u8],
        peer: PublicIdentity,
        console_login: Option<u64>,
        claim: Claim,
    ) -> SwitchResult<[u8; 32]> {
        let digest = hash(credential);
        let mut tickets = self.0.lock().expect("switch tickets poisoned");
        let ticket = tickets
            .get_mut(&digest)
            .ok_or(SwitchError::CredentialRejected)?;
        if ticket.peer != peer || ticket.console_login != console_login || ticket.claim.is_some() {
            return Err(SwitchError::CredentialRejected);
        }
        if Instant::now() >= ticket.deadline {
            return Err(SwitchError::CredentialExpired);
        }
        ticket.claim = Some(claim);
        Ok(digest)
    }

    pub fn started(&self, digest: [u8; 32]) {
        if let Some(claim) = self
            .0
            .lock()
            .expect("switch tickets poisoned")
            .get_mut(&digest)
            .and_then(|ticket| ticket.claim.as_mut())
        {
            claim.started = true;
        }
    }

    fn commit(
        &self,
        digest: [u8; 32],
        session_id: &str,
        console_login: Option<u64>,
    ) -> SwitchResult<()> {
        let mut tickets = self.0.lock().expect("switch tickets poisoned");
        let ticket = tickets
            .get_mut(&digest)
            .ok_or(SwitchError::CredentialRejected)?;
        if ticket.console_login != console_login
            || !ticket.claim.as_ref().is_some_and(|claim| {
                claim.started
                    && claim.session_id == session_id
                    && *claim.end.borrow() == SessionEnd::Open
            })
        {
            return Err(SwitchError::CredentialRejected);
        }
        if Instant::now() >= ticket.deadline {
            return Err(SwitchError::CredentialExpired);
        }
        ticket.committed = true;
        Ok(())
    }

    fn revoke(&self, digest: &[u8; 32]) {
        if let Some(mut ticket) = self
            .0
            .lock()
            .expect("switch tickets poisoned")
            .remove(digest)
        {
            ticket.committed = false;
        }
    }

    pub fn clear(&self) {
        self.0.lock().expect("switch tickets poisoned").clear();
    }
}

struct Pending {
    id: u64,
    decision: Option<oneshot::Sender<bool>>,
    target: Option<SwitchTarget>,
    connected: Option<oneshot::Sender<SwitchResult<String>>>,
}

/// Desktop routing for requests received by a running host.
#[derive(Clone)]
pub struct SwitchResponder {
    desktop: watch::Sender<LocalDesktop>,
    pending: Arc<Mutex<HashMap<String, Pending>>>,
}

#[derive(Clone, Copy, Default, PartialEq, Eq)]
struct LocalDesktop {
    available: bool,
    console_login: Option<u64>,
}

impl Default for SwitchResponder {
    fn default() -> Self {
        Self {
            desktop: watch::channel(LocalDesktop::default()).0,
            pending: Default::default(),
        }
    }
}

impl SwitchResponder {
    /// Sets whether a desktop controller can receive requests and open a viewer.
    pub fn set_available(&self, available: bool) {
        self.set_desktop(LocalDesktop {
            available,
            console_login: None,
        });
    }

    /// Makes the authenticated Windows console App available for its current login.
    pub fn set_console_available(&self, login: u64) {
        self.set_desktop(LocalDesktop {
            available: true,
            console_login: Some(login),
        });
    }

    fn set_desktop(&self, desktop: LocalDesktop) {
        self.desktop.send_if_modified(|previous| {
            let changed = *previous != desktop;
            *previous = desktop;
            changed
        });
    }

    pub(crate) fn available(&self) -> bool {
        self.desktop.borrow().available
    }

    pub(crate) fn console_login(&self) -> Option<u64> {
        self.desktop.borrow().console_login
    }

    fn with_pending<T>(
        &self,
        session_id: &str,
        id: u64,
        f: impl FnOnce(&mut Pending) -> Option<T>,
    ) -> SwitchResult<T> {
        self.pending
            .lock()
            .expect("switch requests poisoned")
            .get_mut(session_id)
            .filter(|pending| pending.id == id)
            .and_then(f)
            .ok_or(SwitchError::Unavailable)
    }

    /// Resolves the user's confirmation exactly once.
    pub fn answer(&self, session_id: &str, id: u64, allow: bool) -> SwitchResult<()> {
        self.with_pending(session_id, id, |pending| {
            pending.decision.take()?.send(allow).ok()
        })
    }

    /// Takes the one-use target for a request previously accepted on this desktop.
    pub fn take_target(&self, session_id: &str, id: u64) -> SwitchResult<SwitchTarget> {
        self.with_pending(session_id, id, |pending| pending.target.take())
    }

    /// Reports that the desktop opened a new viewer, or supplies its connection failure.
    pub fn connected(
        &self,
        session_id: &str,
        id: u64,
        result: SwitchResult<String>,
    ) -> SwitchResult<()> {
        self.with_pending(session_id, id, |pending| {
            pending.connected.take()?.send(result).ok()
        })
    }

    pub(crate) async fn run(
        &self,
        channel: SwitchChannel,
        session_id: String,
        peer: PeerInfo,
        direct: Option<Option<SocketAddr>>,
        mut selected_console: Option<watch::Receiver<Option<u64>>>,
        (events, collaboration): (broadcast::Sender<HostEvent>, crate::FeatureHandle),
    ) {
        let mut last_id = 0;
        while let Ok(request) = channel.recv().await {
            let id = request.request_id;
            if id <= last_id || !matches!(request.payload, Some(Payload::Request(_))) {
                continue;
            }
            last_id = id;
            let report = |state| {
                let _ = events.send(HostEvent::ControlSwitch(SwitchEvent {
                    session_id: session_id.clone(),
                    request_id: id,
                    state,
                }));
            };
            let mut desktop = self.desktop.subscribe();
            let desktop_changed = async {
                let current = *desktop.borrow_and_update();
                if !current.available {
                    return;
                }
                if let Some(selected) = &mut selected_console {
                    if current.console_login.is_none()
                        || *selected.borrow_and_update() != current.console_login
                    {
                        return;
                    }
                    tokio::select! {
                        _ = desktop.changed() => {},
                        _ = selected.changed() => {},
                    }
                } else {
                    let _ = desktop.changed().await;
                }
            };
            let result = tokio::select! {
                biased;
                _ = desktop_changed => Err(SwitchError::Unavailable),
                result = self.respond(&channel, id, &session_id, &peer, direct, &report, &collaboration) => result,
            };
            self.pending
                .lock()
                .expect("switch requests poisoned")
                .remove(&session_id);
            match result {
                Ok(new_session_id) => {
                    collaboration.announce_shared_action(wire::SharedAction::SwitchDirection);
                    report(SwitchState::Completed { new_session_id });
                }
                Err(reason) => {
                    report(SwitchState::Failed { reason });
                    let _ = send(&channel, id, outcome(Err(reason))).await;
                }
            }
        }
    }

    #[allow(clippy::too_many_arguments)]
    async fn respond(
        &self,
        channel: &SwitchChannel,
        id: u64,
        session_id: &str,
        peer: &PeerInfo,
        direct: Option<Option<SocketAddr>>,
        report: &impl Fn(SwitchState),
        collaboration: &crate::FeatureHandle,
    ) -> SwitchResult<String> {
        if collaboration.shared_action_allowed().is_err() {
            return Err(SwitchError::ControlRequired);
        }
        let (decision, answer) = oneshot::channel();
        self.pending
            .lock()
            .expect("switch requests poisoned")
            .insert(
                session_id.into(),
                Pending {
                    id,
                    decision: Some(decision),
                    target: None,
                    connected: None,
                },
            );
        let deadline = Instant::now() + DECISION_TTL;
        report(SwitchState::Incoming {
            peer_id: peer.id.clone(),
            peer_name: peer.name.clone(),
            expires_at_ms: (SystemTime::now() + DECISION_TTL)
                .duration_since(SystemTime::UNIX_EPOCH)
                .unwrap_or_default()
                .as_millis() as u64,
        });
        let accepted = wait_desktop(channel, id, deadline, SwitchError::TimedOut, answer).await?;
        if accepted && collaboration.shared_action_allowed().is_err() {
            return Err(SwitchError::ControlRequired);
        }
        let choice = if accepted {
            wire::SwitchFailure::Unspecified
        } else {
            wire::SwitchFailure::Declined
        };
        send(channel, id, Payload::Decision(choice as i32)).await?;
        if !accepted {
            return Err(SwitchError::Declined);
        }

        let deadline = Instant::now() + CREDENTIAL_TTL;
        let target = match receive(channel, id, deadline, SwitchError::TimedOut).await? {
            Payload::Offer(offer) => {
                SwitchTarget::from_offer(offer, direct.flatten(), direct.is_some())?
            }
            payload => {
                return Err(read_outcome(payload)
                    .err()
                    .unwrap_or(SwitchError::ConnectionFailed));
            }
        };
        if collaboration.shared_action_allowed().is_err() {
            return Err(SwitchError::ControlRequired);
        }
        let (connected, ready) = oneshot::channel();
        self.with_pending(session_id, id, |pending| {
            pending.target = Some(target);
            pending.connected = Some(connected);
            Some(())
        })?;
        report(SwitchState::Connecting);
        let session =
            wait_desktop(channel, id, deadline, SwitchError::CredentialExpired, ready).await??;
        if session.is_empty() || session.len() > 128 {
            return Err(SwitchError::ConnectionFailed);
        }
        send(channel, id, outcome(Ok(session.clone()))).await?;
        let confirmed = read_outcome(
            receive(
                channel,
                id,
                deadline + SEND_TIMEOUT,
                SwitchError::ConnectionFailed,
            )
            .await?,
        )?;
        if confirmed != session {
            return Err(SwitchError::ConnectionFailed);
        }
        Ok(session)
    }
}

async fn wait_desktop<T>(
    channel: &SwitchChannel,
    id: u64,
    deadline: Instant,
    expiry: SwitchError,
    answer: oneshot::Receiver<T>,
) -> SwitchResult<T> {
    tokio::select! {
        answer = timeout_at(deadline, answer) => answer.map_err(|_| expiry)?.map_err(|_| SwitchError::Unavailable),
        message = receive(channel, id, deadline, expiry) => Err(read_outcome(message?).err().unwrap_or(SwitchError::ConnectionFailed)),
    }
}

async fn send(channel: &SwitchChannel, request_id: u64, payload: Payload) -> SwitchResult<()> {
    tokio::time::timeout(
        SEND_TIMEOUT,
        channel.send(ControlSwitch {
            request_id,
            payload: Some(payload),
        }),
    )
    .await
    .map_err(|_| SwitchError::ConnectionFailed)?
    .map_err(|_| SwitchError::ConnectionFailed)
}

async fn receive(
    channel: &SwitchChannel,
    id: u64,
    deadline: Instant,
    expiry: SwitchError,
) -> SwitchResult<Payload> {
    timeout_at(deadline, async {
        loop {
            let msg = channel
                .recv()
                .await
                .map_err(|_| SwitchError::ConnectionFailed)?;
            if msg.request_id == id
                && let Some(payload) = msg.payload
            {
                return Ok(payload);
            }
        }
    })
    .await
    .map_err(|_| expiry)?
}

fn outcome(result: SwitchResult<String>) -> Payload {
    Payload::Outcome(match result {
        Ok(session_id) => SwitchOutcome {
            session_id,
            failure: wire::SwitchFailure::Unspecified as i32,
        },
        Err(reason) => SwitchOutcome {
            session_id: String::new(),
            failure: reason.wire() as i32,
        },
    })
}

fn read_outcome(payload: Payload) -> SwitchResult<String> {
    let Payload::Outcome(result) = payload else {
        return Err(SwitchError::ConnectionFailed);
    };
    if let Some(reason) = SwitchError::from_wire(result.failure) {
        return Err(reason);
    }
    if result.session_id.is_empty() || result.session_id.len() > 128 {
        return Err(SwitchError::ConnectionFailed);
    }
    Ok(result.session_id)
}

#[cfg(all(test, feature = "screen", feature = "input", feature = "clipboard"))]
mod tests;
