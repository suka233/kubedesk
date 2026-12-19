//! A local keyboard and mouse sharing group, with one transfer active per desktop.

#[cfg(feature = "clipboard")]
mod clipboard;
mod desktop;
mod group;
mod layout;
mod link;
pub use link::Target;
pub(crate) use link::report_registered;
mod switching;
#[cfg(test)]
mod tests;

use std::{
    collections::BTreeMap,
    path::PathBuf,
    sync::{
        Arc, Mutex, Weak,
        atomic::{AtomicBool, Ordering},
    },
    time::Duration,
};

use kd_assist::lan::{Advertisement, LanDevice};
use kd_input::capture;
use kd_proto::v1 as wire;
use kd_session::SecureSession;
use kd_transport::quic::QuicLink;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use tokio::{
    sync::{mpsc, oneshot, watch},
    time::Instant,
};

use crate::Node;
pub use desktop::Desktop;
use layout::Key;

const TICK: Duration = Duration::from_millis(10);
const APPROVAL_WINDOW: Duration = Duration::from_secs(35);
const LINK_LIMIT: usize = 12;

/// Keyboard and mouse sharing errors exposed to the application.
#[derive(Debug, thiserror::Error)]
pub enum Error {
    /// A local direct or overlay route is required.
    #[error("Keyboard and mouse sharing requires a direct connection")]
    NeedsDirect,
    /// The installed device's console application is unavailable.
    #[error("KubeDesk is not open on the other device")]
    AppClosed,
    /// The source does not have permission to capture input.
    #[error("Keyboard and mouse capture needs operating-system permission")]
    PermissionMissing,
    /// The receiving desktop needs Accessibility permission.
    #[error("Accessibility permission is required to receive shared input")]
    AccessibilityMissing,
    /// The interactive desktop is locked or unavailable.
    #[error("The interactive desktop is unavailable")]
    DesktopUnavailable,
    /// The invitee already belongs to a different group.
    #[error("The device already belongs to another sharing group")]
    AlreadyGrouped,
    /// The invitee could not prepare to join the group.
    #[error("The device could not join the sharing group")]
    JoinUnavailable,
    /// The user declined the invitation, or an older peer returned a generic negative answer.
    #[error("The keyboard and mouse sharing invitation was declined or expired")]
    InvitationDeclined,
    /// An invitation expired before pairing completed.
    #[error("The keyboard and mouse sharing invitation expired")]
    InvitationExpired,
    /// The request was rejected or is no longer valid.
    #[error("The keyboard and mouse sharing request was rejected")]
    Rejected,
    /// Capture is unavailable on this OS, or the peer is incompatible.
    #[error("Keyboard and mouse sharing is unavailable on this desktop")]
    Unsupported,
    /// The configured policy denies keyboard and mouse sharing.
    #[error("Keyboard and mouse sharing is disabled by policy")]
    PolicyDenied,
    /// Four devices are already in the group.
    #[error("The keyboard and mouse sharing group already has four devices")]
    GroupFull,
    /// Invalid configuration or layout.
    #[error("Invalid keyboard and mouse sharing settings")]
    Invalid,
    /// Local persistence or worker startup failed.
    #[error("Keyboard and mouse sharing storage: {0}")]
    Storage(#[from] std::io::Error),
    /// Existing connection establishment failed.
    #[error(transparent)]
    Connection(#[from] crate::Error),
    /// Existing session I/O or input validation failed.
    #[error(transparent)]
    Session(#[from] kd_session::Error),
    /// Native injection failed.
    #[error(transparent)]
    Input(#[from] kd_input::InputError),
}

impl Error {
    /// Stable application error code.
    pub fn code(&self) -> &'static str {
        match self {
            Self::NeedsDirect => "kvmNeedsDirect",
            Self::AppClosed => "nearAppClosed",
            Self::PermissionMissing => "kvmPermissionMissing",
            Self::AccessibilityMissing => "kvmAccessibilityMissing",
            Self::DesktopUnavailable => "kvmDesktopUnavailable",
            Self::AlreadyGrouped => "kvmAlreadyGrouped",
            Self::JoinUnavailable => "kvmJoinUnavailable",
            Self::InvitationDeclined | Self::InvitationExpired => "kvmInviteDeclined",
            Self::Rejected => "kvmRejected",
            Self::Unsupported => "kvmUnsupported",
            Self::PolicyDenied => "kvmPolicyDenied",
            Self::GroupFull => "kvmGroupFull",
            Self::Invalid => "invalid_argument",
            Self::Storage(_) => "io",
            Self::Connection(_) | Self::Session(_) => "network",
            Self::Input(kd_input::InputError::PermissionDenied) => "kvmPermissionMissing",
            Self::Input(_) => "kvmUnsupported",
        }
    }
}

impl From<capture::Error> for Error {
    fn from(error: capture::Error) -> Self {
        match error {
            capture::Error::Permission(_) => Self::PermissionMissing,
            capture::Error::InvalidHotkey => Self::Invalid,
            capture::Error::Unsupported => Self::Unsupported,
            _ => Self::Rejected,
        }
    }
}

impl From<kd_transport::Error> for Error {
    fn from(error: kd_transport::Error) -> Self {
        Self::Connection(error.into())
    }
}

type Result<T> = std::result::Result<T, Error>;
type Reply = oneshot::Sender<Result<()>>;

#[derive(Clone, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct ScreenEdit {
    device_id: String,
    display_id: String,
    width: u32,
    height: u32,
    x: f64,
    y: f64,
}

#[derive(Deserialize)]
#[serde(
    tag = "kind",
    rename_all = "camelCase",
    rename_all_fields = "camelCase",
    deny_unknown_fields
)]
enum Operation {
    SetEnabled { on: bool },
    Invite { device_id: String },
    Answer { id: u64, accept: bool },
    LeaveGroup,
    RemoveMember { device_id: String },
    SetLayout { screens: Vec<ScreenEdit> },
    SetSwapCtrlCommand { device_id: String, on: bool },
    SetReleaseHotkey { hotkey: String },
    SetRequireModifier { on: bool },
    SetTranslatedKeys { on: bool },
    SwitchTo { device_id: Option<String> },
}

/// A candidate from the signed-in device directory or address book.
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct AccountCandidate {
    /// Device ID from the authenticated directory.
    pub id: String,
    /// Device name from the directory.
    pub name: String,
    /// Operating system as reported by the directory.
    pub platform: String,
    /// Server presence.
    pub online: bool,
    /// Ownership confirmed by the authenticated account directory.
    pub same_account: bool,
}

enum Command {
    Operation(Operation, Reply),
    Account(Vec<AccountCandidate>),
    #[cfg(test)]
    Network(Box<Network>),
    #[cfg(test)]
    SilenceHeartbeats,
    #[cfg(test)]
    CutLinks,
    #[cfg(all(test, feature = "clipboard", feature = "files"))]
    TestClipboard(Arc<dyn kd_clipboard::Clipboard>),
}

#[derive(Default, Clone, Serialize, Deserialize)]
#[serde(default)]
struct Preferences {
    enabled: bool,
    require_modifier: bool,
    translated_keys: bool,
    release_hotkey: String,
    swap: BTreeMap<String, bool>,
    retired: Vec<Vec<u8>>,
    withdrawals: Vec<Vec<u8>>,
    consents: Vec<Consent>,
    group: Vec<u8>,
}

#[derive(Clone, Serialize, Deserialize)]
struct Consent {
    group: Vec<u8>,
    peer: Key,
    expires_ms: u64,
}

struct Invite {
    group_id: Vec<u8>,
    target: String,
    reply: Reply,
}

impl Invite {
    fn finish(self, result: Result<()>) {
        match &result {
            Ok(()) => tracing::info!(peer_id = %self.target, "KVM invitation added a member"),
            Err(error) => tracing::info!(peer_id = %self.target, %error, "KVM invitation failed"),
        }
        let _ = self.reply.send(result);
    }
}

struct Approval {
    incoming: wire::KvmPair,
    expires: Instant,
    expires_ms: u64,
}

struct Peer {
    #[cfg(test)]
    session: Weak<SecureSession>,
    remote: link::Remote,
    outgoing: mpsc::Sender<wire::KvmPacket>,
    profile: Option<wire::KvmMember>,
    profile_sent: bool,
    request: Option<Invite>,
    approval: Option<Approval>,
    approved_group: Option<Vec<u8>>,
    authorized: bool,
    via_server: bool,
    preferred: bool,
    deadline: Instant,
    #[cfg(feature = "clipboard")]
    clipboard: clipboard::Sharing,
}

enum Network {
    Connected {
        session: Box<SecureSession>,
        remote: link::Remote,
        invitation: Option<Invite>,
        via_server: bool,
        target: Option<String>,
    },
    Failed {
        target: String,
        invitation: Option<Invite>,
        error: Error,
    },
    Discovered(Vec<LanDevice>),
    Packet(u64, wire::KvmPacket),
    Disconnected(u64),
    #[cfg(feature = "clipboard")]
    Clipboard(u64, clipboard::Offer),
}

/// Handle to the local sharing service and its state stream.
#[derive(Clone)]
pub struct Service {
    commands: mpsc::Sender<Command>,
    panel_devices: watch::Sender<Vec<AccountCandidate>>,
    incoming: mpsc::Sender<(SecureSession, bool)>,
    snapshots: watch::Receiver<String>,
    allowed: Arc<AtomicBool>,
}

impl Service {
    /// Subscribes to the bridge's JSON snapshots with state, candidates and invitations.
    pub fn subscribe(&self) -> watch::Receiver<String> {
        self.snapshots.clone()
    }

    /// Runs a local operation from the application bridge.
    pub async fn call(&self, payload: &str) -> Result<()> {
        if payload.len() > 65_536 {
            return Err(Error::Invalid);
        }
        let request = serde_json::from_str(payload).map_err(|_| Error::Invalid)?;
        let (reply, receive) = oneshot::channel();
        self.commands
            .send(Command::Operation(request, reply))
            .await
            .map_err(|_| Error::Unsupported)?;
        receive.await.map_err(|_| Error::Unsupported)?
    }

    /// Refreshes account-owned candidates from the authenticated account client.
    pub async fn set_account_devices(&self, devices: Vec<AccountCandidate>) {
        let _ = self.commands.send(Command::Account(devices)).await;
    }

    /// Updates discovery hints supplied by the panel, which cannot approve pairing.
    pub fn set_panel_devices(&self, mut devices: Vec<AccountCandidate>) {
        for device in &mut devices {
            device.same_account = false;
        }
        self.panel_devices.send_replace(devices);
    }

    /// Updates the local policy checkpoint. Revoking it ends any active capture.
    pub fn set_policy_allowed(&self, allowed: bool) {
        self.allowed.store(allowed, Ordering::Release);
    }

    fn start(
        node: &Arc<Node>,
        make_desktop: impl FnOnce() -> Box<dyn Desktop> + Send + 'static,
    ) -> Result<Self> {
        let path = node.data_dir().join("input-sharing.json");
        let file = match std::fs::read(&path) {
            Ok(data) => serde_json::from_slice::<Preferences>(&data).map_err(|error| {
                Error::Storage(std::io::Error::new(std::io::ErrorKind::InvalidData, error))
            })?,
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => Preferences::default(),
            Err(error) => return Err(error.into()),
        };
        let (commands, command_in) = mpsc::channel(32);
        let (panel_devices, panel_in) = watch::channel(Vec::new());
        let (incoming, session_in) = mpsc::channel(8);
        let (route, quic_in) = mpsc::channel(8);
        let (snapshot_tx, snapshots) = watch::channel(String::new());
        let allowed = Arc::new(AtomicBool::new(true));
        let local = wire::KvmMember {
            device_id: node.session_id(),
            name: node.name(),
            platform: crate::node::platform() as i32,
            public_key: node.public_key().to_vec(),
            screens: Vec::new(),
        };
        let weak = Arc::downgrade(node);
        let constraints = allowed.clone();
        let runtime = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()?;
        std::thread::Builder::new()
            .name("input.sharing".into())
            .spawn(move || {
                let desktop = make_desktop();
                let mut actor =
                    Actor::new(weak, path, file, local, desktop, constraints, snapshot_tx);
                let local_tasks = tokio::task::LocalSet::new();
                local_tasks.block_on(
                    &runtime,
                    actor.run(command_in, panel_in, session_in, quic_in),
                );
                // Release the desktop before letting the close exchanges drain.
                drop(actor);
                runtime.block_on(async {
                    let _ = tokio::time::timeout(link::CONNECT_TIMEOUT, local_tasks).await;
                });
            })?;
        *node.routes.kvm.lock().expect("KVM route poisoned") = Some(route);
        Ok(Self {
            commands,
            panel_devices,
            incoming,
            snapshots,
            allowed,
        })
    }
}

pub(crate) struct Slot {
    node: Weak<Node>,
    service: Mutex<Option<Service>>,
}

impl Slot {
    pub(crate) fn new(node: Weak<Node>) -> Self {
        Self {
            node,
            service: Mutex::new(None),
        }
    }

    pub(crate) async fn accept(
        &self,
        session: SecureSession,
        via_server: bool,
    ) -> crate::Result<()> {
        let service = self.service.lock().expect("KVM service poisoned").clone();
        let session = if let Some(service) = service {
            match service.incoming.try_send((session, via_server)) {
                Ok(()) => return Ok(()),
                Err(error) => error.into_inner().0,
            }
        } else {
            session
        };
        link::close(&session).await;
        Err(crate::Error::Closed)
    }
}

impl Node {
    /// Starts or retrieves the keyboard and mouse service for this interactive node.
    pub fn kvm(&self) -> Result<Service> {
        self.start_kvm(false, || Box::<desktop::Native>::default())
    }

    /// Routes keyboard and mouse sharing to an installed service's desktop backend.
    pub fn start_service_kvm(
        &self,
        make_desktop: impl FnOnce() -> Box<dyn Desktop> + Send + 'static,
    ) -> Result<Service> {
        self.start_kvm(true, make_desktop)
    }

    /// Returns the installed service's sharing actor, when available.
    pub fn service_kvm(&self) -> Option<Service> {
        if !self.service_owns_kvm() {
            return None;
        }
        self.kvm
            .service
            .lock()
            .expect("KVM service poisoned")
            .clone()
    }

    fn start_kvm(
        &self,
        installed: bool,
        make_desktop: impl FnOnce() -> Box<dyn Desktop> + Send + 'static,
    ) -> Result<Service> {
        let mut slot = self.kvm.service.lock().expect("KVM service poisoned");
        let service_owned = self.service_owns_kvm();
        if let Some(service) = &*slot {
            if installed && !service_owned {
                return Err(Error::Rejected);
            }
            return Ok(service.clone());
        }
        if installed {
            self.near.kvm_service.store(true, Ordering::Release);
        } else if service_owned {
            return Err(Error::Unsupported);
        }
        let node = self.kvm.node.upgrade().ok_or(Error::Unsupported)?;
        let service = Service::start(&node, make_desktop)?;
        *slot = Some(service.clone());
        Ok(service)
    }
}

struct Actor {
    node: Weak<Node>,
    path: PathBuf,
    prefs: Preferences,
    local: wire::KvmMember,
    key: Key,
    group: Option<wire::KvmGroup>,
    desktop: Box<dyn Desktop>,
    #[cfg(feature = "clipboard")]
    clipboard: clipboard::System,
    allowed: Arc<AtomicBool>,
    status: capture::Status,
    snapshots: watch::Sender<String>,
    network: mpsc::Sender<Network>,
    net_in: Option<mpsc::Receiver<Network>>,
    lan: Vec<LanDevice>,
    account: BTreeMap<String, AccountCandidate>,
    advertisement: Option<Advertisement>,
    advertisement_id: Option<String>,
    peers: BTreeMap<u64, Peer>,
    connecting: BTreeMap<String, Instant>,
    redials: BTreeMap<Key, group::Redial>,
    last_paths: BTreeMap<Key, std::net::SocketAddr>,
    accepting: Arc<tokio::sync::Semaphore>,
    next_serial: u64,
    options_at: Instant,
    discovery_at: Instant,
    publish_at: Instant,
    switching: switching::Switching,
    #[cfg(test)]
    silence_heartbeats: bool,
}

impl Actor {
    fn new(
        node: Weak<Node>,
        path: PathBuf,
        mut prefs: Preferences,
        mut local: wire::KvmMember,
        desktop: Box<dyn Desktop>,
        allowed: Arc<AtomicBool>,
        snapshots: watch::Sender<String>,
    ) -> Self {
        let (network, net_in) = mpsc::channel(1024);
        let now = Instant::now();
        let key: Key = local
            .public_key
            .as_slice()
            .try_into()
            .expect("local device key");
        let group =
            group::decode(&prefs.group).filter(|group| layout::member(group, &key).is_some());
        if let Some(member) = group.as_ref().and_then(|group| layout::member(group, &key)) {
            local.device_id.clone_from(&member.device_id);
            local.screens.clone_from(&member.screens);
        }
        if capture::Hotkey::parse(&prefs.release_hotkey).is_err() {
            prefs.release_hotkey = "Ctrl+Alt+Shift+Esc".into();
        }
        let status = desktop.status();
        Self {
            node,
            path,
            prefs,
            local,
            key,
            group,
            desktop,
            allowed,
            snapshots,
            network,
            net_in: Some(net_in),
            #[cfg(feature = "clipboard")]
            clipboard: Default::default(),
            #[cfg(test)]
            silence_heartbeats: false,
            status,
            lan: Vec::new(),
            account: BTreeMap::new(),
            advertisement: None,
            advertisement_id: None,
            peers: BTreeMap::new(),
            connecting: BTreeMap::new(),
            redials: BTreeMap::new(),
            last_paths: BTreeMap::new(),
            accepting: Arc::new(tokio::sync::Semaphore::new(LINK_LIMIT)),
            next_serial: 0,
            options_at: now,
            discovery_at: now,
            publish_at: now,
            switching: switching::Switching::new(now),
        }
    }

    fn next_id(&mut self) -> u64 {
        self.next_serial = self.next_serial.wrapping_add(1).max(1);
        self.next_serial
    }

    fn policy_allows(&self) -> bool {
        self.allowed.load(Ordering::Acquire)
            && self.node.upgrade().is_some_and(|node| {
                let policy = node.cast_policy.borrow();
                policy.kvm
                    && (!node.service_owns_kvm()
                        || policy.permissions.contains(&crate::Permission::Input))
                    && (!node.near_service_managed() || node.near_desktop_identity().is_some())
            })
    }

    fn enabled(&self) -> bool {
        self.prefs.enabled && self.policy_allows()
    }

    fn permitted(&self) -> Result<()> {
        if !self.policy_allows() {
            return Err(Error::PolicyDenied);
        }
        if !self.prefs.enabled
            || !cfg!(any(windows, target_os = "macos", target_os = "linux", test))
        {
            return Err(Error::Unsupported);
        }
        Ok(())
    }

    fn receive_permission(&self) -> Result<()> {
        match self.status.permission {
            capture::Permission::NeedAccessibility | capture::Permission::NeedBoth => {
                Err(Error::AccessibilityMissing)
            }
            _ => Ok(()),
        }
    }

    async fn run(
        &mut self,
        mut commands: mpsc::Receiver<Command>,
        mut panel_devices: watch::Receiver<Vec<AccountCandidate>>,
        mut sessions: mpsc::Receiver<(SecureSession, bool)>,
        mut links: mpsc::Receiver<QuicLink>,
    ) {
        let Some(mut policy) = self.node.upgrade().map(|node| node.cast_policy.subscribe()) else {
            return;
        };
        self.refresh_desktop();
        self.publish();
        let mut network = self.net_in.take().expect("single actor run");
        let mut tick = tokio::time::interval(TICK);
        tick.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
        loop {
            tokio::select! {
                Some((session, via_server)) = sessions.recv() => {
                    if self.enabled() { self.accept_session(session, via_server); }
                    else { link::retire(session); }
                }
                Some(link) = links.recv() => {
                    if self.enabled() { self.accept_link(link); }
                }
                Some(event) = network.recv() => self.network(event),
                Ok(()) = panel_devices.changed() => {
                    self.update_account_devices(panel_devices.borrow_and_update().clone());
                }
                command = commands.recv() => match command {
                    Some(Command::Operation(operation, reply)) => {
                        if panel_devices.has_changed().unwrap_or(false) {
                            self.update_account_devices(panel_devices.borrow_and_update().clone());
                        }
                        self.command(operation, reply);
                    }
                    Some(Command::Account(devices)) => self.update_account_devices(devices),
                    #[cfg(test)]
                    Some(Command::Network(event)) => self.network(*event),
                    #[cfg(test)]
                    Some(Command::SilenceHeartbeats) => { self.silence_heartbeats = true; }
                    #[cfg(test)]
                    Some(Command::CutLinks) => {
                        for session in self.peers.values().filter_map(|peer| peer.session.upgrade()) {
                            session.shutdown().await;
                        }
                    }
                    #[cfg(all(test, feature = "clipboard", feature = "files"))]
                    Some(Command::TestClipboard(clipboard)) => { self.clipboard = clipboard::System::Native(Arc::new(tokio::sync::OnceCell::from(clipboard))); }
                    None => break,
                },
                change = policy.changed() => {
                    if change.is_err() { break; }
                    if !self.enabled() {
                        if self.prefs.enabled {
                            tracing::info!(enabled = false, "KVM sharing blocked by policy");
                        }
                        self.disable("policy_changed");
                    }
                    self.publish();
                }
                _ = tick.tick() => {
                    if self.node.strong_count() == 0 { break }
                    self.tick(Instant::now());
                }
            }
        }
        self.end_transfer("service_stopped", None);
        self.clear_peers(wire::KvmPairFailure::Unavailable);
        sessions.close();
        network.close();
        while let Ok((session, _)) = sessions.try_recv() {
            link::retire(session);
        }
        while let Ok(event) = network.try_recv() {
            if let Network::Connected { session, .. } = event {
                link::retire(*session);
            }
        }
        if let Some(node) = self.node.upgrade() {
            node.set_service_kvm_ready(false);
        }
    }

    fn update_account_devices(&mut self, devices: Vec<AccountCandidate>) {
        self.account = devices
            .into_iter()
            .map(|device| (device.id.clone(), device))
            .collect();
        self.publish();
    }

    fn command(&mut self, operation: Operation, reply: Reply) {
        let result = match operation {
            Operation::Invite { device_id } => {
                self.invite(device_id, reply);
                return;
            }
            Operation::SwitchTo {
                device_id: Some(device_id),
            } => {
                self.shortcut_to(&device_id, Some(reply));
                return;
            }
            Operation::SwitchTo { device_id: None } => {
                self.end_transfer("local_request", None);
                Ok(())
            }
            Operation::SetEnabled { on } => {
                let result = self.set_enabled(on);
                match &result {
                    Ok(()) => {
                        tracing::info!(enabled = on, permission = ?self.status.permission, "KVM sharing changed")
                    }
                    Err(error) => {
                        tracing::info!(requested = on, %error, "KVM sharing change failed")
                    }
                }
                result
            }
            Operation::Answer { id, accept } => self.answer(id, accept),
            Operation::LeaveGroup => self.remove(self.key),
            Operation::RemoveMember { device_id } => self
                .group
                .as_ref()
                .and_then(|group| {
                    group
                        .members
                        .iter()
                        .find(|member| member.device_id == device_id)
                })
                .and_then(|member| Key::try_from(member.public_key.as_slice()).ok())
                .ok_or(Error::Invalid)
                .and_then(|key| self.remove(key)),
            Operation::SetLayout { screens } => self.set_layout(screens),
            Operation::SetSwapCtrlCommand { device_id, on } => {
                if self.group.as_ref().is_none_or(|group| {
                    !group
                        .members
                        .iter()
                        .any(|member| member.device_id == device_id)
                }) {
                    Err(Error::Invalid)
                } else {
                    self.end_transfer("settings_changed", None);
                    self.configure(|prefs| {
                        prefs.swap.insert(device_id, on);
                    })
                }
            }
            Operation::SetReleaseHotkey { hotkey } => {
                if capture::Hotkey::parse(&hotkey).is_err() {
                    Err(Error::Invalid)
                } else {
                    self.end_transfer("settings_changed", None);
                    self.configure(|prefs| prefs.release_hotkey = hotkey)
                }
            }
            Operation::SetRequireModifier { on } => {
                self.configure(|prefs| prefs.require_modifier = on)
            }
            Operation::SetTranslatedKeys { on } => {
                self.end_transfer("settings_changed", None);
                self.configure(|prefs| prefs.translated_keys = on)
            }
        };
        self.publish();
        let _ = reply.send(result);
    }

    fn set_enabled(&mut self, on: bool) -> Result<()> {
        if on {
            if !self.policy_allows() {
                return Err(Error::PolicyDenied);
            }
            if self
                .node
                .upgrade()
                .is_none_or(|node| node.proxy().is_some())
            {
                return Err(Error::NeedsDirect);
            }
            if !cfg!(any(windows, target_os = "macos", target_os = "linux", test)) {
                return Err(Error::Unsupported);
            }
        }
        self.configure(|prefs| prefs.enabled = on)?;
        if on {
            self.redials.clear();
            self.status = self.desktop.status();
            if matches!(
                self.status.permission,
                capture::Permission::NeedInputMonitoring | capture::Permission::NeedBoth
            ) {
                self.desktop.request_input_monitoring();
                tracing::info!(permission = ?self.status.permission, "KVM requested Input Monitoring");
            }
            self.refresh_desktop();
            self.discovery_at = Instant::now();
        } else {
            self.disable("sharing_disabled");
        }
        Ok(())
    }

    fn disable(&mut self, reason: &'static str) {
        self.end_transfer(reason, None);
        self.clear_peers(if self.policy_allows() {
            wire::KvmPairFailure::Unavailable
        } else {
            wire::KvmPairFailure::PolicyDenied
        });
        self.advertisement.take();
        self.advertisement_id.take();
        if let Some(node) = self.node.upgrade() {
            node.set_service_kvm_ready(false);
        }
    }

    fn tick(&mut self, now: Instant) {
        self.switch_tick(now);
        if !self.enabled() {
            if !self.peers.is_empty()
                || self.advertisement.is_some()
                || self
                    .node
                    .upgrade()
                    .is_some_and(|node| node.service_owns_kvm() && node.near_kvm_ready())
            {
                self.disable("sharing_unavailable");
            }
        } else {
            if now >= self.options_at {
                self.options_at = now + Duration::from_secs(2);
                self.refresh_desktop();
            }
            if now >= self.discovery_at {
                self.discovery_at = now + Duration::from_secs(5);
                self.discover(now);
            }
            self.expire_peers(now);
        }
        if now >= self.publish_at {
            self.publish_at = now + Duration::from_millis(150);
            self.publish();
        }
    }

    fn put_preferences(&mut self, next: Preferences) -> Result<()> {
        use std::io::Write;
        let mut file = tempfile::NamedTempFile::new_in(self.path.parent().ok_or(Error::Invalid)?)?;
        serde_json::to_writer(file.as_file_mut(), &next).map_err(std::io::Error::other)?;
        file.flush()?;
        file.as_file().sync_all()?;
        file.persist(&self.path).map_err(|error| error.error)?;
        self.prefs = next;
        Ok(())
    }

    fn configure(&mut self, update: impl FnOnce(&mut Preferences)) -> Result<()> {
        let mut next = self.prefs.clone();
        update(&mut next);
        self.put_preferences(next)
    }

    fn publish(&self) {
        let role = self.switching.role();
        let peer_id = self
            .switching
            .peer()
            .and_then(|key| {
                self.group
                    .as_ref()
                    .and_then(|group| layout::member(group, &key))
            })
            .map(|member| &member.device_id);
        let members = self.group.as_ref().map_or_else(
            || std::slice::from_ref(&self.local),
            |group| group.members.as_slice(),
        );
        let members = members.iter().map(|member| {
            let local = member.public_key == self.key;
            let connected = self.peers.values().any(|peer| peer.authorized && peer.remote.key.as_slice() == member.public_key);
            let online = local || connected || self.lan.iter().any(|hint| hint.id == member.device_id)
                || self.account.get(&member.device_id).is_some_and(|device| device.online);
            let screens = member.screens.iter().map(|screen| json!({
                "deviceId": member.device_id, "displayId": screen.display_id.to_string(),
                "width": screen.width, "height": screen.height, "x": screen.x, "y": screen.y,
            })).collect::<Vec<_>>();
            json!({"deviceId": member.device_id, "name": member.name, "platform": platform(member.platform()),
                "online": online, "direct": local || connected,
                "swapCtrlCommand": self.prefs.swap.get(&member.device_id).copied().unwrap_or(false), "screens": screens})
        }).collect::<Vec<_>>();
        let permission = match self.status.permission {
            capture::Permission::Granted => "granted",
            capture::Permission::NeedAccessibility => "needAccessibility",
            capture::Permission::NeedInputMonitoring => "needInputMonitoring",
            capture::Permission::NeedBoth => "needBoth",
            capture::Permission::NotApplicable => "notApplicable",
        };
        let invites = self
            .peers
            .iter()
            .filter_map(|(id, peer)| {
                let approval = peer.approval.as_ref()?;
                Some(
                    json!({"id": id, "fromId": peer.remote.id, "fromName": peer.remote.name,
                "platform": platform(peer.remote.platform), "fingerprint": peer.remote.fingerprint,
                "sas": peer.remote.sas, "expiresAtMs": approval.expires_ms}),
                )
            })
            .collect::<Vec<_>>();
        let snapshot = json!({
            "enabled": self.enabled(), "role": role, "peerId": peer_id, "members": members,
            "captureSupported": self.status.supported, "permission": permission,
            "secureInputActive": self.status.secure_input, "releaseHotkey": self.prefs.release_hotkey,
            "requireModifier": self.prefs.require_modifier, "translatedKeys": self.prefs.translated_keys,
            "candidates": self.candidate_values(), "invites": invites,
        }).to_string();
        self.snapshots.send_if_modified(|current| {
            if *current == snapshot {
                false
            } else {
                *current = snapshot;
                true
            }
        });
    }

    fn transfer_peer(&self, key: Key) -> Option<u64> {
        self.peers
            .iter()
            .find_map(|(id, peer)| (peer.authorized && peer.remote.key == key).then_some(*id))
    }

    fn send(&self, peer: u64, packet: wire::KvmPacket) -> bool {
        #[cfg(test)]
        if self.silence_heartbeats
            && matches!(packet.action, Some(wire::kvm_packet::Action::Heartbeat(_)))
        {
            return true;
        }

        self.peers
            .get(&peer)
            .is_some_and(|peer| peer.outgoing.try_send(packet).is_ok())
    }
}

fn platform(value: wire::Platform) -> &'static str {
    match value {
        wire::Platform::Windows => "windows",
        wire::Platform::Macos => "macos",
        wire::Platform::Linux => "linux",
        wire::Platform::Android => "android",
        wire::Platform::Ios => "ios",
        wire::Platform::Web => "web",
        _ => "unknown",
    }
}

#[cfg(feature = "clipboard")]
use crate::race::message as crate_message;
