//! Cast routing, local authorization and media ownership.

use std::{
    cell::RefCell,
    collections::{HashMap, HashSet},
    net::{IpAddr, SocketAddr},
    rc::Rc,
    sync::{Arc, Mutex},
    time::{Duration, Instant},
};

use kd_capture::{Capturer, DisplayInfo, WindowTarget};
use kd_crypto::{KnownPeers, PublicIdentity};
use kd_proto::v1::{self as wire, CastRequest, CastSourceKind, CloseReason, Platform};
use kd_session::runtime::{
    CastCodes, CastVideo, CastVideoSource, CollaborationHost, DisplayMap, FeatureOptions,
    HostDelegate, HostResources, HostSession, host_hello,
};
use serde::{Deserialize, Serialize};
use tokio::sync::{mpsc, watch};
use zeroize::Zeroizing;

use crate::{
    ConnectionPath, Error, HostConfig, HostHandle, Node, PeerInfo, RemoteSession, ResourceFactory,
    Result, SessionPath, race,
};

#[cfg(feature = "assist")]
pub use kd_assist::lan::discover_with_status;
pub use kd_proto::v1::{CastScreen as Screen, CastStatus as Status};

#[cfg(target_os = "ios")]
pub mod broadcast;
#[cfg(all(test, target_os = "macos"))]
mod broadcast;

pub(crate) fn failure(status: Status) -> Error {
    kd_session::Error::Cast(status).into()
}

/// Stable cast error returned across the application boundary.
pub fn status(error: &Error) -> Status {
    match error {
        Error::Session(kd_session::Error::Cast(status)) => *status,
        Error::PeerKeyChanged { .. } | Error::Session(kd_session::Error::PeerKeyChanged { .. }) => {
            Status::PolicyDenied
        }
        Error::AlreadyHosting => Status::Busy,
        Error::Session(kd_session::Error::PermissionDenied) => Status::PolicyDenied,
        Error::Session(kd_session::Error::Unsupported(_)) => Status::Unsupported,
        _ => Status::Unreachable,
    }
}

/// Application representation of a desktop capture source.
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Source {
    /// Whether the capture includes an entire display or one window.
    pub kind: SourceKind,
    /// Local capture identifier.
    pub id: String,
    /// User-visible name.
    pub name: String,
    /// Width in physical pixels.
    pub width: u32,
    /// Height in physical pixels.
    pub height: u32,
}

/// Capture source type.
#[derive(Clone, Copy, Debug, Serialize, Deserialize, PartialEq, Eq, Hash)]
#[serde(rename_all = "lowercase")]
pub enum SourceKind {
    /// One physical or virtual display.
    Display,
    /// One top-level window.
    Window,
}

/// Route to the receiving application.
#[derive(Clone, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Route {
    /// Authenticated direct connection using an unverified discovery hint.
    Lan {
        /// Expected device label.
        id: String,
        /// Candidate addresses.
        addresses: Vec<SocketAddr>,
        /// Optional fingerprint for verifying TLS and Noise identity.
        fingerprint: Option<String>,
    },
    /// Normal authenticated server discovery and path election.
    Server(String),
    /// A known device with both a server identity and nearby endpoints.
    Auto {
        /// Server device ID.
        id: String,
        /// Nearby direct candidates.
        addresses: Vec<SocketAddr>,
        /// Candidate identity pin, when available.
        fingerprint: Option<String>,
        /// Authenticate the device ID through the server first for trusted admission.
        prefer_server: bool,
    },
}

/// A locally selected source and optional viewing grants.
pub struct Options {
    /// Capture target.
    pub source: Source,
    /// Include system audio when supported.
    pub with_audio: bool,
    /// Authorize input on the selected display.
    pub allow_control: bool,
}

/// A scanned cast invite. Code material is erased on drop.
pub struct Invite {
    /// Expected target device session ID.
    pub id: String,
    /// A direct UDP endpoint, if included.
    pub address: Option<SocketAddr>,
    /// Optional receiver identity pin.
    pub fingerprint: Option<String>,
    /// Six ASCII digits.
    pub code: Zeroizing<String>,
    /// Rotation identifier for explicit expiry reporting.
    pub generation: Vec<u8>,
}

impl Invite {
    /// Parses the public cast URI, rejecting ambiguous or non-cast links.
    pub fn parse(payload: &str) -> Result<Self> {
        let invalid = || failure(Status::Unsupported);
        if payload.len() > 1024 {
            return Err(invalid());
        }
        let url = reqwest::Url::parse(payload).map_err(|_| invalid())?;
        if url.scheme() != "kubedesk"
            || url.host_str() != Some("cast")
            || !url.path().is_empty()
            || !url.username().is_empty()
            || url.password().is_some()
            || url.port().is_some()
            || url.fragment().is_some()
        {
            return Err(invalid());
        }
        let mut fields = HashMap::new();
        for (name, value) in url.query_pairs() {
            if fields.insert(name, value).is_some() {
                return Err(invalid());
            }
        }
        let id = fields.remove("id").ok_or_else(invalid)?.into_owned();
        if kd_proto::validate_device_id(&id).is_err() {
            return Err(invalid());
        }
        let code = Zeroizing::new(fields.remove("code").ok_or_else(invalid)?.into_owned());
        if !valid_code(&code) {
            return Err(failure(Status::CodeWrong));
        }
        let address = fields
            .remove("address")
            .map(|address| {
                address
                    .parse::<SocketAddr>()
                    .ok()
                    .filter(|value| {
                        value.port() != 0
                            && !value.ip().is_unspecified()
                            && !value.ip().is_multicast()
                    })
                    .ok_or_else(invalid)
            })
            .transpose()?;
        let fingerprint = fields.remove("fingerprint").map(|value| value.into_owned());
        let generation = fields
            .remove("generation")
            .map(|value| {
                if value.len() != 32 || !value.bytes().all(|byte| byte.is_ascii_hexdigit()) {
                    return Err(invalid());
                }
                (0..32)
                    .step_by(2)
                    .map(|i| u8::from_str_radix(&value[i..i + 2], 16).map_err(|_| invalid()))
                    .collect::<Result<Vec<_>>>()
            })
            .transpose()?
            .unwrap_or_default();
        Ok(Self {
            id,
            address,
            fingerprint,
            code,
            generation,
        })
    }
}

fn valid_code(code: &str) -> bool {
    code.len() == 6 && code.bytes().all(|value| value.is_ascii_digit())
}

/// Lowercase platform names shared with nearby discovery.
pub fn platform_name(platform: Platform) -> &'static str {
    match platform {
        Platform::Windows => "windows",
        Platform::Macos => "macos",
        Platform::Linux => "linux",
        Platform::Android => "android",
        Platform::Ios => "ios",
        _ => "",
    }
}

#[derive(Default)]
pub(crate) struct Receiver {
    pub(crate) codes: Arc<CastCodes>,
    state: Mutex<ReceiverState>,
}

#[derive(Default)]
struct ReceiverState {
    screen: Option<Screen>,
    epoch: u64,
    active: Option<CastSlot>,
    account: Option<(HashSet<String>, Instant)>,
    delivery: Option<mpsc::UnboundedSender<Incoming>>,
}

impl Receiver {
    pub(crate) fn receiving(&self) -> bool {
        self.state
            .lock()
            .expect("cast receiver poisoned")
            .screen
            .is_some()
    }
}

struct CastSlot {
    id: String,
    stop: watch::Sender<Option<CloseReason>>,
    finished: watch::Receiver<()>,
}

impl CastSlot {
    fn stop(&self, reason: CloseReason) {
        self.stop.send_if_modified(|current| {
            if current.is_some() {
                return false;
            }
            *current = Some(reason);
            true
        });
    }
}

pub(crate) struct CastReservation {
    pub(crate) screen: Screen,
    pub(crate) stopped: watch::Receiver<Option<CloseReason>>,
    pub(crate) predecessor: Option<watch::Receiver<()>>,
    _finished: watch::Sender<()>,
}

/// An accepted incoming cast with the normal viewing session.
pub struct Incoming {
    /// Source metadata shown during approval and viewing.
    pub request: CastRequest,
    /// Authenticated receiving screen sent to the sender.
    pub screen: Screen,
    /// Session that owns playback and input.
    pub session: RemoteSession,
}

impl Incoming {
    /// Waits for the first decoded frame without consuming it, or returns false on closure.
    pub async fn wait_for_first_frame(&self) -> bool {
        self.session.wait_for_first_frame().await
    }
}

/// Cast details attached to an ordinary local approval request.
#[derive(Clone, Debug)]
pub struct OfferInfo {
    /// Source and requested audio/input options.
    pub request: CastRequest,
    /// Whether approval would stop the current incoming cast.
    pub replaces_current: bool,
}

impl Node {
    /// Starts a receive-only listener for applications without a regular host.
    pub async fn cast_listener(&self) -> Result<HostHandle> {
        let node = self.own.upgrade().ok_or(Error::Closed)?;
        node.set_controller_only(false).await?;
        node.start_host_retrying(
            HostConfig {
                approval: crate::Approval::Deny,
                pattern: true,
                policy: crate::HostPolicy {
                    permissions: Vec::new(),
                    ..Default::default()
                },
                ..Default::default()
            },
            6,
        )
        .await
        .map(|(host, _)| host)
    }

    /// Handles locally delegated casts while the installation owns network registration.
    pub async fn cast_desktop_listener(&self) -> Result<HostHandle> {
        let node = self.own.upgrade().ok_or(Error::Closed)?;
        node.start_host(
            HostConfig {
                approval: crate::Approval::Deny,
                pattern: true,
                policy: crate::HostPolicy {
                    permissions: Vec::new(),
                    ..Default::default()
                },
                ..Default::default()
            },
            false,
            6,
        )
        .await
        .map(|(host, _)| host)
    }

    /// Subscribes the local application to accepted cast viewer sessions.
    pub fn cast_incoming(&self) -> mpsc::UnboundedReceiver<Incoming> {
        let (sender, receiver) = mpsc::unbounded_channel();
        self.cast
            .state
            .lock()
            .expect("cast receiver poisoned")
            .delivery = Some(sender);
        receiver
    }

    /// Watches code and receiving-slot changes without carrying code material.
    pub fn cast_changes(&self) -> watch::Receiver<()> {
        self.cast.codes.changes()
    }

    /// Enables receiving on the provided screen, or disables and closes the current cast.
    pub fn set_cast_screen(&self, screen: Option<Screen>) -> Result<()> {
        if let Some(screen) = &screen {
            kd_session::runtime::validate_cast_screen(screen)?;
        }
        if screen.is_some() && !self.hosting.load(std::sync::atomic::Ordering::Acquire) {
            return Err(failure(Status::Unreachable));
        }
        if screen.is_some() && !self.cast_policy().cast_receive {
            return Err(failure(Status::PolicyDenied));
        }
        {
            let mut state = self.cast.state.lock().expect("cast receiver poisoned");
            self.cast.codes.set_enabled(screen.is_some())?;
            if screen.is_none() != state.screen.is_none() {
                state.epoch = state.epoch.wrapping_add(1);
            }
            state.screen = screen;
            if state.screen.is_none()
                && let Some(active) = &state.active
            {
                active.stop(CloseReason::Normal);
            }
        }
        self.cast.codes.notify();
        #[cfg(feature = "assist")]
        if let Err(error) = self.update_lan_advertisement(None) {
            tracing::debug!(%error, "cast LAN advertisement unavailable");
        }
        Ok(())
    }

    /// Whether the casting receiver is accepting offers.
    pub fn cast_receiving(&self) -> bool {
        self.cast.receiving()
    }

    /// Whether the effective policy permits initiating casts.
    pub fn cast_sending_allowed(&self) -> bool {
        self.cast_policy.borrow().cast_send
    }

    /// Current geometry of the interactive cast receiver.
    pub fn cast_screen(&self) -> Option<Screen> {
        self.cast
            .state
            .lock()
            .expect("cast receiver poisoned")
            .screen
    }

    /// Refreshes the discovery record after the server assigns a device ID.
    #[cfg(feature = "assist")]
    pub fn refresh_cast_discovery(&self) -> Result<()> {
        self.update_lan_advertisement(None)
    }

    /// Current code and QR invite. Callers must keep them in memory.
    pub fn cast_invite(&self) -> Option<(Zeroizing<String>, Zeroizing<String>)> {
        let (code, generation) = self.cast.codes.current()?;
        let mut url = reqwest::Url::parse("kubedesk://cast").expect("static cast URI");
        let identity = self
            .near_desktop_identity()
            .unwrap_or_else(|| self.near_service_identity());
        let fingerprint = PublicIdentity::from_bytes(identity.key).ok()?.fingerprint();
        let generation = generation
            .iter()
            .map(|byte| format!("{byte:02x}"))
            .collect::<String>();
        url.query_pairs_mut()
            .append_pair("id", &identity.id)
            .append_pair("code", &code)
            .append_pair("generation", &generation)
            .append_pair("fingerprint", &fingerprint);
        if let Some(address) = identity.address {
            url.query_pairs_mut()
                .append_pair("address", &address.to_string());
        }
        Some((code, Zeroizing::new(url.into())))
    }

    pub(crate) fn cast_invite_address(&self) -> Option<SocketAddr> {
        let local = self.local_addr().ok()?;
        if !local.ip().is_unspecified() {
            return Some(local);
        }
        let address = self
            .interface_snapshot()
            .into_iter()
            .map(|interface| interface.address)
            .filter(|address| match address {
                IpAddr::V4(ip) => ip.is_private() && !ip.is_loopback(),
                IpAddr::V6(ip) => ip.is_unique_local(),
            })
            .min_by_key(|address| address.is_ipv6())?;
        Some(SocketAddr::new(address, local.port()))
    }

    /// Whether explicitly trusted devices bypass confirmation.
    pub fn cast_trusted_direct(&self) -> bool {
        self.state
            .lock()
            .expect("state poisoned")
            .settings
            .cast_trusted_direct
    }

    /// Persists the opt-in to trusted device admission.
    pub fn set_cast_trusted_direct(&self, enabled: bool) -> Result<()> {
        self.state
            .update(|settings| settings.cast_trusted_direct = enabled)?;
        self.cast.codes.notify();
        Ok(())
    }

    /// Supplies same-account device IDs from an authenticated account inventory.
    /// IDs alone are never used to authorize offline peers.
    pub fn set_cast_account_devices(&self, devices: HashSet<String>) {
        self.cast
            .state
            .lock()
            .expect("cast receiver poisoned")
            .account = Some((devices, Instant::now() + Duration::from_secs(60)));
    }

    /// Looks up previous local consent for target presentation.
    pub fn cast_previously_allowed(&self, id: &str, fingerprint: Option<&str>) -> bool {
        self.state
            .lock()
            .expect("state poisoned")
            .settings
            .cast_trusted_devices
            .get(id)
            .is_some_and(|key| {
                fingerprint.is_none_or(|fingerprint| {
                    kd_crypto::PublicIdentity::from_bytes(*key)
                        .is_ok_and(|key| key.fingerprint() == fingerprint)
                })
            })
    }

    /// Requests that the current receiving session close.
    pub fn stop_incoming_cast(&self, id: &str) {
        if let Some(active) = self
            .cast
            .state
            .lock()
            .expect("cast receiver poisoned")
            .active
            .as_ref()
            .filter(|active| active.id == id)
        {
            active.stop(CloseReason::Normal);
        }
    }

    pub(crate) fn cast_policy(&self) -> crate::policy::EffectivePolicy {
        self.cast_policy.borrow().clone()
    }

    pub(crate) fn cast_epoch(&self) -> u64 {
        self.cast
            .state
            .lock()
            .expect("cast receiver poisoned")
            .epoch
    }

    pub(crate) fn cast_current_id(&self) -> Option<String> {
        self.cast
            .state
            .lock()
            .expect("cast receiver poisoned")
            .active
            .as_ref()
            .map(|active| active.id.clone())
    }

    pub(crate) fn cast_trusts(&self, peer: &PeerInfo, server_identity: bool) -> bool {
        if !self.cast_trusted_direct() {
            return false;
        }
        if self
            .state
            .lock()
            .expect("state poisoned")
            .settings
            .cast_trusted_devices
            .get(&peer.id)
            == Some(&peer.public_key)
        {
            return true;
        }
        let eligible = self
            .cast
            .state
            .lock()
            .expect("cast receiver poisoned")
            .account
            .as_ref()
            .is_some_and(|(devices, expiry)| {
                *expiry > Instant::now() && devices.contains(&peer.id)
            });
        eligible
            && (server_identity
                || self.server_address().is_some_and(|server| {
                    self.peer_store(server)
                        .get(&peer.id)
                        .ok()
                        .flatten()
                        .is_some_and(|key| key.to_bytes() == peer.public_key)
                }))
    }

    pub(crate) fn remember_cast_peer(&self, peer: &PeerInfo) {
        if let Err(error) = self.state.update(|settings| {
            settings
                .cast_trusted_devices
                .insert(peer.id.clone(), peer.public_key);
        }) {
            tracing::debug!(%error, "could not save locally approved cast identity");
        }
    }

    pub(crate) fn reserve_cast(
        &self,
        id: &str,
        epoch: u64,
        replace: Option<&str>,
    ) -> kd_session::Result<CastReservation> {
        use kd_session::Error::Cast;
        let mut state = self.cast.state.lock().expect("cast receiver poisoned");
        let screen = state
            .screen
            .filter(|_| state.epoch == epoch)
            .ok_or(Cast(Status::CodeExpired))?;
        if state
            .delivery
            .as_ref()
            .is_none_or(mpsc::UnboundedSender::is_closed)
        {
            return Err(Cast(Status::Unreachable));
        }
        if state
            .active
            .as_ref()
            .is_some_and(|active| Some(active.id.as_str()) != replace)
        {
            return Err(Cast(Status::Busy));
        }
        let (stop, stopped) = watch::channel(None);
        let (finished, closed) = watch::channel(());
        let predecessor = state
            .active
            .replace(CastSlot {
                id: id.into(),
                stop,
                finished: closed,
            })
            .map(|previous| {
                previous.stop(CloseReason::CastReplaced);
                previous.finished
            });
        Ok(CastReservation {
            screen,
            stopped,
            predecessor,
            _finished: finished,
        })
    }

    pub(crate) fn finish_cast(&self, id: &str) {
        let mut state = self.cast.state.lock().expect("cast receiver poisoned");
        if state.active.as_ref().is_some_and(|active| active.id == id) {
            state.active = None;
            self.cast.codes.notify();
        }
    }

    /// Returns an undelivered session so its owner can still close it cleanly.
    pub(crate) fn deliver_cast(&self, incoming: Incoming) -> Option<Incoming> {
        let state = self.cast.state.lock().expect("cast receiver poisoned");
        if state.active.as_ref().is_none_or(|active| {
            active.id != incoming.session.session_id() || active.stop.borrow().is_some()
        }) {
            return Some(incoming);
        }
        let Some(delivery) = &state.delivery else {
            return Some(incoming);
        };
        if let Err(error) = delivery.send(incoming) {
            return Some(error.0);
        }
        self.cast.codes.notify();
        None
    }
}

#[derive(Default)]
struct SourceVideo {
    codec: wire::Codec,
    video: CastVideoSource,
}

type SourceVideos = Rc<RefCell<HashMap<(SourceKind, String), Rc<tokio::sync::Mutex<SourceVideo>>>>>;

/// Local cast sender with one video producer per selected source.
#[derive(Clone)]
pub struct Sender {
    node: Arc<Node>,
    resources: ResourceFactory,
    videos: SourceVideos,
    collaboration: CollaborationHost,
    second_screen: Option<crate::second_screen::BackendRef>,
}

impl Sender {
    /// Creates a sender using the platform resource factories.
    pub fn new(node: &Node) -> Result<Self> {
        Self::with_resources(node, Rc::new(crate::native_resources))
    }

    /// Creates a sender using caller-owned capture and encoder factories.
    pub fn with_resources(node: &Node, resources: ResourceFactory) -> Result<Self> {
        Ok(Self {
            node: node.own.upgrade().ok_or(Error::Closed)?,
            resources,
            videos: Default::default(),
            collaboration: CollaborationHost::default(),
            second_screen: None,
        })
    }

    /// Replaces the virtual display backend alongside application-owned capture resources.
    pub fn with_second_screen_backend(
        mut self,
        backend: Rc<dyn crate::second_screen::Backend>,
    ) -> Self {
        self.second_screen = Some(backend);
        self
    }

    /// Extends this desktop and reports the handshake SAS when the receiver requests approval.
    pub async fn start_second_screen(
        &self,
        route: Route,
        side: Option<crate::second_screen::Side>,
        code: Option<&str>,
        waiting: impl Fn(&str),
    ) -> Result<crate::second_screen::Session> {
        self.start_second_screen_cast(route, side, code, Vec::new(), waiting)
            .await
    }

    pub(crate) async fn start_second_screen_cast(
        &self,
        route: Route,
        side: Option<crate::second_screen::Side>,
        code: Option<&str>,
        parent_token: Vec<u8>,
        waiting: impl Fn(&str),
    ) -> Result<crate::second_screen::Session> {
        use crate::second_screen::{self as screen, Status as ScreenStatus};
        if !self.node.cast_policy().second_screen {
            return Err(screen::failure(ScreenStatus::PolicyDenied));
        }
        if parent_token.is_empty() {
            check_native_sender(&self.node)?;
        }
        let backend = self
            .second_screen
            .clone()
            .or_else(|| {
                self.node
                    .second_screen_service_backend()
                    .map(|backend| Rc::new(backend) as _)
            })
            .unwrap_or_else(|| Rc::new(screen::Native::local(&self.node)));
        let support = backend.availability();
        if support != ScreenStatus::Success {
            return Err(screen::failure(support));
        }
        if self.node.second_screen_service_backend().is_none()
            && !self
                .node
                .stored_host_security()
                .allow_remote_virtual_displays
        {
            return Err(screen::failure(ScreenStatus::DisabledInSettings));
        }
        if code.is_some_and(|code| !valid_code(code)) {
            return Err(failure(Status::CodeWrong));
        }
        let resources = (self.resources)()?;
        let mut hello = host_hello(&*resources.encoders);
        if let Some(caps) = &mut hello.capabilities {
            caps.codecs.retain(|&codec| {
                matches!(
                    wire::Codec::try_from(codec),
                    Ok(wire::Codec::H264 | wire::Codec::Vp8 | wire::Codec::Vp9)
                )
            });
        }
        let companion = !parent_token.is_empty();
        let request = CastRequest {
            source_kind: CastSourceKind::Display as i32,
            source_name: "Extended display".into(),
            allow_control: true,
            with_code: code.is_some(),
            second_screen: Some(wire::SecondScreenSetup {
                side: side.unwrap_or_default() as i32,
                parent_token,
                screen: None,
                use_preferred_side: side.is_none(),
            }),
            ..Default::default()
        };
        let (mut candidate, server_id, scope) =
            Box::pin(self.near_candidate(route, !companion, true)).await?;
        let mut policy = self.node.cast_policy.subscribe();
        let ready = tokio::select! {
            biased;
            _ = policy.wait_for(|policy| !policy.second_screen || !companion && !policy.cast_send) => {
                return Err(screen::failure(ScreenStatus::PolicyDenied));
            }
            result = Box::pin(candidate.session.authenticate_cast_sender(hello, request, code, waiting)) => result?,
        };
        let meta = ready.cast.ok_or(Error::Closed)?;
        let peer = PeerInfo::from(candidate.session.info());
        self.node
            .peer_store(&scope)
            .commit_on_worker(&peer.id, candidate.session.info().peer_identity)
            .await?;
        let id = if server_id.is_empty() {
            race::local_session_id(&candidate.session)
        } else {
            server_id.clone()
        };
        screen::StartHost {
            candidate,
            id,
            resources,
            backend,
            screen: meta.screen,
            side: side.unwrap_or_else(|| self.node.second_screen_preference(&peer.fingerprint).0),
            server_id: Arc::new(Mutex::new((!server_id.is_empty()).then_some(server_id))),
            security: None,
            requires_cast_send: !companion,
        }
        .start(&self.node)
        .await
    }

    /// Lists display sources and the windows supported by this capture backend.
    pub fn sources(&self) -> Result<Vec<Source>> {
        check_native_sender(&self.node)?;
        let resources = (self.resources)()?;
        let displays = resources
            .capturer
            .displays()
            .map_err(kd_session::Error::from)?;
        let mut sources = displays
            .into_iter()
            .map(|display| Source {
                kind: SourceKind::Display,
                id: display.id,
                name: safe_name(&display.name),
                width: display.width,
                height: display.height,
            })
            .collect::<Vec<_>>();
        sources.extend(windows().into_iter().map(|(source, _)| source));
        Ok(sources)
    }

    /// Starts one cast with shared capture, reporting its SAS if the receiver requests approval.
    pub async fn start(
        &self,
        route: Route,
        options: Options,
        code: Option<&str>,
        generation: Vec<u8>,
        waiting: impl Fn(&str),
    ) -> Result<Outgoing> {
        check_native_sender(&self.node)?;
        if code.is_some_and(|code| !valid_code(code)) {
            return Err(failure(Status::CodeWrong));
        }
        let lease = self.node.session_lease()?;
        let mut resources = (self.resources)()?;
        let (display, window) = resolve_source(&options.source, resources.capturer.as_ref())?;
        let slot = {
            let mut videos = self.videos.borrow_mut();
            videos.retain(|_, slot| {
                Rc::strong_count(slot) > 1
                    || slot
                        .try_lock()
                        .is_ok_and(|slot| slot.video.video().is_some())
            });
            videos
                .entry((options.source.kind, display.id.clone()))
                .or_default()
                .clone()
        };
        let mut initializing = Some(slot.lock().await);
        let existing = initializing
            .as_ref()
            .and_then(|state| state.video.video().map(|video| (state.codec, video)));
        if existing.is_some() {
            initializing.take();
        }
        let mut hello = host_hello(&*resources.encoders);
        let caps = hello.capabilities.as_mut().expect("local cast Hello");
        let supported = std::mem::take(&mut caps.codecs);
        caps.codecs = [wire::Codec::H264, wire::Codec::Vp8, wire::Codec::Vp9]
            .into_iter()
            .filter(|codec| {
                supported.contains(&(*codec as i32))
                    && existing.as_ref().is_none_or(|(active, _)| active == codec)
            })
            .map(|codec| codec as i32)
            .collect();
        if caps.codecs.is_empty() {
            return Err(failure(Status::Unsupported));
        }
        caps.channels.retain(|&value| {
            (window.is_none() || value != wire::ChannelKind::Input as i32)
                && (!cfg!(target_os = "android") || value != wire::ChannelKind::Audio as i32)
        });
        let request = CastRequest {
            source_kind: match options.source.kind {
                SourceKind::Display => CastSourceKind::Display,
                SourceKind::Window => CastSourceKind::Window,
            } as i32,
            source_name: display.name.clone(),
            with_audio: options.with_audio
                && caps.channels.contains(&(wire::ChannelKind::Audio as i32)),
            allow_control: options.allow_control
                && caps.channels.contains(&(wire::ChannelKind::Input as i32)),
            display_id: window.is_none().then(|| display.id.clone()),
            with_code: code.is_some(),
            code_generation: generation,
            ..Default::default()
        };
        let connected = self.connect(route, hello, request, code, waiting).await?;
        let codec = connected.codec;
        // This wrapper never opens capture itself. It restricts display inventory
        // and input geometry to the source selected by the local sender.
        let full_capture = std::mem::replace(
            &mut resources.capturer,
            Box::new(SelectedDisplay(display.clone())),
        );
        let map = DisplayMap::new(vec![display.clone()])?;
        resources.input =
            (resources.rebuild_input)(map.input_geometries()).map_err(kd_session::Error::from)?;
        let encoders =
            std::mem::replace(&mut resources.encoders, crate::resources::native_encoders());
        let video = if let Some((_, video)) = existing {
            video
        } else {
            let mut source = initializing.expect("new cast source");
            source.codec = codec;
            source
                .video
                .start(full_capture, display.id, window, encoders, codec)
        };
        let outgoing = connected.serve(
            resources,
            video.clone(),
            self.collaboration.clone(),
            lease,
            self.node.cast_policy.subscribe(),
        )?;
        tokio::select! {
            biased;
            reason = outgoing.wait_closed() => return Err(match reason.as_str() {
                "replaced" => failure(Status::Replaced),
                "ended_by_policy" => failure(Status::PolicyDenied),
                "network" => kd_session::Error::Disconnected.into(),
                _ => failure(Status::Unreachable),
            }),
            ready = video.wait_ready() => ready?,
        }
        Ok(outgoing)
    }

    async fn connect(
        &self,
        route: Route,
        hello: wire::Hello,
        request: CastRequest,
        code: Option<&str>,
        waiting: impl Fn(&str),
    ) -> Result<ConnectedCast> {
        let (mut candidate, server_id, scope) =
            Box::pin(self.near_candidate(route, true, false)).await?;
        let mut policy = self.node.cast_policy.subscribe();
        let ready = tokio::select! {
            biased;
            _ = policy.wait_for(|policy| !policy.cast_send) => return Err(failure(Status::PolicyDenied)),
            result = Box::pin(candidate.session.authenticate_cast_sender(hello, request, code, waiting)) => result?,
        };
        let codec = ready
            .negotiated
            .codec
            .ok_or_else(|| failure(Status::Unsupported))?;
        let meta = ready.cast.expect("accepted cast");
        let peer = PeerInfo::from(candidate.session.info());
        self.node
            .peer_store(&scope)
            .commit_on_worker(&peer.id, candidate.session.info().peer_identity)
            .await?;
        let id = if server_id.is_empty() {
            race::local_session_id(&candidate.session)
        } else {
            server_id.clone()
        };
        let paths = crate::paths::start(
            &self.node,
            &candidate.session,
            std::mem::take(&mut candidate.probes),
            candidate.mode,
            &id,
            Arc::new(Mutex::new((!server_id.is_empty()).then_some(server_id))),
        )
        .await?;
        Ok(ConnectedCast {
            candidate,
            id,
            peer,
            codec,
            screen: meta.screen,
            paths,
        })
    }

    async fn near_candidate(
        &self,
        route: Route,
        use_service: bool,
        extended: bool,
    ) -> Result<(race::Candidate, String, String)> {
        if use_service
            && self.node.near_desktop_identity().is_some()
            && (matches!(route, Route::Lan { .. }) || self.node.near_server_matches())
        {
            let (candidate, server_id) = self
                .node
                .dial_near(crate::near::Dial::Cast { route, extended })
                .await?;
            let scope = if server_id.is_empty() {
                "cast-lan"
            } else {
                self.node.server_address().unwrap_or_default()
            };
            return Ok((candidate, server_id, scope.into()));
        }
        self.candidate(route).await
    }

    pub(crate) async fn candidate(
        &self,
        route: Route,
    ) -> Result<(race::Candidate, String, String)> {
        match route {
            Route::Server(id) => self.server_candidate(&id, None).await,
            Route::Lan {
                id,
                addresses,
                fingerprint,
            } => {
                self.lan_candidate(&id, addresses, fingerprint.as_deref())
                    .await
            }
            Route::Auto {
                id,
                addresses,
                fingerprint,
                prefer_server,
            } if prefer_server => match self.server_candidate(&id, fingerprint.as_deref()).await {
                Err(error) if status(&error) == Status::Unreachable => {
                    self.lan_candidate(&id, addresses, fingerprint.as_deref())
                        .await
                }
                result => result,
            },
            Route::Auto {
                id,
                addresses,
                fingerprint,
                ..
            } => {
                match self
                    .lan_candidate(&id, addresses, fingerprint.as_deref())
                    .await
                {
                    Err(error) if status(&error) == Status::Unreachable => {
                        self.server_candidate(&id, fingerprint.as_deref()).await
                    }
                    result => result,
                }
            }
        }
    }

    async fn server_candidate(
        &self,
        id: &str,
        fingerprint: Option<&str>,
    ) -> Result<(race::Candidate, String, String)> {
        let (candidate, server_id) = self
            .node
            .server_candidate(id, ConnectionPath::Auto, "", None)
            .await?;
        verify_fingerprint(&candidate, fingerprint)?;
        if !self.node.hosting.load(std::sync::atomic::Ordering::Acquire)
            && let Some(control) = self.node.control.lock().await.clone()
            // A controller-only registration receives no host policy update.
            && !(self.node.near_service_managed()
                && control.registration().is_some_and(|registration| registration.controller_only))
        {
            let policy = control.policy().await?;
            if !crate::HostPolicy::default()
                .apply_server(&policy.policy_json)?
                .cast_send
            {
                return Err(failure(Status::PolicyDenied));
            }
        }
        Ok((
            candidate,
            server_id,
            self.node.server_address().unwrap_or_default().into(),
        ))
    }

    async fn lan_candidate(
        &self,
        id: &str,
        addresses: Vec<SocketAddr>,
        fingerprint: Option<&str>,
    ) -> Result<(race::Candidate, String, String)> {
        let scope = "cast-lan";
        let mut last_error = failure(Status::Unreachable);
        for address in addresses {
            match tokio::time::timeout(
                Duration::from_secs(4),
                self.node.direct_candidate(address, None, id, scope),
            )
            .await
            {
                Ok(Ok(candidate)) => {
                    verify_fingerprint(&candidate, fingerprint)?;
                    return Ok((candidate, String::new(), scope.into()));
                }
                Ok(Err(error)) => last_error = error,
                Err(_) => continue,
            }
        }
        Err(last_error)
    }
}

struct ConnectedCast {
    candidate: race::Candidate,
    id: String,
    peer: PeerInfo,
    codec: wire::Codec,
    screen: Screen,
    paths: Option<crate::paths::PathMonitor>,
}

impl ConnectedCast {
    fn serve(
        self,
        resources: HostResources,
        video: CastVideo,
        collaboration: CollaborationHost,
        lease: Option<crate::SessionLease>,
        mut policy: watch::Receiver<crate::policy::EffectivePolicy>,
    ) -> Result<Outgoing> {
        let Self {
            candidate,
            id,
            peer,
            screen,
            paths,
            ..
        } = self;
        let (host, control) =
            HostSession::new(candidate.session, resources, Box::new(SenderDelegate))?;
        let host = host
            .with_cast_video(video)
            .with_collaboration(collaboration, id.clone());
        let (host, _) = host.with_features(FeatureOptions::default());
        let (ended, outcome) = watch::channel(None);
        let close = control.clone();
        let task = tokio::task::spawn_local(async move {
            let _lease = lease;
            let mut running = Box::pin(host.run());
            let (result, policy_revoked) = tokio::select! {
                biased;
                result = &mut running => (result, false),
                _ = policy.wait_for(|policy| !policy.cast_send) => {
                    let _ = close.close(CloseReason::EndedByPolicy).await;
                    (running.await, true)
                }
            };
            let reason =
                if policy_revoked || paths.as_ref().is_some_and(|paths| paths.ended_by_policy()) {
                    "ended_by_policy"
                } else {
                    match result {
                        Ok(end) => end.code(),
                        Err(
                            kd_session::Error::Closed
                            | kd_session::Error::Disconnected
                            | kd_session::Error::EmptyChannel
                            | kd_session::Error::Transport(_)
                            | kd_session::Error::Io(_),
                        ) => "network",
                        Err(
                            kd_session::Error::Protocol(_)
                            | kd_session::Error::Frame(_)
                            | kd_session::Error::Crypto(_),
                        ) => "protocol_error",
                        Err(error) => {
                            tracing::debug!(%error, "cast sender stopped");
                            "internal_error"
                        }
                    }
                };
            ended.send_replace(Some(reason));
        });
        Ok(Outgoing {
            id,
            peer,
            screen,
            path: candidate.path,
            control,
            outcome,
            task,
        })
    }
}

fn verify_fingerprint(candidate: &race::Candidate, fingerprint: Option<&str>) -> Result<()> {
    if fingerprint
        .is_some_and(|expected| candidate.session.info().peer_identity.fingerprint() != expected)
    {
        return Err(failure(Status::PolicyDenied));
    }
    Ok(())
}

/// One live outgoing cast. Dropping the handle also stops it.
pub struct Outgoing {
    /// Unique session ID used for independent close and tracking.
    pub id: String,
    /// Authenticated recipient.
    pub peer: PeerInfo,
    /// Receiving screen for sizing a virtual display.
    pub screen: Screen,
    /// Selected connection route.
    pub path: SessionPath,
    control: kd_session::runtime::HostHandle,
    outcome: watch::Receiver<Option<&'static str>>,
    task: tokio::task::JoinHandle<()>,
}

impl Outgoing {
    /// Ends this recipient's cast while other viewers keep the shared video.
    pub async fn stop(&self) {
        let _ = self.control.close(CloseReason::Normal).await;
        let _ = self.wait_closed().await;
    }

    /// Waits for the terminal cast reason.
    pub async fn wait_closed(&self) -> String {
        let mut end = self.outcome.clone();
        let result = end.wait_for(Option::is_some).await;
        result
            .ok()
            .and_then(|reason| *reason)
            .unwrap_or("network")
            .into()
    }
}

impl Drop for Outgoing {
    fn drop(&mut self) {
        self.task.abort();
    }
}

fn check_native_sender(node: &Node) -> Result<()> {
    if cfg!(target_os = "ios") || !cfg!(feature = "screen") {
        return Err(failure(Status::Unsupported));
    }
    check_sender_policy(node)
}

fn check_sender_policy(node: &Node) -> Result<()> {
    if !node.cast_sending_allowed() {
        return Err(failure(Status::PolicyDenied));
    }
    Ok(())
}

pub(crate) struct SenderDelegate;

#[async_trait::async_trait(?Send)]
impl HostDelegate for SenderDelegate {
    async fn approve(
        &self,
        _: kd_session::runtime::ApprovalRequest,
    ) -> kd_session::core::ApprovalDecision {
        kd_session::core::ApprovalDecision::Deny
    }
}

struct SelectedDisplay(DisplayInfo);

impl Capturer for SelectedDisplay {
    fn displays(&self) -> kd_capture::Result<Vec<DisplayInfo>> {
        Ok(vec![self.0.clone()])
    }
    fn start(
        &mut self,
        _: &str,
        _: kd_capture::CaptureOptions,
    ) -> kd_capture::Result<kd_capture::FrameReceiver> {
        Err(kd_capture::CaptureError::Unsupported)
    }
    fn stop(&mut self) -> kd_capture::Result<()> {
        Ok(())
    }
}

fn safe_name(name: &str) -> String {
    let name: String = name.chars().filter(|c| !c.is_control()).take(64).collect();
    if name.trim().is_empty() {
        "Screen".into()
    } else {
        name
    }
}

fn resolve_source(
    source: &Source,
    capture: &dyn Capturer,
) -> Result<(DisplayInfo, Option<WindowTarget>)> {
    let displays = capture.displays().map_err(kd_session::Error::from)?;
    match source.kind {
        SourceKind::Display => {
            let mut display = displays
                .into_iter()
                .find(|display| {
                    display.id == source.id || source.id.is_empty() && display.is_primary
                })
                .ok_or_else(|| failure(Status::Unsupported))?;
            display.name = safe_name(&display.name);
            display.is_primary = true;
            Ok((display, None))
        }
        SourceKind::Window => {
            let (window, target) = windows()
                .into_iter()
                .find(|(candidate, _)| candidate.id == source.id)
                .ok_or_else(|| failure(Status::Unsupported))?;
            let mut display = displays
                .into_iter()
                .next()
                .ok_or_else(|| failure(Status::Unsupported))?;
            display.id = window.id;
            display.name = window.name;
            display.width = window.width;
            display.height = window.height;
            display.is_primary = true;
            Ok((display, Some(target)))
        }
    }
}

fn windows() -> Vec<(Source, WindowTarget)> {
    #[cfg(all(
        any(feature = "input", feature = "workspace", feature = "agent"),
        any(target_os = "macos", windows)
    ))]
    if kd_capture::window_capture_supported() {
        return kd_a11y::list_shareable_windows()
            .unwrap_or_default()
            .into_iter()
            .map(|window| {
                let rect = window.bounds.rect;
                (
                    Source {
                        kind: SourceKind::Window,
                        id: format!("{}:{}", window.pid, window.id.0),
                        name: safe_name(if window.title.is_empty() {
                            &window.process_name
                        } else {
                            &window.title
                        }),
                        width: rect.width,
                        height: rect.height,
                    },
                    WindowTarget {
                        id: window.id.0,
                        owner_pid: window.pid,
                    },
                )
            })
            .collect();
    }
    Vec::new()
}
