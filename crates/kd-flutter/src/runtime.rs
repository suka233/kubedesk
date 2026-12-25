use std::{
    cell::{Cell, RefCell},
    collections::{BTreeMap, BTreeSet, HashMap},
    mem::ManuallyDrop,
    net::IpAddr,
    rc::Rc,
    sync::{
        Arc, Mutex, OnceLock,
        atomic::{AtomicU64, Ordering},
    },
    time::{Duration, Instant},
};

use futures::{FutureExt, StreamExt, stream::FuturesUnordered};
#[cfg(any(windows, test))]
use kd_agent::control_client::WindowsServiceAccess;
use kd_sdk::account::DeviceClaimResult;
use kd_sdk::unstable_internal::{
    HostServerStatus, SessionDiagnostics, SwitchError, SwitchEvent, SwitchInitiator, SwitchState,
    internal::{
        kd_overlay,
        kd_rendezvous::shutdown_control_connections,
        kd_session::runtime::{
            DisplayPresentationReceiver, GameModeControl, GameModeStatus, PresentationFrame,
            RuntimeOperation, VideoMeasurement, VideoPresentation, in_runtime_operation,
        },
        start_runtime_watchdog,
    },
};
use kd_sdk::{Approval, ApprovalMode, HostEvent, KubeDesk};
use tokio::{
    runtime::Runtime,
    sync::{mpsc, oneshot, watch},
    task::{AbortHandle, JoinError, JoinSet, LocalSet},
};

use crate::{
    account::{ClaimPublisher, ClaimTarget},
    api::*,
    assistance, control_switch, display_controls,
    frb_generated::StreamSink,
    host_platform, logging, texture,
};

#[cfg(test)]
#[path = "agent_tests.rs"]
mod agent_tests;
#[cfg(test)]
#[path = "claim_tests.rs"]
mod claim_tests;
#[cfg(test)]
#[path = "network_tests.rs"]
mod network_tests;
#[cfg(test)]
#[path = "service_tests.rs"]
mod service_tests;
#[cfg(windows)]
#[path = "windows_elevation.rs"]
mod windows_elevation;

#[path = "cast.rs"]
pub(crate) mod cast;
#[path = "second_screen.rs"]
pub(crate) mod second_screen;
#[path = "tunnel.rs"]
mod tunnel;

type Reply<T> = oneshot::Sender<Result<T, BridgeError>>;
type ViewerCommand = (SessionCommand, Reply<()>, u64);
type SessionSender = mpsc::Sender<ViewerCommand>;
type Sessions = Rc<RefCell<HashMap<String, ViewerActor>>>;
type Attempts = Rc<RefCell<HashMap<String, AbortHandle>>>;

struct ViewerActor {
    commands: SessionSender,
    display_commands: mpsc::Sender<(display_controls::Request, Reply<String>)>,
    closes: mpsc::UnboundedSender<Reply<()>>,
    switch: Option<SwitchInitiator>,
    match_gate: Rc<MatchGate>,
}

struct ViewerCommands {
    commands: mpsc::Receiver<ViewerCommand>,
    display_requests: mpsc::Receiver<(display_controls::Request, Reply<String>)>,
    closes: mpsc::UnboundedReceiver<Reply<()>>,
    match_gate: Rc<MatchGate>,
}

#[derive(Default)]
struct MatchGate {
    generation: Cell<u64>,
    presenting_generation: Arc<AtomicU64>,
    blocked: Cell<bool>,
}

impl MatchGate {
    fn current(&self) -> u64 {
        self.generation.get()
    }

    fn begin(&self, generation: u64) {
        self.generation.set(generation);
        self.presenting_generation
            .store(generation, Ordering::Release);
        self.blocked.set(true);
    }

    fn finish(&self, generation: u64) {
        if self.current() == generation {
            self.presenting_generation.store(0, Ordering::Release);
            self.blocked.set(false);
        }
    }
}

fn match_sensitive_command(kind: &str) -> bool {
    matches!(
        kind,
        "move" | "button" | "wheel" | "key" | "text" | "display"
    )
}

static COMMANDS: OnceLock<Mutex<Option<mpsc::Sender<Command>>>> = OnceLock::new();
static SINK: OnceLock<Mutex<Option<StreamSink<NativeEvent>>>> = OnceLock::new();
type FeatureRegistry = Rc<RefCell<HashMap<String, Rc<crate::features::Features>>>>;

thread_local! {
    // Thread-local teardown never drops the executor. During process exit the
    // runtime's workers are already gone and dropping it there panics, which
    // aborts the process. `shutdown` releases it explicitly.
    static EXECUTOR: ManuallyDrop<RefCell<Option<Executor>>> =
        const { ManuallyDrop::new(RefCell::new(None)) };
    #[cfg(test)]
    static TEST_EVENTS: RefCell<Vec<NativeEvent>> = const { RefCell::new(Vec::new()) };
}
#[cfg(any(not(target_os = "macos"), test))]
struct Executor {
    local: LocalSet,
    runtime: Runtime,
}

#[cfg(all(target_os = "macos", not(test)))]
struct Executor {
    stop: oneshot::Sender<()>,
    runtime: tokio::runtime::Handle,
}

pub(crate) fn initialize() -> bool {
    EXECUTOR.with(|owner| {
        if owner.borrow().is_some() {
            return true;
        }
        logging::initialize();
        #[cfg(target_os = "linux")]
        let _ = host_platform::can_host();
        let Ok(runtime) = tokio::runtime::Builder::new_multi_thread()
            .enable_all()
            .build()
        else {
            return false;
        };
        let (sender, receiver) = mpsc::channel(256);
        let Ok(executor) = start_executor(runtime, receiver) else {
            return false;
        };
        *COMMANDS
            .get_or_init(|| Mutex::new(None))
            .lock()
            .expect("command registry poisoned") = Some(sender);
        *owner.borrow_mut() = Some(executor);
        true
    })
}

#[cfg(any(not(target_os = "macos"), test))]
fn start_executor(
    runtime: Runtime,
    receiver: mpsc::Receiver<Command>,
) -> std::io::Result<Executor> {
    #[cfg(windows)]
    kd_sdk::unstable_internal::internal::prioritize_runtime_thread();
    let local = LocalSet::new();
    start_runtime_watchdog(&local);
    local.spawn_local(Root::default().run(receiver, kd_overlay::interfaces));
    Ok(Executor { local, runtime })
}

#[cfg(all(target_os = "macos", not(test)))]
fn start_executor(
    runtime: Runtime,
    receiver: mpsc::Receiver<Command>,
) -> std::io::Result<Executor> {
    // Keep the AppKit event loop responsive to desktop recovery if a session stalls.
    let (stop, stopped) = oneshot::channel();
    let handle = runtime.handle().clone();
    std::thread::Builder::new()
        .name("native-sessions".into())
        .stack_size(8 * 1024 * 1024)
        .spawn(move || {
            kd_sdk::unstable_internal::internal::prioritize_runtime_thread();
            let local = LocalSet::new();
            start_runtime_watchdog(&local);
            local.spawn_local(Root::default().run(receiver, kd_overlay::interfaces));
            let _ = local.block_on(&runtime, stopped);
            drop(local);
            runtime.shutdown_background();
        })?;
    Ok(Executor {
        stop,
        runtime: handle,
    })
}

pub(crate) fn poll() {
    #[cfg(any(not(target_os = "macos"), test))]
    EXECUTOR.with(|owner| {
        if let Some(executor) = owner.borrow().as_ref() {
            executor
                .local
                .block_on(&executor.runtime, async { tokio::task::yield_now().await });
        }
    });
}

pub(crate) fn shutdown() {
    *COMMANDS
        .get_or_init(|| Mutex::new(None))
        .lock()
        .expect("command registry poisoned") = None;
    EXECUTOR.with(|owner| {
        #[cfg(any(not(target_os = "macos"), test))]
        if let Some(Executor { local, runtime }) = owner.borrow_mut().take() {
            shutdown_control_connections(runtime.handle());
            drop(local);
            runtime.shutdown_background();
        }
        #[cfg(all(target_os = "macos", not(test)))]
        if let Some(Executor { stop, runtime }) = owner.borrow_mut().take() {
            shutdown_control_connections(&runtime);
            // A stalled session must not block the platform thread during shutdown.
            let _ = stop.send(());
        }
    });
    logging::flush_on_shutdown();
}

pub(crate) fn set_sink(sink: StreamSink<NativeEvent>) {
    *SINK
        .get_or_init(|| Mutex::new(None))
        .lock()
        .expect("event sink poisoned") = Some(sink);
    emit(NativeEvent {
        kind: "ready".into(),
        ..Default::default()
    });
}
pub(crate) fn emit(event: NativeEvent) {
    #[cfg(test)]
    TEST_EVENTS.with(|events| events.borrow_mut().push(event.clone()));
    in_runtime_operation(RuntimeOperation::Callback, || {
        let mut sink = SINK
            .get_or_init(|| Mutex::new(None))
            .lock()
            .expect("event sink poisoned");
        if sink.as_ref().is_some_and(|sink| sink.add(event).is_err()) {
            *sink = None;
        }
    });
}

fn event_sink_ready() -> bool {
    SINK.get_or_init(|| Mutex::new(None))
        .lock()
        .expect("event sink poisoned")
        .is_some()
}

#[cfg(windows)]
async fn windows_desktop_access() -> WindowsServiceAccess {
    tokio::task::spawn_blocking(kd_agent::windows::control::desktop_access)
        .await
        .unwrap_or(WindowsServiceAccess::Starting)
}

fn command_sender() -> Result<mpsc::Sender<Command>, BridgeError> {
    COMMANDS
        .get_or_init(|| Mutex::new(None))
        .lock()
        .expect("command registry poisoned")
        .clone()
        .ok_or_else(|| {
            BridgeError::new(
                "unsupported",
                "Initialize the texture plugin on the platform thread first",
            )
        })
}

fn remote_near_error() -> BridgeError {
    BridgeError::new("remoteSession", "This is a Remote Desktop session")
}

fn dispatch(command: Command) -> Result<(), BridgeError> {
    command_sender()?
        .try_send(command)
        .map_err(|_| BridgeError::new("rate_limited", "The native command queue is full or closed"))
}
async fn receive<T>(receiver: oneshot::Receiver<Result<T, BridgeError>>) -> Result<T, BridgeError> {
    receiver
        .await
        .map_err(|_| BridgeError::new("network", "The native operation was cancelled"))?
}

enum Command {
    Start {
        directory: String,
        server: String,
        pin: Option<Vec<u8>>,
        approval_mode: ApprovalMode,
        otp_length: u32,
        permissions: Vec<String>,
        agent_enabled: bool,
        lan_discovery: bool,
        proxy: Option<String>,
        reply: Reply<ClientInfo>,
    },
    ReconnectServer(Reply<()>),
    Connect {
        operation: String,
        peer: String,
        password: Option<zeroize::Zeroizing<String>>,
        remember_password: bool,
        path: String,
        view_only: bool,
        accept: bool,
        connect_code: String,
        cursor_follow: bool,
        preferred_video_codec: Option<kd_sdk::VideoCodec>,
        defer_display_selection: bool,
        tunnel_only: bool,
        reply: Reply<SessionInfo>,
    },
    HasSavedPassword(String, Reply<bool>),
    ForgetPassword(String, Reply<()>),
    Cancel(String, Reply<()>),
    Session(String, SessionCommand, Reply<()>),
    Approve(u64, bool, Vec<String>, Reply<()>),
    Refresh(Reply<String>),
    DisconnectHost(String, Reply<()>),
    AndroidHost(bool, Reply<ClientInfo>),
    Feature(String, String, Reply<String>),
    ClipboardSend(String, ClipboardContentInfo, Reply<()>),
    WorkspaceScreenshot(String, bool, Reply<WorkspaceScreenshotInfo>),
    Assistance(assistance::AssistanceRequest, Reply<String>),
    Account(crate::account::AccountRequest, Reply<String>),
    ConnectAssistance(String, assistance::AssistanceRequest, Reply<SessionInfo>),
    Password(Option<String>, Reply<()>),
    Stop(Reply<()>),
}

#[allow(clippy::too_many_arguments)]
pub(crate) async fn start(
    directory: String,
    server: String,
    pin: Option<Vec<u8>>,
    approval_mode: ApprovalMode,
    otp_length: u32,
    permissions: Vec<String>,
    agent_enabled: bool,
    lan_discovery: bool,
    proxy: Option<String>,
) -> Result<ClientInfo, BridgeError> {
    let (reply, received) = oneshot::channel();
    dispatch(Command::Start {
        directory,
        server,
        pin,
        approval_mode,
        otp_length,
        permissions,
        agent_enabled,
        lan_discovery,
        proxy,
        reply,
    })?;
    receive(received).await
}
#[allow(clippy::too_many_arguments)]
pub(crate) async fn connect(
    operation: String,
    peer: String,
    password: Option<String>,
    remember_password: bool,
    path: String,
    view_only: bool,
    accept: bool,
    connect_code: String,
    cursor_follow: bool,
    preferred_video_codec: Option<String>,
    defer_display_selection: bool,
    tunnel_only: bool,
) -> Result<SessionInfo, BridgeError> {
    let (reply, received) = oneshot::channel();
    dispatch(Command::Connect {
        operation,
        peer,
        password: password.map(zeroize::Zeroizing::new),
        remember_password,
        path,
        view_only,
        accept,
        connect_code,
        cursor_follow,
        preferred_video_codec: display_controls::parse_video_codec(
            preferred_video_codec.as_deref().unwrap_or("auto"),
        )?,
        defer_display_selection,
        tunnel_only,
        reply,
    })?;
    receive(received).await
}
pub(crate) async fn has_saved_password(peer: String) -> Result<bool, BridgeError> {
    let (reply, received) = oneshot::channel();
    dispatch(Command::HasSavedPassword(peer, reply))?;
    receive(received).await
}
pub(crate) async fn forget_password(peer: String) -> Result<(), BridgeError> {
    let (reply, received) = oneshot::channel();
    dispatch(Command::ForgetPassword(peer, reply))?;
    receive(received).await
}
pub(crate) async fn cancel_connect(operation: String) -> Result<(), BridgeError> {
    let (reply, received) = oneshot::channel();
    dispatch(Command::Cancel(operation, reply))?;
    receive(received).await
}
pub(crate) async fn session_command(
    id: String,
    command: SessionCommand,
) -> Result<(), BridgeError> {
    let (reply, received) = oneshot::channel();
    if command.kind == "close" {
        command_sender()?
            .send(Command::Session(id, command, reply))
            .await
            .map_err(|_| BridgeError::new("closed", "The native command queue has closed"))?;
    } else {
        dispatch(Command::Session(id, command, reply))?;
    }
    receive(received).await
}
pub(crate) async fn approve(
    id: u64,
    allow: bool,
    permissions: Vec<String>,
) -> Result<(), BridgeError> {
    let (reply, received) = oneshot::channel();
    dispatch(Command::Approve(id, allow, permissions, reply))?;
    receive(received).await
}
pub(crate) async fn set_fixed_password(password: Option<String>) -> Result<(), BridgeError> {
    let (reply, received) = oneshot::channel();
    dispatch(Command::Password(password, reply))?;
    receive(received).await
}
pub(crate) async fn reconnect_server() -> Result<(), BridgeError> {
    let (reply, received) = oneshot::channel();
    dispatch(Command::ReconnectServer(reply))?;
    receive(received).await
}
pub(crate) async fn stop() -> Result<(), BridgeError> {
    let (reply, received) = oneshot::channel();
    dispatch(Command::Stop(reply))?;
    let result = receive(received).await;
    *SINK
        .get_or_init(|| Mutex::new(None))
        .lock()
        .expect("event sink poisoned") = None;
    result
}

pub(crate) async fn feature_call(id: String, payload: String) -> Result<String, BridgeError> {
    if payload.len() > 131072 {
        return Err(BridgeError::new(
            "invalid_argument",
            "Feature request too large",
        ));
    }
    let (reply, received) = oneshot::channel();
    dispatch(Command::Feature(id, payload, reply))?;
    receive(received).await
}
pub(crate) async fn clipboard_send(
    id: String,
    content: ClipboardContentInfo,
) -> Result<(), BridgeError> {
    let (reply, received) = oneshot::channel();
    dispatch(Command::ClipboardSend(id, content, reply))?;
    receive(received).await
}
pub(crate) async fn workspace_screenshot(
    id: String,
    clipboard: bool,
) -> Result<WorkspaceScreenshotInfo, BridgeError> {
    let (reply, received) = oneshot::channel();
    dispatch(Command::WorkspaceScreenshot(id, clipboard, reply))?;
    receive(received).await
}
pub(crate) async fn refresh_password() -> Result<String, BridgeError> {
    let (reply, received) = oneshot::channel();
    dispatch(Command::Refresh(reply))?;
    receive(received).await
}
pub(crate) async fn disconnect_host(id: String) -> Result<(), BridgeError> {
    let (reply, received) = oneshot::channel();
    dispatch(Command::DisconnectHost(id, reply))?;
    receive(received).await
}
pub(crate) async fn set_android_host(enabled: bool) -> Result<ClientInfo, BridgeError> {
    let (reply, received) = oneshot::channel();
    dispatch(Command::AndroidHost(enabled, reply))?;
    receive(received).await
}
pub(crate) async fn assistance_call(id: String, payload: String) -> Result<(), BridgeError> {
    assistance::request(&payload)?;
    session_command(
        id,
        SessionCommand {
            kind: "assistance".into(),
            text: payload,
            x: 0.0,
            y: 0.0,
            code: 0,
            down: false,
            scroll_phase: None,
            momentum_phase: None,
        },
    )
    .await
}
pub(crate) async fn account_call(payload: String) -> Result<String, BridgeError> {
    let request = crate::account::request(&payload)?;
    let (reply, received) = oneshot::channel();
    dispatch(Command::Account(request, reply))?;
    receive(received).await
}
pub(crate) async fn client_assistance(payload: String) -> Result<String, BridgeError> {
    let request = assistance::request(&payload)?;
    let (reply, received) = oneshot::channel();
    dispatch(Command::Assistance(request, reply))?;
    receive(received).await
}
pub(crate) async fn host_group_chat_send(text: String) -> Result<(), BridgeError> {
    let request = assistance::AssistanceRequest {
        kind: "host_group_chat_send".into(),
        text,
        ..Default::default()
    };
    let (reply, received) = oneshot::channel();
    dispatch(Command::Assistance(request, reply))?;
    receive(received).await.map(|_| ())
}
pub(crate) async fn connect_assistance(
    operation: String,
    payload: String,
) -> Result<SessionInfo, BridgeError> {
    let request = assistance::request(&payload)?;
    let (reply, received) = oneshot::channel();
    dispatch(Command::ConnectAssistance(operation, request, reply))?;
    receive(received).await
}
#[cfg(target_os = "android")]
pub(crate) fn projection_stopped() {
    let (reply, _) = oneshot::channel();
    let _ = dispatch(Command::AndroidHost(false, reply));
}
pub(crate) fn wire_permissions(names: &[String]) -> Result<Vec<kd_sdk::Permission>, BridgeError> {
    use kd_sdk::Permission::*;
    let mut result = Vec::new();
    for name in names {
        result.extend(match name.as_str() {
            "view" => vec![View, Chat],
            "input" if cfg!(any(target_os = "macos", windows)) => vec![Input, Privacy, Annotation],
            "input" if cfg!(target_os = "linux") => vec![Input, Annotation],
            "input" => vec![Input, Privacy],
            "clipboard" => vec![ClipboardRead, ClipboardWrite],
            "file" => vec![FileRead, FileWrite],
            "audio" => vec![Audio],
            "voice" => vec![Voice],
            "terminal" => vec![Terminal],
            "tunnel" => vec![Tunnel],
            "restart" => vec![Restart],
            "agent" => vec![Agent],
            _ => return Err(BridgeError::new("invalid_argument", "Invalid permission")),
        });
    }
    Ok(result)
}
pub(crate) fn permission_names(grants: &[kd_sdk::Permission]) -> Vec<String> {
    use kd_sdk::Permission::*;
    let mut result = Vec::new();
    for (name, required) in [
        ("view", vec![View]),
        ("input", vec![Input]),
        ("clipboard", vec![ClipboardRead, ClipboardWrite]),
        ("file", vec![FileRead, FileWrite]),
        ("audio", vec![Audio]),
        ("voice", vec![Voice]),
        ("restart", vec![Restart]),
        ("terminal", vec![Terminal]),
        ("tunnel", vec![Tunnel]),
        ("agent", vec![Agent]),
    ] {
        if required.iter().all(|p| grants.contains(p)) {
            result.push(name.into());
        }
    }
    result
}

#[derive(Default)]
struct Root {
    desk: Option<KubeDesk>,
    casting: cast::Casting,
    kvm: Option<crate::kvm::Bridge>,
    kvm_service_mode: bool,
    second_screen: second_screen::Bridge,
    account: Option<(String, kd_sdk::account::AccountClient)>,
    account_events: Option<tokio::sync::watch::Receiver<Option<kd_sdk::account::AccountUser>>>,
    account_pending: Rc<std::cell::Cell<usize>>,
    claim_retry_context: Option<(String, String, String)>,
    host: Option<kd_sdk::HostHandle>,
    host_collaboration: Option<crate::collaboration::HostObserver>,
    server_status: Option<watch::Receiver<HostServerStatus>>,
    controller: JoinSet<()>,
    #[cfg(windows)]
    service_probe: JoinSet<WindowsServiceProbe>,
    #[cfg(any(windows, test))]
    waiting_for_service: Option<WindowsServiceAccess>,
    #[cfg(test)]
    current_console: Option<bool>,
    #[cfg(any(windows, test))]
    windows_host_status: Option<(bool, kd_agent::control_protocol::WindowsHostStatus)>,
    interface_addresses: Option<BTreeSet<IpAddr>>,
    startup: JoinSet<StartupHost>,
    service: Option<crate::service_host::ServiceHost>,
    service_directory: std::path::PathBuf,
    app_directory: std::path::PathBuf,
    app_server: String,
    info: Option<ClientInfo>,
    sessions: Sessions,
    switches: HashMap<(String, u64), Option<oneshot::Sender<SwitchEvent>>>,
    attempts: Attempts,
    features: FeatureRegistry,
    local_root: std::path::PathBuf,
    approval_mode: ApprovalMode,
    app_pin: Option<[u8; 32]>,
    app_proxy: Option<kd_sdk::ProxyConfig>,
    macos_controller: bool,
    macos_handoff: bool,
    windows_handoff: bool,
    #[cfg(windows)]
    elevation: windows_elevation::Host,
    otp_length: usize,
    host_permissions: Vec<kd_sdk::Permission>,
    agent_enabled: bool,
    lan_discovery: bool,
    agent_events: Option<tokio::sync::broadcast::Receiver<kd_sdk::AgentEvent>>,
    agent_generation: u64,
    agent_confirmations: HashMap<String, (u64, String, Instant)>,
    agent_confirmation_events: HashMap<String, NativeEvent>,
    agent_paused: BTreeSet<String>,
    host_peers: HashMap<String, String>,
    #[cfg(target_os = "android")]
    android_host_enabled: bool,
    #[cfg(target_os = "android")]
    android_permissions: Vec<kd_sdk::Permission>,
}

type ServiceConnection = (
    kd_agent::control_client::Client,
    tokio::sync::watch::Receiver<kd_agent::control_protocol::Snapshot>,
);
#[cfg(windows)]
struct WindowsServiceProbe {
    access: WindowsServiceAccess,
    status: Option<kd_agent::control_protocol::WindowsHostStatus>,
    panel: Option<std::io::Result<ServiceConnection>>,
}

type AppHost = (kd_sdk::HostHandle, Option<String>);

enum StartupHost {
    App(Result<Box<AppHost>, kd_sdk::Error>),
    Service(ServiceConnection),
    WaitingForService,
}

pub(crate) fn emit_approval_mode(mode: ApprovalMode) {
    let value = serde_json::to_value(mode).expect("serializable approval mode");
    emit(NativeEvent {
        kind: "approval_mode".into(),
        text: value.as_str().expect("approval mode string").into(),
        ..Default::default()
    });
}

fn emit_host_security(host: &kd_sdk::HostHandle) {
    emit(NativeEvent {
        kind: "host_security".into(),
        text: crate::host_security::state_json(&host.host_security(), host.settings_lock_state()),
        ..Default::default()
    });
}

fn local_client_info(desk: &KubeDesk) -> ClientInfo {
    ClientInfo {
        device_id: desk.device_id(),
        fingerprint: desk.fingerprint(),
        status: "offline".into(),
        one_time_password: String::new(),
        has_fixed_password: desk.core_node().has_fixed_password(),
        start_error: None,
        retry_at_ms: None,
        retry_reason: None,
    }
}

fn apply_server_status(info: &mut ClientInfo, status: HostServerStatus, desk: Option<&KubeDesk>) {
    info.start_error = None;
    info.retry_at_ms = status.retry_at_ms();
    info.retry_reason = None;
    info.status = match status {
        HostServerStatus::Offline => "offline",
        HostServerStatus::Connecting { .. } => {
            info.retry_reason = desk
                .and_then(|desk| desk.core_node().registration_retry_reason())
                .map(str::to_owned);
            "connecting"
        }
        HostServerStatus::Online => {
            info.device_id = desk.and_then(KubeDesk::device_id);
            "online"
        }
        HostServerStatus::Error { code, message } => {
            info.start_error = Some(BridgeError::new(code, message));
            "error"
        }
    }
    .into();
}

fn addresses_changed(
    previous: &mut Option<BTreeSet<IpAddr>>,
    interfaces: Vec<kd_overlay::InterfaceAddress>,
) -> bool {
    let current = interfaces
        .into_iter()
        .map(|interface| interface.address)
        .collect();
    let changed = previous.as_ref().is_some_and(|old| old != &current);
    *previous = Some(current);
    changed
}

impl Root {
    fn remote_service_session(&self) -> bool {
        if !self
            .desk
            .as_ref()
            .is_some_and(|desk| desk.core_node().near_service_managed())
        {
            return false;
        }
        #[cfg(test)]
        if let Some(console) = self.current_console {
            return !console;
        }
        #[cfg(windows)]
        return !kd_core::internal::kd_capture::windows::virtual_display::current_console();
        #[cfg(not(windows))]
        false
    }

    fn set_desk(&mut self, desk: Option<KubeDesk>) {
        self.kvm.take();
        if cfg!(any(windows, test))
            && desk
                .as_ref()
                .is_some_and(|desk| desk.core_node().near_service_managed())
        {
            self.kvm_service_mode = true;
        }
        self.kvm = desk
            .as_ref()
            .filter(|_| !self.kvm_service_mode)
            .and_then(|desk| {
                let account = self
                    .account
                    .as_ref()
                    .filter(|(server, _)| {
                        desk.core_node().server_address() == Some(server.trim_end_matches('/'))
                    })
                    .map(|(_, account)| account.clone());
                crate::kvm::Bridge::attach(desk, account)
                    .inspect_err(
                        |error| tracing::warn!(%error, "keyboard and mouse sharing unavailable"),
                    )
                    .ok()
            });
        self.desk = desk;
    }

    fn refresh_kvm_account(&mut self) {
        if self.kvm_service_mode {
            if let Some(service) = &mut self.service {
                service.kvm_account(self.account.as_ref());
            }
            return;
        }
        let configured = self
            .desk
            .as_ref()
            .and_then(|desk| desk.core_node().server_address());
        let account = self
            .account
            .as_ref()
            .filter(|(server, _)| configured == Some(server.trim_end_matches('/')))
            .map(|(_, account)| account.clone());
        if let Some(bridge) = &mut self.kvm {
            bridge.account(account);
        }
    }

    fn kvm_backend(&self) -> Result<crate::kvm::Backend, BridgeError> {
        if self.remote_service_session() {
            return Err(remote_near_error());
        }
        if self.kvm_service_mode {
            return self
                .service
                .as_ref()
                .map(|service| crate::kvm::Backend::Service(service.client.clone()))
                .ok_or_else(crate::kvm::unavailable);
        }
        self.kvm
            .as_ref()
            .map(crate::kvm::Bridge::backend)
            .ok_or_else(crate::kvm::unavailable)
    }

    fn switch_backend(&self) -> Option<control_switch::Backend> {
        if let Some(service) = &self.service {
            return service
                .switch_ready
                .then(|| control_switch::Backend::Service(service.client.clone()));
        }
        self.host.as_ref().map(|host| control_switch::Backend::App {
            issuer: host.switch_issuer(),
            responder: host.switch_responder(),
        })
    }

    async fn switch_available(
        &self,
        id: &str,
    ) -> Result<(SwitchInitiator, control_switch::Backend), SwitchError> {
        if !control_switch::DESKTOP || !event_sink_ready() {
            return Err(SwitchError::UnsupportedPlatform);
        }
        let switch = self
            .sessions
            .borrow()
            .get(id)
            .ok_or(SwitchError::Unavailable)?
            .switch
            .clone()
            .ok_or(SwitchError::PeerUnsupported)?;
        if !switch.peer_desktop_available() {
            return Err(SwitchError::Unavailable);
        }
        if switch.is_pending() {
            return Err(SwitchError::Busy);
        }
        if !switch.is_direct()
            && self
                .service
                .as_ref()
                .is_some_and(|service| !service.same_server(&self.app_server, self.app_pin))
        {
            return Err(SwitchError::HostUnavailable);
        }
        let backend = self.switch_backend().ok_or(SwitchError::HostUnavailable)?;
        backend.check(switch.is_direct()).await?;
        Ok((switch, backend))
    }

    async fn control_switch(
        &mut self,
        request: assistance::AssistanceRequest,
    ) -> Result<String, BridgeError> {
        let id = request.session_id;
        match request.kind.as_str() {
            "control_switch_availability" => {
                let reason = self.switch_available(&id).await.err();
                Ok(serde_json::json!(reason).to_string())
            }
            "control_switch_request" => {
                let (switch, backend) = self
                    .switch_available(&id)
                    .await
                    .map_err(control_switch::failure)?;
                switch
                    .start(backend, move |mut event| {
                        event.session_id.clone_from(&id);
                        control_switch::emit_switch(&event, None);
                    })
                    .map_err(control_switch::failure)?;
                Ok("null".into())
            }
            "control_switch_answer" => {
                let request_id = request.id.parse().map_err(|_| {
                    BridgeError::new("invalid_argument", "Invalid control switch request")
                })?;
                let backend = self
                    .switch_backend()
                    .ok_or_else(|| control_switch::failure(SwitchError::Unavailable))?;
                backend
                    .answer(id, request_id, request.allow)
                    .await
                    .map_err(control_switch::failure)?;
                Ok("null".into())
            }
            _ => Err(BridgeError::new(
                "invalid_argument",
                "Unknown control switch operation",
            )),
        }
    }

    fn switch_event(&mut self, event: SwitchEvent) {
        let key = (event.session_id.clone(), event.request_id);
        match event.state {
            SwitchState::Incoming { .. } => {
                self.switches.insert(key, None);
            }
            SwitchState::Connecting => {
                if let (Some(backend), Some(desk)) = (self.switch_backend(), self.desk.clone()) {
                    let (decision, mut committed) = oneshot::channel();
                    self.switches.insert(key, Some(decision));
                    let sessions = self.sessions.clone();
                    let features = self.features.clone();
                    let root = self.local_root.clone();
                    let session_id = event.session_id.clone();
                    let request_id = event.request_id;
                    tokio::task::spawn_local(async move {
                        let prepare = async {
                            let viewer = backend.connect(&desk, &session_id, request_id).await?;
                            register_viewer(viewer, sessions.clone(), features, root, None)
                                .await
                                .map_err(|_| SwitchError::ConnectionFailed)
                        };
                        let prepared = tokio::select! {
                            result = tokio::time::timeout(Duration::from_secs(60), prepare) => result.unwrap_or(Err(SwitchError::CredentialExpired)),
                            _ = &mut committed => return,
                        };
                        let result = prepared
                            .as_ref()
                            .map(|info| info.session_id.clone())
                            .map_err(|error| *error);
                        let reported = backend.connected(&session_id, request_id, result).await;
                        if let Ok(info) = prepared {
                            if reported.is_ok()
                                && let Ok(event) = committed.await
                            {
                                control_switch::emit_switch(&event, Some(info));
                            } else {
                                let (reply, _) = oneshot::channel();
                                close_viewer(&sessions, &info.session_id, reply);
                            }
                        }
                    });
                }
            }
            SwitchState::Completed { .. } => {
                if let Some(Some(decision)) = self.switches.remove(&key) {
                    let _ = decision.send(event);
                    return;
                }
            }
            SwitchState::Failed { .. } => {
                self.switches.remove(&key);
            }
            SwitchState::Requested => {}
        }
        control_switch::emit_switch(&event, None);
    }

    fn abandon_switches(&mut self) {
        for ((session_id, request_id), _) in self.switches.drain() {
            control_switch::emit_switch(
                &SwitchEvent {
                    session_id,
                    request_id,
                    state: SwitchState::Failed {
                        reason: SwitchError::Unavailable,
                    },
                },
                None,
            );
        }
    }

    async fn macos_helper_enabled(&self) -> bool {
        #[cfg(target_os = "macos")]
        {
            let directory = self.service_directory.clone();
            tokio::task::spawn_blocking(move || {
                kd_agent::control_client::macos_helper_enabled(&directory)
            })
            .await
            .unwrap_or(false)
        }
        #[cfg(not(target_os = "macos"))]
        false
    }

    async fn service_expected(&self) -> bool {
        #[cfg(windows)]
        return windows_desktop_access().await != WindowsServiceAccess::NotRunning;
        #[cfg(not(windows))]
        return self.macos_controller || self.macos_handoff;
    }

    async fn app_desk(&self, controller: bool) -> Result<KubeDesk, BridgeError> {
        let directory = if controller {
            let directory = self.service_directory.join("controller");
            if cfg!(windows)
                && !tokio::fs::try_exists(directory.join("known-peers.json"))
                    .await
                    .unwrap_or(false)
            {
                let peers = self.app_directory.join("known-peers.json");
                if tokio::fs::metadata(&peers)
                    .await
                    .is_ok_and(|metadata| metadata.is_file())
                {
                    tokio::fs::create_dir_all(&directory)
                        .await
                        .map_err(kd_sdk::Error::from)?;
                    tokio::fs::copy(peers, directory.join("known-peers.json"))
                        .await
                        .map_err(kd_sdk::Error::from)?;
                }
            }
            directory
        } else {
            self.app_directory.clone()
        };
        let mut builder = KubeDesk::builder()
            .data_dir(directory)
            .server(&self.app_server);
        #[cfg(windows)]
        if !controller && let Some(address) = self.elevation.listen {
            builder = builder.listen(address);
        }
        if let Some(pin) = self.app_pin {
            builder = builder.server_key(pin);
        }
        if let Some(proxy) = self.app_proxy.clone() {
            builder = builder.proxy(proxy);
        }
        Ok(tokio::task::spawn_blocking(move || builder.build())
            .await
            .map_err(std::io::Error::other)
            .map_err(kd_sdk::Error::from)??)
    }

    async fn begin_windows_handoff(&mut self, proxy: &str) -> Result<String, BridgeError> {
        if !cfg!(windows) {
            return Err(BridgeError::unsupported("Windows installation"));
        }
        #[cfg(windows)]
        if self.elevation.busy() {
            return Err(BridgeError::new(
                "busy",
                "End administrator mode before installing",
            ));
        }
        if self.windows_handoff
            || !self.sessions.borrow().is_empty()
            || !self.attempts.borrow().is_empty()
            || self.account_pending.get() != 0
            || self.casting.active_sends()
            || self.second_screen.has_attempts()
        {
            return Err(BridgeError::new(
                "busy",
                "End active operations before installing the service",
            ));
        }
        if self.service.is_some() || self.service_expected().await {
            return Ok("null".into());
        }
        let desk = self
            .desk
            .as_ref()
            .ok_or_else(|| BridgeError::new("offline", "Start the client first"))?;
        desk.core_node()
            .require_settings_unlocked()
            .map_err(kd_sdk::Error::from)?;
        self.cancel_startup().await;
        if let Some(host) = &mut self.host {
            host.stop_if_idle()
                .await
                .map_err(|error| BridgeError::new("busy", error.to_string()))?;
        }
        self.host = None;
        self.agent_events = None;
        self.set_desk(None);
        self.windows_handoff = true;
        // The same private state directory holds the key and server routing.
        // Keep proxy credentials out of the elevated command line and logs.
        let route = serde_json::json!({
            "server": self.app_server,
            "proxy": (!proxy.is_empty()).then_some(proxy),
            "pin": self.app_pin,
            "unattended": self.approval_mode,
        });
        tokio::fs::write(
            self.app_directory.join("install-route.json"),
            route.to_string(),
        )
        .await
        .map_err(kd_sdk::Error::from)?;
        Ok(serde_json::json!(self.app_directory).to_string())
    }

    async fn finish_windows_handoff(&mut self) -> Result<(), BridgeError> {
        if !self.windows_handoff {
            return Ok(());
        }
        if let Err(error) =
            tokio::fs::remove_file(self.app_directory.join("install-route.json")).await
            && error.kind() != std::io::ErrorKind::NotFound
        {
            tracing::warn!(%error, "unable to remove temporary service routing settings");
        }
        self.windows_handoff = false;
        #[cfg(windows)]
        {
            if windows_desktop_access().await != WindowsServiceAccess::NotRunning {
                self.update_windows_backend().await?;
                return Ok(());
            }
        }
        self.set_desk(Some(self.app_desk(false).await?));
        self.start_app_host().await?;
        Ok(())
    }

    #[cfg(any(windows, test))]
    async fn ensure_windows_controller(&mut self) -> Result<(), BridgeError> {
        if !self.controller.is_empty() {
            return Ok(());
        }
        if let Some(mut host) = self.host.take() {
            host.stop().await?;
            self.agent_events = None;
            self.close_agent_confirmations(None);
            self.agent_confirmation_events.clear();
            self.agent_paused.clear();
            self.host_peers.clear();
            emit(NativeEvent {
                kind: "host_reset".into(),
                ..Default::default()
            });
        }
        if self.casting.listener.is_some() {
            self.casting.reset().await;
        }
        let desk = match &self.desk {
            Some(desk) if desk.data_dir() == self.service_directory.join("controller") => {
                desk.clone()
            }
            _ => self.app_desk(true).await?,
        };
        desk.core_node().mark_near_service_managed();
        self.casting.bind(&desk);
        self.casting.publish_state();
        self.start_controller_registration(desk).await
    }

    async fn start_controller_registration(&mut self, desk: KubeDesk) -> Result<(), BridgeError> {
        desk.core_node()
            .set_controller_only(true)
            .await
            .map_err(kd_sdk::Error::from)?;
        let initial = if desk.core_node().server_address().is_some() {
            HostServerStatus::Connecting { retry_at: None }
        } else {
            HostServerStatus::Offline
        };
        let (status, changes) = watch::channel(initial);
        self.set_desk(Some(desk.clone()));
        self.server_status = Some(changes);
        self.controller.spawn_local(async move {
            if let Err(error) = desk
                .core_node()
                .maintain_controller_registration(status)
                .await
            {
                let error = BridgeError::from(kd_sdk::Error::from(error));
                tracing::warn!(%error, "controller registration failed");
            }
        });
        Ok(())
    }

    #[cfg(any(windows, test))]
    async fn wait_for_windows_service(
        &mut self,
        access: WindowsServiceAccess,
    ) -> Result<(), BridgeError> {
        self.ensure_windows_controller().await?;
        let access = if matches!(
            access,
            WindowsServiceAccess::OtherSession | WindowsServiceAccess::ReadOnly
        ) {
            access
        } else {
            WindowsServiceAccess::Starting
        };
        if self.waiting_for_service != Some(access) {
            self.waiting_for_service = Some(access);
            let reason = match access {
                WindowsServiceAccess::OtherSession => "other_session",
                WindowsServiceAccess::ReadOnly => "read_only",
                _ => "starting",
            };
            tracing::info!(reason, "local service control panel unavailable");
            let desk = self.desk.as_ref().expect("controller initialized");
            emit(NativeEvent {
                kind: "service_mode".into(),
                text: serde_json::json!({"enabled":false,"reason":reason,"app_name":desk.name()})
                    .to_string(),
                ..Default::default()
            });
            let status = self
                .server_status
                .as_mut()
                .map_or(HostServerStatus::Offline, |status| {
                    status.borrow_and_update().clone()
                });
            self.publish_controller_status(status);
        }
        Ok(())
    }

    #[cfg(any(windows, test))]
    fn publish_windows_host_status(
        &mut self,
        status: Option<kd_agent::control_protocol::WindowsHostStatus>,
    ) {
        if self.service.is_none()
            && let Some(desk) = &self.desk
            && let Some(status) = &status
            && status.device_id.is_some()
        {
            desk.core_node()
                .set_near_service_device_id(status.device_id.clone());
        }
        let status = status.map(|status| (self.service.is_none(), status));
        if self.windows_host_status != status {
            emit(NativeEvent {
                kind: "windows_host_status".into(),
                text: status.as_ref().map_or_else(
                    || "null".into(),
                    |(read_only, host)| {
                        serde_json::json!({"read_only": read_only, "host": host}).to_string()
                    },
                ),
                ..Default::default()
            });
            self.windows_host_status = status;
        }
    }

    #[cfg(any(windows, test))]
    fn publish_controller_status(&mut self, status: HostServerStatus) {
        let desk = self.desk.as_ref().expect("controller initialized");
        let mut info = local_client_info(desk);
        info.has_fixed_password = false;
        apply_server_status(&mut info, status, Some(desk));
        self.info = Some(info.clone());
        emit(NativeEvent {
            kind: "client".into(),
            client: Some(info),
            ..Default::default()
        });
    }

    async fn begin_macos_handoff(&mut self) -> Result<(), BridgeError> {
        if !cfg!(target_os = "macos") {
            return Err(BridgeError::unsupported("helper handoff"));
        }
        if self.macos_controller {
            return Ok(());
        }
        if !self.sessions.borrow().is_empty()
            || !self.attempts.borrow().is_empty()
            || self.account_pending.get() != 0
        {
            return Err(BridgeError::new(
                "busy",
                "End active operations before enabling the helper",
            ));
        }
        if let Some(desk) = &self.desk {
            desk.core_node()
                .require_settings_unlocked()
                .map_err(kd_sdk::Error::from)?;
        }
        let controller = self.app_desk(true).await?;
        controller
            .core_node()
            .set_controller_only(true)
            .await
            .map_err(kd_sdk::Error::from)?;
        self.cancel_startup().await;
        if let Some(host) = &mut self.host {
            host.stop_if_idle()
                .await
                .map_err(|error| BridgeError::new("busy", error.to_string()))?;
        }
        self.host = None;
        self.agent_events = None;
        self.set_desk(Some(controller));
        self.macos_handoff = true;
        self.macos_controller = true;
        Ok(())
    }

    async fn finish_macos_handoff(&mut self) -> Result<(), BridgeError> {
        self.await_startup().await;
        self.macos_handoff = false;
        if self.macos_helper_enabled().await {
            if self.service.is_none() {
                self.try_service().await;
            }
        } else if self.macos_controller {
            self.set_desk(Some(self.app_desk(false).await?));
            self.macos_controller = false;
            self.service = None;
            self.start_app_host().await?;
        }
        Ok(())
    }

    async fn try_service(&mut self) -> bool {
        match Self::connect_service(&self.service_directory).await {
            Some((client, states)) => self.attach_service(client, states).await.is_ok(),
            None => false,
        }
    }

    async fn connect_service(directory: &std::path::Path) -> Option<ServiceConnection> {
        let (client, states) = kd_agent::control_client::Client::connect(directory)
            .await
            .ok()?;
        if cfg!(target_os = "macos") && !states.borrow().shared_host_state {
            return None;
        }
        Some((client, states))
    }
    async fn attach_service(
        &mut self,
        client: kd_agent::control_client::Client,
        states: tokio::sync::watch::Receiver<kd_agent::control_protocol::Snapshot>,
    ) -> Result<(), BridgeError> {
        if let Some(mut host) = self.host.take() {
            host.stop().await?;
        }
        if self.controller.is_empty() {
            self.server_status = None;
        }
        self.abandon_switches();
        #[cfg(windows)]
        {
            self.kvm_service_mode = true;
            self.kvm.take();
            self.elevation.backend(false);
            self.elevation.emit();
            if self.desk.is_some() {
                self.ensure_windows_controller().await?;
            }
            self.waiting_for_service = None;
        }
        if !cfg!(windows)
            && let Some(desk) = &self.desk
            && let Err(error) = desk.core_node().set_controller_only(true).await
        {
            tracing::warn!(%error, "controller-only registration unavailable");
        }
        self.agent_events = None;
        self.close_agent_confirmations(None);
        self.agent_confirmation_events.clear();
        self.agent_paused.clear();
        self.host_peers.clear();
        emit(NativeEvent {
            kind: "host_reset".into(),
            ..Default::default()
        });
        let snapshot = states.borrow().clone();
        self.emit_service_mode(&snapshot);
        let mut service = crate::service_host::ServiceHost::new(client, states);
        if control_switch::DESKTOP && snapshot.switch_supported && event_sink_ready() {
            service.switch_ready = service
                .call(kd_agent::control_protocol::Command::SwitchReady)
                .await
                .is_ok();
        }
        if let Some(desk) = self.desk.clone() {
            let node = desk.core_node();
            node.set_near_service_device_id(snapshot.device_id.clone());
            #[cfg(windows)]
            if snapshot.display_lease_supported {
                let backend = kd_agent::display_lease::backend(
                    service.client.clone(),
                    service.states.clone(),
                )
                .await;
                node.set_second_screen_service_backend(Some(backend));
            }
            if !self.remote_service_session()
                && let Some(identity) = snapshot.near_identity.clone()
            {
                let receiving = node.cast_invite().is_some();
                let current_screen = node.cast_screen();
                if let Some(mut listener) = self.casting.listener.take() {
                    listener.stop().await.map_err(kd_sdk::Error::from)?;
                }
                self.casting.bind(&desk);
                self.second_screen.bind(node);
                node.set_near_service_identity(Some(identity));
                match node.cast_desktop_listener().await {
                    Ok(listener) => {
                        self.casting.listener = Some(listener);
                        if receiving {
                            let _ = node.set_cast_screen(current_screen);
                        }
                        match kd_core::near::Endpoint::new() {
                            Ok(endpoint)
                                if service
                                    .call(kd_agent::control_protocol::Command::NearReady {
                                        desktop: endpoint.key(),
                                    })
                                    .await
                                    .is_ok() =>
                            {
                                service.near = Some(std::sync::Arc::new(endpoint));
                                let mut dialer = node.near_dialer();
                                let client = service.client.clone();
                                let desk = desk.clone();
                                service.near_dials = Some(tokio::task::spawn_local(async move {
                                    while let Some(request) = dialer.next().await {
                                        let id = request.id;
                                        if client
                                            .call(kd_agent::control_protocol::Command::NearDial(
                                                request,
                                            ))
                                            .await
                                            .is_err()
                                        {
                                            desk.core_node().near_dial_failed(
                                                id,
                                                kd_core::cast::Status::Unreachable,
                                            );
                                        }
                                    }
                                }));
                            }
                            _ => {
                                let _ = node.set_cast_screen(None);
                                if let Some(mut listener) = self.casting.listener.take() {
                                    let _ = listener.stop().await;
                                }
                                node.set_near_service_identity(None);
                            }
                        }
                    }
                    Err(error) => {
                        node.set_near_service_identity(None);
                        tracing::warn!(%error, "could not start the local cast listener");
                    }
                }
            }
        }
        let near_browse = snapshot.near_browse_supported;
        self.info = Some(service.apply(snapshot)?);
        // The service already has a firewall rule; browsing here would open mDNS in the app.
        if let Some(desk) = &self.desk
            && near_browse
            && service.near.is_some()
        {
            let client = service.client.clone();
            desk.core_node()
                .set_service_lan_browser(Some(std::sync::Arc::new(move |duration| {
                    let client = client.clone();
                    Box::pin(async move {
                        client.browse_lan(duration).await.map_err(|error| {
                            kd_core::Error::Settings {
                                code: "network",
                                message: error.message,
                            }
                        })
                    })
                })));
        }
        self.service = Some(service);
        if self.kvm_service_mode {
            self.refresh_kvm_account();
        }
        self.update_near_discovery().await;
        #[cfg(any(windows, target_os = "linux"))]
        tracing::info!("local service control panel connected");
        Ok(())
    }
    fn emit_service_mode(&self, snapshot: &kd_agent::control_protocol::Snapshot) {
        if let Some(desk) = &self.desk {
            emit(NativeEvent { kind: "service_mode".into(), text: serde_json::json!({"enabled":true,"app_device_id":desk.device_id(),"app_fingerprint":desk.fingerprint(),"app_name":desk.name(),"server":snapshot.server,"server_key":snapshot.server_key}).to_string(), ..Default::default() });
        }
    }

    async fn service_lost(&mut self) {
        self.service = None;
        if let Some(desk) = &self.desk {
            if self.remote_service_session() {
                let _ = desk.core_node().set_cast_screen(None);
            }
            desk.core_node().set_service_lan_browser(None);
            desk.core_node().set_near_service_identity(None);
            desk.core_node().set_second_screen_service_backend(None);
            if !desk.core_node().near_service_managed() {
                desk.core_node().set_near_service_device_id(None);
            }
        }
        if let Some(mut listener) = self.casting.listener.take() {
            let _ = listener.stop().await;
        }
        self.abandon_switches();
        emit(NativeEvent {
            kind: "host_reset".into(),
            ..Default::default()
        });
        #[cfg(windows)]
        {
            self.service_probe.shutdown().await;
            self.publish_windows_host_status(None);
            let access = windows_desktop_access().await;
            if access != WindowsServiceAccess::NotRunning {
                if let Err(error) = self
                    .wait_for_windows_service(WindowsServiceAccess::Starting)
                    .await
                {
                    self.publish_start_error(error);
                }
                return;
            }
        }
        if self.service_expected().await {
            if let Some(info) = &mut self.info {
                info.status = "offline".into();
                info.one_time_password.clear();
                emit(NativeEvent {
                    kind: "client".into(),
                    client: Some(info.clone()),
                    ..Default::default()
                });
            }
            return;
        }
        emit(NativeEvent {
            kind: "service_mode".into(),
            text: "{\"enabled\":false}".into(),
            ..Default::default()
        });
        if cfg!(target_os = "linux")
            && !host_platform::can_host()
            && let Some(desk) = self.desk.clone()
        {
            let info = local_client_info(&desk);
            self.info = Some(info.clone());
            emit(NativeEvent {
                kind: "client".into(),
                client: Some(info),
                ..Default::default()
            });
            if let Err(error) = self.start_controller_registration(desk).await {
                self.publish_start_error(error);
            }
            return;
        }
        if let Err(error) = self.start_app_host().await {
            emit(NativeEvent {
                kind: "host_error".into(),
                text: error.to_string(),
                ..Default::default()
            });
        }
    }

    async fn update_near_discovery(&mut self) {
        let (Some(service), Some(desk)) = (&mut self.service, &self.desk) else {
            return;
        };
        if service.near.is_none() {
            return;
        }
        let cast = desk.core_node().cast_receiving();
        let kvm = self.kvm.as_ref().is_some_and(crate::kvm::Bridge::enabled);
        if service.near_discovery != Some((cast, kvm))
            && service
                .call(kd_agent::control_protocol::Command::NearDiscovery { cast, kvm })
                .await
                .is_ok()
        {
            service.near_discovery = Some((cast, kvm));
        }
    }
    async fn account_call(
        &mut self,
        mut request: crate::account::AccountRequest,
        reply: Reply<String>,
    ) {
        if request.kind == "configure" {
            if self
                .account
                .as_ref()
                .is_some_and(|(server, _)| server == &request.server)
            {
                let _ = reply.send(Ok(serde_json::json!(
                    self.account
                        .as_ref()
                        .and_then(|(_, account)| account.current_user())
                )
                .to_string()));
                return;
            }
            if self.account_pending.get() != 0 {
                let _ = reply.send(Err(BridgeError::new(
                    "busy",
                    "Wait for the account operation before changing servers",
                )));
                return;
            }
            self.account = None;
            self.account_events = None;
            self.refresh_kvm_account();
            self.claim_retry_context = None;
            emit(NativeEvent {
                kind: "account_user".into(),
                text: "null".into(),
                ..Default::default()
            });
            if request.server.is_empty() {
                let _ = reply.send(Ok("null".into()));
                return;
            }
            let account = if let Some(desk) = self.desk.clone() {
                let directory = if cfg!(windows) {
                    self.app_directory.clone()
                } else {
                    desk.data_dir()
                };
                let server = request.server.clone();
                tokio::task::spawn_blocking(move || {
                    kd_sdk::account::AccountClient::for_desk(&server, directory, &desk)
                })
                .await
                .map_err(|error| BridgeError::new("closed", error.to_string()))
                .and_then(|result| result.map_err(Into::into))
            } else {
                Err(BridgeError::new("offline", "Start the client first"))
            };
            match account {
                Ok(account) => {
                    self.account_events = Some(account.user_changes());
                    self.account = Some((request.server.clone(), account));
                    request.kind = "restore".into();
                }
                Err(error) => {
                    let _ = reply.send(Err(error));
                    return;
                }
            }
        }
        let Some((server, account)) = &self.account else {
            let _ = reply.send(Err(BridgeError::from(kd_sdk::Error::NotSignedIn)));
            return;
        };
        let account = account.clone();
        let claim = self.device_claim_target(server);
        let pending = self.account_pending.clone();
        pending.set(pending.get() + 1);
        let task = tokio::spawn(crate::account::call(account, request, claim));
        tokio::task::spawn_local(async move {
            let result = task
                .await
                .unwrap_or_else(|error| Err(BridgeError::new("closed", error.to_string())));
            pending.set(pending.get() - 1);
            let _ = reply.send(result);
        });
    }

    fn device_claim_target(&self, server: &str) -> ClaimTarget {
        if server.trim_end_matches('/') != self.app_server.trim_end_matches('/') {
            return ClaimTarget::unavailable(DeviceClaimResult::DifferentServer);
        }
        if !host_platform::can_host() {
            return ClaimTarget::unavailable(DeviceClaimResult::Unsupported);
        }
        if let Some(service) = &self.service {
            return if service.same_server(server, self.app_pin) {
                service.claim_target()
            } else {
                ClaimTarget::unavailable(DeviceClaimResult::DifferentServer)
            };
        }
        #[cfg(any(windows, test))]
        if self.waiting_for_service.is_some() {
            return ClaimTarget::unavailable(DeviceClaimResult::ServiceUnavailable);
        }
        if self.macos_controller || self.macos_handoff || self.windows_handoff {
            return ClaimTarget::unavailable(DeviceClaimResult::ServiceUnavailable);
        }
        let Some(desk) = &self.desk else {
            return ClaimTarget::unavailable(DeviceClaimResult::Unsupported);
        };
        let status = self.server_status.as_ref().map(watch::Receiver::borrow);
        ClaimTarget {
            id: desk.device_id(),
            online: self.host.is_some()
                && matches!(status.as_deref(), Some(HostServerStatus::Online)),
            publisher: if matches!(status.as_deref(), Some(HostServerStatus::Error { .. })) {
                Err(DeviceClaimResult::Failed)
            } else {
                Ok(ClaimPublisher::App(desk.clone()))
            },
        }
    }

    fn retry_device_claim(&mut self) {
        let ready = self.account.as_ref().and_then(|(server, account)| {
            let user = account.current_user()?;
            let target = self.device_claim_target(server);
            let id = target.online_id()?.to_owned();
            Some((account.clone(), target, (server.clone(), user.id, id)))
        });
        let Some((account, target, context)) = ready else {
            self.claim_retry_context = None;
            return;
        };
        if self.claim_retry_context.as_ref() == Some(&context)
            || self.account_pending.get() != 0
            || self
                .account_events
                .as_ref()
                .is_some_and(|events| events.has_changed().unwrap_or(false))
        {
            return;
        }
        let user_id = context.1.clone();
        // While another request uses the account, a later turn of the loop checks again.
        let Some(saved) = account.has_pending_device_claim(&user_id) else {
            return;
        };
        self.claim_retry_context = Some(context);
        if !saved {
            return;
        }
        let pending = self.account_pending.clone();
        pending.set(pending.get() + 1);
        tokio::task::spawn_local(async move {
            let result = target.run(&account, &user_id, true).await;
            pending.set(pending.get() - 1);
            let result = match result {
                Ok(Some(result)) => serde_json::json!(result),
                Ok(None) => return,
                Err(error) => {
                    tracing::warn!(code = error.code, "Pending device claim failed");
                    serde_json::json!("failed")
                }
            };
            emit(NativeEvent {
                kind: "account_device_claim".into(),
                text: serde_json::json!({"user_id":user_id,"result":result}).to_string(),
                ..Default::default()
            });
        });
    }
    fn close_agent_confirmations(&mut self, session: Option<&str>) {
        let ids: Vec<_> = self
            .agent_confirmations
            .iter()
            .filter(|(_, (_, id, _))| session.is_none_or(|session| session == id))
            .map(|(id, _)| id.clone())
            .collect();
        for id in ids {
            self.agent_confirmations.remove(&id);
            self.agent_confirmation_events.remove(&id);
            emit(NativeEvent {
                kind: "agent_confirmation_closed".into(),
                text: id,
                ..Default::default()
            });
        }
    }
    fn subscribe_agent(&mut self, host: &kd_sdk::HostHandle) {
        self.agent_generation += 1;
        self.close_agent_confirmations(None);
        self.agent_confirmation_events.clear();
        self.agent_paused.clear();
        self.agent_events = Some(host.agent_events());
        self.emit_agent_state();
    }
    fn emit_agent_state(&self) {
        emit(NativeEvent {
            kind: "agent_enabled".into(),
            text: self.agent_enabled.to_string(),
            ..Default::default()
        });
        emit(NativeEvent {
            kind: "agent_paused".into(),
            text: (!self.agent_paused.is_empty()).to_string(),
            ..Default::default()
        });
    }
    fn publish_agent_confirmations(&mut self, session_id: &str) {
        let Some(name) = self.host_peers.get(session_id) else {
            return;
        };
        let ids: Vec<_> = self
            .agent_confirmation_events
            .iter()
            .filter(|(_, event)| event.session_id == session_id)
            .map(|(id, _)| id.clone())
            .collect();
        for id in ids {
            let mut event = self
                .agent_confirmation_events
                .remove(&id)
                .expect("pending confirmation");
            let mut value: serde_json::Value =
                serde_json::from_str(&event.text).expect("serialized confirmation");
            value["peer_name"] = serde_json::Value::String(name.clone());
            event.text = value.to_string();
            emit(event);
        }
    }
    fn agent_event(
        &mut self,
        event: Result<kd_sdk::AgentEvent, tokio::sync::broadcast::error::RecvError>,
    ) {
        use kd_sdk::AgentEvent;
        match event {
            Ok(AgentEvent::Confirmation {
                approval_id,
                session_id,
                method,
                params,
                requested_at,
                expires_at,
            }) => {
                let id = format!("agent-{}-{approval_id}", self.agent_generation);
                self.agent_confirmations.insert(
                    id.clone(),
                    (approval_id, session_id.clone(), Instant::now()),
                );
                let event = NativeEvent {
                    kind: "agent_confirmation".into(),
                    session_id: session_id.clone(),
                    text: serde_json::json!({"id":id,"peer_name":self.host_peers.get(&session_id),"method":method,"summary":params.to_string(),"requested_at_ms":requested_at.duration_since(std::time::UNIX_EPOCH).unwrap_or_default().as_millis() as u64,"expires_at_ms":expires_at.duration_since(std::time::UNIX_EPOCH).unwrap_or_default().as_millis() as u64}).to_string(),
                    ..Default::default()
                };
                if self.host_peers.contains_key(&session_id) {
                    emit(event);
                } else {
                    // Independent subscriptions can deliver consent before the
                    // authenticated host identity. Never show an unidentified action.
                    self.agent_confirmation_events.insert(id, event);
                }
            }
            Ok(AgentEvent::ConfirmationClosed { approval_id }) => {
                let id = format!("agent-{}-{approval_id}", self.agent_generation);
                if self.agent_confirmations.remove(&id).is_some() {
                    self.agent_confirmation_events.remove(&id);
                    emit(NativeEvent {
                        kind: "agent_confirmation_closed".into(),
                        text: id,
                        ..Default::default()
                    });
                }
            }
            Ok(AgentEvent::Activity {
                session_id,
                peer_name,
                method,
                allowed,
                status,
                at,
            }) => {
                emit(NativeEvent {
                    kind: "agent_activity".into(), session_id,
                    text: serde_json::json!({"peer_name":peer_name,"method":method,"allowed":allowed,"status":format!("{status:?}"),"at_ms":at.duration_since(std::time::UNIX_EPOCH).unwrap_or_default().as_millis() as u64}).to_string(),
                    ..Default::default()
                });
            }
            Ok(AgentEvent::Started { .. }) => {}
            Ok(AgentEvent::Stopped { session_id }) => {
                self.agent_paused.remove(&session_id);
                self.close_agent_confirmations(Some(&session_id));
                self.agent_confirmation_events
                    .retain(|_, event| event.session_id != session_id);
                emit(NativeEvent {
                    kind: "agent_stopped".into(),
                    session_id,
                    ..Default::default()
                });
                self.emit_agent_state();
            }
            Ok(AgentEvent::Paused { session_id }) => {
                self.agent_paused.insert(session_id);
                self.emit_agent_state();
            }
            Ok(AgentEvent::Resumed { session_id }) => {
                self.agent_paused.remove(&session_id);
                self.emit_agent_state();
            }
            Err(error) => {
                // Lost consent/indicator events cannot leave automation unattended.
                if let Some(host) = &self.host {
                    host.disconnect_all();
                }
                self.close_agent_confirmations(None);
                self.agent_confirmation_events.clear();
                if matches!(error, tokio::sync::broadcast::error::RecvError::Closed) {
                    self.agent_events = None;
                }
                emit(NativeEvent {
                    kind: "host_error".into(),
                    text: format!("Agent events unavailable: {error}"),
                    ..Default::default()
                });
            }
        }
    }
    async fn set_agent_enabled(&mut self, enabled: bool) -> Result<(), BridgeError> {
        if cfg!(any(target_os = "android", target_os = "ios")) {
            return Err(BridgeError::unsupported("agent hosting on mobile"));
        }
        if self.agent_enabled == enabled {
            return Ok(());
        }
        let desk = self
            .desk
            .clone()
            .ok_or_else(|| BridgeError::new("offline", "Start the client first"))?;
        // HostOptions owns agent policy. Rehosting applies it to future connections
        // as well as closing the old agent sessions, without replacing viewer actors.
        if let Some(mut host) = self.host.take() {
            host.stop().await?;
        }
        self.agent_events = None;
        self.host_peers.clear();
        self.close_agent_confirmations(None);
        self.agent_confirmation_events.clear();
        self.agent_paused.clear();
        self.agent_enabled = false;
        self.emit_agent_state();
        emit(NativeEvent {
            kind: "host_reset".into(),
            ..Default::default()
        });
        let mut permissions = self.host_permissions.clone();
        permissions.retain(|p| *p != kd_sdk::Permission::Agent);
        if enabled {
            permissions.push(kd_sdk::Permission::Agent);
        }
        let host = desk
            .host(kd_sdk::HostOptions {
                agent: kd_sdk::AgentPolicy {
                    enabled,
                    ..Default::default()
                },
                one_time: true,
                approval: Approval::Mode(self.approval_mode),
                policy: kd_sdk::HostPolicy {
                    echo_chat: false,
                    permissions: permissions.clone(),
                    ..Default::default()
                },
                #[cfg(windows)]
                assistance: kd_sdk::AssistanceOptions {
                    elevation: self
                        .elevation
                        .backend(!enabled && !permissions.contains(&kd_sdk::Permission::Terminal)),
                    ..Default::default()
                },
                ..Default::default()
            })
            .await?;
        let password = host.set_one_time_password_length(self.otp_length)?;
        host.set_lan_discovery_async(self.lan_discovery).await?;
        self.agent_enabled = enabled;
        self.host_permissions = permissions;
        self.subscribe_agent(&host);
        if let Some(info) = &mut self.info {
            info.one_time_password = password;
            info.has_fixed_password = host.has_fixed_password();
            emit(NativeEvent {
                kind: "client".into(),
                client: Some(info.clone()),
                ..Default::default()
            });
        }
        emit_host_security(&host);
        self.host_collaboration = Some(crate::collaboration::HostObserver::new(
            host.collaboration(),
        ));
        self.host = Some(host);
        #[cfg(windows)]
        self.elevation.emit();
        Ok(())
    }
    fn voice(&self, request: assistance::AssistanceRequest, reply: Reply<String>) {
        use kd_agent::control_protocol::{Command as Control, VoiceAction};
        use kd_sdk::VoiceBackend;
        let Some(action) = request.voice else {
            let _ = reply.send(Err(BridgeError::new(
                "invalid_argument",
                "Missing voice action",
            )));
            return;
        };
        if request.session_id.is_empty()
            && matches!(
                action,
                VoiceAction::MicrophonePermission | VoiceAction::RequestMicrophone
            )
        {
            tokio::task::spawn_local(async move {
                #[cfg(target_os = "android")]
                let backend = crate::android::Voice;
                #[cfg(not(target_os = "android"))]
                let backend = kd_sdk::NativeVoice;
                let status = if matches!(action, VoiceAction::RequestMicrophone) {
                    backend.request_microphone().await
                } else {
                    backend.microphone_permission().await
                };
                let _ = reply.send(
                    status
                        .map(|status| serde_json::json!(status).to_string())
                        .map_err(|error| BridgeError::new("unavailable", error.to_string())),
                );
            });
            return;
        }
        let service = request
            .hosted
            .then(|| self.service.as_ref().map(|service| service.client.clone()))
            .flatten();
        let feature = if request.hosted {
            self.host
                .as_ref()
                .and_then(|host| host.features(&request.session_id))
        } else {
            self.features
                .borrow()
                .get(&request.session_id)
                .map(|features| features.handle())
        };
        tokio::task::spawn_local(async move {
            let result = if let Some(service) = service {
                service
                    .call(Control::Voice {
                        session_id: request.session_id,
                        action,
                    })
                    .await
            } else {
                kd_agent::control::voice_action(action, feature).await
            };
            let _ = reply.send(
                result
                    .map(|value| value.to_string())
                    .map_err(crate::service_host::failure),
            );
        });
    }

    async fn client_assistance(
        &mut self,
        request: assistance::AssistanceRequest,
        reply: Reply<String>,
    ) {
        if let Some(screen) = request.second_screen {
            self.second_screen_call(screen, reply).await;
            return;
        }
        if let Some(cast) = request.cast {
            self.cast_call(cast, reply).await;
            return;
        }
        if request.kind == "kvm" {
            match self.kvm_backend() {
                Ok(backend) => {
                    tokio::task::spawn_local(async move {
                        let _ = reply.send(backend.call(&request.text).await);
                    });
                }
                Err(error) => {
                    let _ = reply.send(Err(error));
                }
            }
            return;
        }
        if request.kind == "voice" {
            self.voice(request, reply);
            return;
        }
        if request.kind == "camera" {
            let Some(action) = request.camera else {
                let _ = reply.send(Err(BridgeError::new(
                    "invalid_argument",
                    "Missing camera action",
                )));
                return;
            };
            let service = request
                .hosted
                .then(|| self.service.as_ref().map(|service| service.client.clone()))
                .flatten();
            let feature = if request.hosted {
                self.host
                    .as_ref()
                    .and_then(|host| host.features(&request.session_id))
            } else {
                self.features
                    .borrow()
                    .get(&request.session_id)
                    .map(|features| features.handle())
            };
            tokio::task::spawn_local(async move {
                let result = if let Some(service) = service {
                    service
                        .call(kd_agent::control_protocol::Command::Camera {
                            session_id: request.session_id,
                            action,
                        })
                        .await
                } else {
                    kd_agent::control::camera_action(action, feature).await
                };
                let _ = reply.send(
                    result
                        .map(|value| value.to_string())
                        .map_err(crate::service_host::failure),
                );
            });
            return;
        }
        if request.kind.starts_with("control_switch_") {
            let result = self.control_switch(request).await;
            let _ = reply.send(result);
            return;
        }
        if request.kind.starts_with("host_elevation_") {
            #[cfg(windows)]
            let result = self.elevation_call(&request).await;
            #[cfg(not(windows))]
            let result = if request.kind == "host_elevation_state" {
                Ok(r#"{"phase":"unavailable"}"#.into())
            } else {
                Err(BridgeError::unsupported("Windows administrator mode"))
            };
            let _ = reply.send(result);
            return;
        }
        #[cfg(windows)]
        if self.elevation.busy()
            && matches!(
                request.kind.as_str(),
                "agent_enabled" | "set_device_name" | "set_approval_mode" | "device_id"
            )
        {
            let _ = reply.send(Err(BridgeError::new(
                "busy",
                "Administrator mode is in progress",
            )));
            return;
        }
        let operation = match request.kind.as_str() {
            #[cfg(target_os = "linux")]
            "host_platform_support" => Some(Ok(host_platform::support().to_string())),
            "close_update_sessions" => {
                Some(self.close_update_sessions().await.map(|_| "null".into()))
            }
            "host_handoff_begin" => Some(self.begin_macos_handoff().await.map(|_| "null".into())),
            "host_handoff_finish" => Some(self.finish_macos_handoff().await.map(|_| "null".into())),
            "windows_install_begin" => Some(self.begin_windows_handoff(&request.text).await),
            "windows_install_brand" if cfg!(windows) => {
                Some(Ok(kd_sdk::build_config().application_id.into()))
            }
            "windows_install_finish" => {
                Some(self.finish_windows_handoff().await.map(|_| "null".into()))
            }
            "set_device_name" => Some(self.set_device_name(&request.text).await),
            "set_approval_mode" => Some(
                self.set_approval_mode(&request.text)
                    .await
                    .map(|_| "null".into()),
            ),
            #[cfg(target_os = "linux")]
            "set_drm_capture" => Some(match (&mut self.service, request.text.parse::<bool>()) {
                (Some(service), Ok(enabled)) => service
                    .set_drm_capture(enabled)
                    .await
                    .map(|_| "null".into()),
                (None, _) => Err(BridgeError::new(
                    "offline",
                    "The Linux service panel is unavailable",
                )),
                (_, Err(_)) => Err(BridgeError::new(
                    "invalid_argument",
                    "Expected a DRM capture boolean",
                )),
            }),
            "background_status" => Some(Ok({
                #[cfg(windows)]
                let (available, enabled) = (
                    kd_agent::windows::control::service_available(),
                    kd_agent::windows::control::service_running(),
                );
                #[cfg(target_os = "linux")]
                let value = if let Some(service) = &self.service {
                    service.system_status()
                } else {
                    use kd_agent::control_client::{
                        linux_service_installed, linux_service_running,
                    };
                    let enabled = linux_service_running().await;
                    serde_json::json!({"available": linux_service_installed() || enabled, "enabled": enabled})
                };
                #[cfg(not(any(windows, target_os = "linux")))]
                let (available, enabled) = (cfg!(target_os = "macos"), self.service.is_some());
                #[cfg(not(target_os = "linux"))]
                let value = serde_json::json!({"available": available, "enabled": enabled});
                value.to_string()
            })),
            _ => None,
        };
        if let Some(result) = operation {
            let _ = reply.send(result);
            return;
        }
        if crate::host_security::handles(&request.kind) {
            if self.service.is_none()
                && self.service_expected().await
                && request.kind != "settings_state"
                && (request.kind != "settings_check" || self.controller.is_empty())
            {
                let _ = reply.send(Err(BridgeError::new(
                    "offline",
                    "Waiting for the local service",
                )));
                return;
            }
            let is_id = request.kind == "device_id";
            let result = crate::host_security::call(
                self.desk.as_ref().map(KubeDesk::core_node),
                self.host.as_ref(),
                self.service.as_ref(),
                request,
            )
            .await;
            if is_id
                && let Ok(value) = &result
                && self.service.is_none()
                && let Ok(id) = serde_json::from_str::<String>(value)
                && let Some(info) = &mut self.info
            {
                info.device_id = Some(id);
                emit(NativeEvent {
                    kind: "client".into(),
                    client: Some(info.clone()),
                    ..Default::default()
                });
            }
            let _ = reply.send(result);
            return;
        }
        if let Some(command) = crate::collaboration::host_command(&request) {
            let result = async {
                let (desktop_id, action) = command?;
                if let Some(service) = &self.service {
                    service
                        .call(kd_agent::control_protocol::Command::Collaboration {
                            desktop_id,
                            action,
                        })
                        .await?;
                } else {
                    let host = self
                        .host
                        .as_ref()
                        .ok_or_else(|| BridgeError::new("offline", "Hosting unavailable"))?;
                    host.collaboration()
                        .control(desktop_id, action)
                        .await
                        .map_err(crate::features::failure)?;
                }
                Ok("null".into())
            }
            .await;
            let _ = reply.send(result);
            return;
        }
        if let Some(service) = &mut self.service {
            use kd_agent::control::encode;
            use kd_agent::control_protocol::Command as Control;
            if request.kind == "guest_create"
                && (!service.same_server(
                    &self.app_server,
                    self.desk
                        .as_ref()
                        .and_then(|desk| desk.server_public_key().ok().flatten()),
                ) || self
                    .account
                    .as_ref()
                    .is_some_and(|(server, _)| server != &self.app_server))
            {
                let _ = reply.send(Err(BridgeError::new(
                    "unsupported",
                    "Use the service server before sharing this host",
                )));
                return;
            }
            let command = match request.kind.as_str() {
                "agent_answer" => {
                    let _ = reply.send(
                        service
                            .answer(&request.id, request.allow)
                            .await
                            .map(|_| "null".into()),
                    );
                    return;
                }
                "host_chat" => Some(Ok(Control::Chat {
                    session_id: request.session_id.clone(),
                    text: request.text.clone(),
                })),
                "host_group_chat_send" => Some(if service.group_chat_supported() {
                    Ok(Control::GroupChat {
                        text: request.text.clone(),
                    })
                } else {
                    Err(BridgeError::unsupported("group chat in the local service"))
                }),
                "agent_enabled" => Some(Ok(Control::AgentEnabled {
                    enabled: request.enabled,
                })),
                "host_virtual_display_remove" => Some(
                    request
                        .id
                        .parse()
                        .map(|display_id| Control::RemoveVirtualDisplay {
                            session_id: request.session_id.clone(),
                            display_id,
                        })
                        .map_err(|_| BridgeError::new("invalid_argument", "Invalid display ID")),
                ),
                "host_match_window_end" => Some(Ok(Control::EndMatchWindow {
                    session_id: request.session_id.clone(),
                })),
                "host_app_view_end" => Some(Ok(Control::EndAppView {
                    session_id: request.session_id.clone(),
                })),
                "host_annotation_clear" => Some(Ok(Control::AnnotationClear)),
                "host_annotation_close" => Some(Ok(Control::AnnotationClose)),
                "host_permissions" => Some(assistance::permissions(&request.permissions).map(
                    |permissions| Control::Permissions {
                        session_id: request.session_id.clone(),
                        permissions: encode(&permissions),
                    },
                )),
                "lan_discovery" => Some(Ok(Control::LanDiscovery {
                    enabled: request.enabled,
                })),
                _ => None,
            };
            if let Some(command) = command {
                let result = match command {
                    Ok(command) => service.call(command).await.map(|value| value.to_string()),
                    Err(error) => Err(error),
                };
                if result.is_ok() {
                    match request.kind.as_str() {
                        "agent_enabled" => self.agent_enabled = request.enabled,
                        "lan_discovery" => self.lan_discovery = request.enabled,
                        _ => {}
                    }
                }
                let _ = reply.send(result);
                return;
            }
        }
        if request.kind == "agent_enabled"
            && let Some(host) = &self.host
            && let Err(error) = host.require_settings_unlocked()
        {
            let _ = reply.send(Err(error.into()));
            return;
        }
        let result = match request.kind.as_str() {
            "host_group_chat_send" => (|| {
                let host = self
                    .host
                    .as_ref()
                    .ok_or_else(|| BridgeError::new("offline", "Hosting unavailable"))?;
                host.group_chat()
                    .send(0, request.text)
                    .map_err(|error| match error {
                        kd_sdk::FeatureError::Protocol(message) => {
                            BridgeError::new("invalid_argument", message)
                        }
                        error => crate::features::failure(error),
                    })?;
                Ok("null".into())
            })(),
            "host_chat" => match self.host.as_ref() {
                Some(host) => host
                    .send_chat(&request.session_id, request.text)
                    .await
                    .map(|_| "null".into())
                    .map_err(Into::into),
                None => Err(BridgeError::new("closed", "Host session no longer active")),
            },
            "agent_enabled" => self
                .set_agent_enabled(request.enabled)
                .await
                .map(|_| "null".into()),
            "agent_answer" => {
                let pending = self.agent_confirmations.remove(&request.id);
                self.agent_confirmation_events.remove(&request.id);
                let had_pending = pending.is_some();
                if pending.is_some_and(|(id, _, _)| {
                    self.host
                        .as_ref()
                        .is_some_and(|host| host.confirm_agent_action(id, request.allow))
                }) {
                    Ok("null".into())
                } else {
                    if had_pending {
                        emit(NativeEvent {
                            kind: "agent_confirmation_closed".into(),
                            text: request.id,
                            ..Default::default()
                        });
                    }
                    Err(BridgeError::new(
                        "timeout",
                        "The agent confirmation expired or was answered",
                    ))
                }
            }
            "host_virtual_display_remove" => (|| {
                let id = request
                    .id
                    .parse()
                    .map_err(|_| BridgeError::new("invalid_argument", "Invalid display ID"))?;
                let host = self
                    .host
                    .as_ref()
                    .ok_or_else(|| BridgeError::new("closed", "Host session no longer active"))?;
                if !host.remove_virtual_display(&request.session_id, id) {
                    return Err(BridgeError::new("closed", "Host session no longer active"));
                }
                Ok("null".into())
            })(),
            "host_match_window_end" => {
                if self
                    .host
                    .as_ref()
                    .is_some_and(|host| host.end_match_window(&request.session_id))
                {
                    Ok("null".into())
                } else {
                    Err(BridgeError::new("closed", "Host session no longer active"))
                }
            }
            "host_app_view_end" => {
                if self
                    .host
                    .as_ref()
                    .is_some_and(|host| host.end_app_view(&request.session_id))
                {
                    Ok("null".into())
                } else {
                    Err(BridgeError::new("closed", "Host session no longer active"))
                }
            }
            "host_annotation_clear" | "host_annotation_close" => (|| {
                let host = self
                    .host
                    .as_ref()
                    .ok_or_else(|| BridgeError::new("offline", "Hosting unavailable"))?;
                if request.kind == "host_annotation_clear" {
                    host.clear_annotations()?;
                } else {
                    host.close_annotations()?;
                }
                Ok("null".into())
            })(),
            "host_permissions" => (|| {
                let grants = assistance::permissions(&request.permissions)?;
                let host = self
                    .host
                    .as_ref()
                    .ok_or_else(|| BridgeError::new("offline", "Hosting unavailable"))?;
                host.set_session_permissions(&request.session_id, grants)?;
                Ok("null".into())
            })(),
            "lan_discovery" => {
                let result = match &self.host {
                    Some(host) => host
                        .set_lan_discovery_async(request.enabled)
                        .await
                        .map_err(Into::into),
                    None => Err(BridgeError::new("offline", "Hosting unavailable")),
                };
                if result.is_ok() {
                    self.lan_discovery = request.enabled;
                }
                result.map(|_| "null".into())
            }
            "discover_lan" | "wake" | "guest_create" => {
                let desk = self.desk.clone();
                let id = self.info.as_ref().and_then(|info| info.device_id.clone());
                let account = self.account.as_ref().map(|(_, account)| account.clone());
                let pending = self.account_pending.clone();
                let uses_account = request.kind == "guest_create";
                if uses_account {
                    pending.set(pending.get() + 1);
                }
                tokio::task::spawn_local(async move {
                    let result = assistance::client_call(desk, id, account, request).await;
                    if uses_account {
                        pending.set(pending.get() - 1);
                    }
                    let _ = reply.send(result);
                });
                return;
            }
            _ => Err(BridgeError::new(
                "invalid_argument",
                "Unknown client assistance operation",
            )),
        };
        let _ = reply.send(result);
    }
    async fn run<F>(mut self, mut commands: mpsc::Receiver<Command>, read_interfaces: F)
    where
        F: Fn() -> std::io::Result<Vec<kd_overlay::InterfaceAddress>> + Clone + Send + 'static,
    {
        let mut service_tick = tokio::time::interval(Duration::from_secs(1));
        service_tick.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
        let mut elevation_tick = tokio::time::interval(Duration::from_millis(200));
        // A slow OS query occupies one blocking task while the bridge handles commands.
        let mut network_check = JoinSet::new();
        loop {
            let has_host = self.host.is_some();
            tokio::select! {
                _ = elevation_tick.tick(), if cfg!(windows) => {
                    #[cfg(windows)]
                    self.check_elevation().await;
                },
                _ = service_tick.tick(), if self.desk.is_some() => {
                    self.update_near_discovery().await;
                    self.casting.refresh_trust(self.account.as_ref().map(|(_, account)| account.clone()));
                    if network_check.is_empty() && self.desk.as_ref().is_some_and(|desk| desk.core_node().server_address().is_some()) {
                        network_check.spawn_blocking(read_interfaces.clone());
                    }
                    let linux_panel = cfg!(target_os = "linux") && self.host_peers.is_empty();
                    if self.startup.is_empty()
                        && (cfg!(windows) || self.service.is_none() && (cfg!(target_os = "macos") || linux_panel))
                        && event_sink_ready()
                    {
                        self.update_desktop_backend().await;
                    }
                },
                Some(result) = network_check.join_next(), if !network_check.is_empty() => {
                    if let Ok(Ok(interfaces)) = result { self.apply_network_snapshot(interfaces); }
                },
                Some(result) = self.startup.join_next(), if !self.startup.is_empty() => self.finish_startup(result).await,
                result = async {
                    #[cfg(windows)]
                    {
                        if !self.service_probe.is_empty() {
                            return self.service_probe.join_next().await;
                        }
                        std::future::pending::<Option<Result<WindowsServiceProbe, JoinError>>>().await
                    }
                    #[cfg(not(windows))]
                    std::future::pending::<Option<()>>().await
                } => {
                    #[cfg(windows)]
                    if let Some(Ok(result)) = result {
                        self.finish_windows_service_probe(result).await;
                    }
                    #[cfg(not(windows))]
                    let _ = result;
                },
                update = async {
                    let Some(status) = self.server_status.as_mut() else { return std::future::pending().await; };
                    status.changed().await.ok()?;
                    Some(status.borrow_and_update().clone())
                } => match update {
                    Some(status) => self.desktop_server_status(status).await,
                    None => self.server_status = None,
                },
                update = async { match &mut self.service { Some(service) => service.next().await, None => std::future::pending().await } } => match update {
                    Some(crate::service_host::Update::State(snapshot)) => {
                        if let Some(desk) = &self.desk {
                            desk.core_node().set_near_service_device_id(snapshot.device_id.clone());
                        }
                        if self.service.as_ref().is_some_and(|service| service.near.is_some())
                            && let Some(desk) = &self.desk
                            && desk.core_node().near_desktop_identity() != snapshot.near_identity {
                            desk.core_node().set_near_service_identity(snapshot.near_identity.clone());
                        }
                        if self.service.as_ref().is_some_and(|service| service.routing_changed(&snapshot)) {
                            self.emit_service_mode(&snapshot);
                        }
                        if let Some(service) = &mut self.service { match service.apply(*snapshot) { Ok(info) => self.info = Some(info), Err(error) => { emit(NativeEvent { kind: "host_error".into(), text: error.to_string(), ..Default::default() }); self.service_lost().await; } } }
                    },
                    Some(crate::service_host::Update::Event(kd_agent::control_protocol::PanelEvent::ControlSwitch(event))) => self.switch_event(event),
                    Some(crate::service_host::Update::Event(kd_agent::control_protocol::PanelEvent::NearOffer(offer))) => {
                        if let Some(endpoint) = self.service.as_ref().and_then(|service| service.near.clone())
                            && let Some(desk) = self.desk.clone()
                        {
                            tokio::task::spawn_local(async move {
                                if let Err(error) = endpoint.adopt(desk.core_node(), *offer).await {
                                    tracing::debug!(%error, "local near session expired or was refused");
                                }
                            });
                        }
                    },
                    Some(crate::service_host::Update::Event(kd_agent::control_protocol::PanelEvent::NearDialFailed { id, cast_status })) => {
                        if let Some(desk) = &self.desk {
                            desk.core_node().near_dial_failed(id, kd_core::cast::Status::try_from(cast_status).unwrap_or(kd_core::cast::Status::Unreachable));
                        }
                    },
                    Some(crate::service_host::Update::Event(event)) => crate::service_host::ServiceHost::event(event),
                    None => self.service_lost().await,
                },
                command = commands.recv() => match command { Some(command) => self.command(command).await, None => break },
                event = async { match &mut self.host { Some(host) => host.next_event().await, None => std::future::pending().await } } => self.host_event(event),
                update = self.second_screen.next() => match update {
                    second_screen::Update::Sessions => self.second_screen.publish(),
                    second_screen::Update::Companion(incoming) => {
                        let sessions = self.sessions.clone();
                        tokio::task::spawn_local(async move {
                            let _ = cast::register_receiver(incoming.remote, sessions, "Extended display").await;
                        });
                    }
                },
                update = self.casting.next() => match update {
                    cast::Update::State => self.casting.publish_state(),
                    cast::Update::Host(event) => match *event {
                        HostEvent::ConnectionRequest(_) | HostEvent::ConnectionRequestClosed { .. } => self.host_event(Ok(*event)),
                        HostEvent::Online => {
                            if let Some(desk) = &self.desk { let _ = desk.core_node().refresh_cast_discovery(); }
                            self.casting.publish_state();
                        }
                        _ => {}
                    },
                    cast::Update::Incoming(incoming) => {
                        let sessions = self.sessions.clone();
                        tokio::task::spawn_local(async move { let _ = cast::register(*incoming, sessions).await; });
                    }
                },
                event = async { match &mut self.host_collaboration { Some(observer) => observer.next().await, None => std::future::pending().await } }, if has_host => {
                    if let Some((kind, value)) = event { crate::collaboration::host_event(kind, value); }
                    else { self.host_collaboration = None; }
                },
                user = async { match &mut self.account_events { Some(events) => { let _ = events.changed().await; events.borrow_and_update().clone() }, None => std::future::pending().await } } => {
                    self.refresh_kvm_account();
                    emit(NativeEvent { kind:"account_user".into(), text:serde_json::json!(user).to_string(), ..Default::default() });
                },
                event = async { match &mut self.agent_events { Some(events) => events.recv().await, None => std::future::pending().await } } => self.agent_event(event),
            }
            self.retry_device_claim();
            let sink_missing = !event_sink_ready();
            if sink_missing && self.service.is_some() {
                self.service = None;
            }
            if let Some(host) = &self.host {
                host.switch_responder()
                    .set_available(control_switch::DESKTOP && !sink_missing);
            }
            if self.agent_enabled && sink_missing {
                if let Some(host) = &self.host {
                    host.disconnect_all();
                }
                self.agent_events = None;
                self.close_agent_confirmations(None);
                self.agent_confirmation_events.clear();
            }
        }
    }
    fn apply_network_snapshot(&mut self, interfaces: Vec<kd_overlay::InterfaceAddress>) {
        if let Some(desk) = &self.desk
            && desk.core_node().server_address().is_some()
            && addresses_changed(&mut self.interface_addresses, interfaces)
        {
            tracing::debug!("local interface address set changed");
            desk.core_node().network_changed();
        }
    }

    async fn host_server_status(&mut self, status: HostServerStatus) {
        if let Some(info) = &mut self.info {
            let device_id = self.desk.as_ref().and_then(KubeDesk::device_id);
            let refresh_lan = matches!(status, HostServerStatus::Online)
                && device_id != info.device_id
                && self.lan_discovery;
            apply_server_status(info, status, self.desk.as_ref());
            if refresh_lan && let Some(host) = &self.host {
                #[cfg(target_os = "android")]
                let refresh_lan = self.android_host_enabled;
                if refresh_lan && let Err(error) = host.set_lan_discovery_async(true).await {
                    tracing::debug!(%error, "could not refresh LAN discovery after registration");
                }
            }
            emit(NativeEvent {
                kind: "client".into(),
                client: Some(info.clone()),
                ..Default::default()
            });
        }
    }

    async fn desktop_server_status(&mut self, status: HostServerStatus) {
        #[cfg(any(windows, test))]
        if !self.controller.is_empty() {
            if let Some(service) = &self.service {
                if matches!(status, HostServerStatus::Online) {
                    self.emit_service_mode(&service.states.borrow());
                }
            } else {
                self.publish_controller_status(status);
            }
            return;
        }
        self.host_server_status(status).await;
    }

    async fn update_desktop_backend(&mut self) {
        #[cfg(windows)]
        {
            if let Err(error) = self.update_windows_backend().await {
                tracing::debug!(%error, "waiting for the local host");
            }
        }
        #[cfg(not(windows))]
        if !self.try_service().await
            && !self.macos_handoff
            && self.macos_controller
            && !self.macos_helper_enabled().await
            && let Err(error) = self.finish_macos_handoff().await
        {
            tracing::debug!(%error, "waiting for the local host");
        }
    }

    #[cfg(windows)]
    async fn update_windows_backend(&mut self) -> Result<(), BridgeError> {
        if self.elevation.busy() || self.windows_handoff {
            return Ok(());
        }
        let access = windows_desktop_access().await;
        let attached = self.service.is_some();
        if attached
            || matches!(
                access,
                WindowsServiceAccess::Console | WindowsServiceAccess::OtherSession
            )
        {
            if !attached && self.waiting_for_service.is_none() {
                self.wait_for_windows_service(WindowsServiceAccess::Starting)
                    .await?;
            }
            if self.service_probe.is_empty() {
                let directory = self.service_directory.clone();
                self.service_probe.spawn_local(async move {
                    use kd_agent::control_protocol::WindowsPanelAccess;
                    let status = kd_agent::windows::control::host_status().await.ok();
                    let eligible = status
                        .as_ref()
                        .map_or(access == WindowsServiceAccess::Console, |status| {
                            status.panel_access == WindowsPanelAccess::Full
                        });
                    let panel = if !attached && eligible {
                        Some(kd_agent::control_client::Client::connect(&directory).await)
                    } else {
                        None
                    };
                    WindowsServiceProbe {
                        access,
                        status,
                        panel,
                    }
                });
            }
        } else {
            self.service_probe.shutdown().await;
            self.publish_windows_host_status(None);
            if access == WindowsServiceAccess::Starting {
                self.wait_for_windows_service(access).await?;
            } else if self.host.is_none() {
                self.start_app_host().await?;
            }
        }
        Ok(())
    }

    #[cfg(windows)]
    async fn finish_windows_service_probe(&mut self, probe: WindowsServiceProbe) {
        let result = match probe.panel {
            Some(Ok((client, states))) => self.attach_service(client, states).await,
            _ if self.service.is_some() => Ok(()),
            _ if probe.status.is_some() => {
                self.wait_for_windows_service(WindowsServiceAccess::ReadOnly)
                    .await
            }
            Some(Err(error)) if error.kind() == std::io::ErrorKind::PermissionDenied => {
                self.wait_for_windows_service(WindowsServiceAccess::OtherSession)
                    .await
            }
            _ => self.wait_for_windows_service(probe.access).await,
        };
        if let Err(error) = result {
            self.publish_start_error(error);
        }
        self.publish_windows_host_status(probe.status);
    }

    async fn set_device_name(&self, name: &str) -> Result<String, BridgeError> {
        use kd_agent::control_protocol::Command::DeviceName;
        if let Some(service) = &self.service {
            let name = service.call(DeviceName { name: name.into() }).await?;
            return Ok(name.to_string());
        }
        let node = self.local_host_node().await?;
        let result = node
            .set_device_name(name)
            .await
            .map_err(kd_sdk::Error::from);
        emit(NativeEvent {
            kind: "device_name".into(),
            text: node.name(),
            ..Default::default()
        });
        Ok(serde_json::json!(result?).to_string())
    }

    async fn set_approval_mode(&mut self, mode: &str) -> Result<(), BridgeError> {
        self.await_startup().await;
        let mode = parse_approval_mode(mode)?;
        if let Some(service) = &self.service {
            service
                .call(kd_agent::control_protocol::Command::ApprovalMode { mode })
                .await?;
        } else if let Some(host) = &self.host {
            host.set_approval_mode(mode)?;
        } else {
            self.local_host_node()
                .await?
                .set_approval_mode(mode)
                .map_err(kd_sdk::Error::from)?;
        }
        self.approval_mode = mode;
        emit_approval_mode(mode);
        Ok(())
    }

    async fn local_host_node(&self) -> Result<&kd_sdk::unstable_internal::Node, BridgeError> {
        if (host_platform::can_host() && !self.controller.is_empty())
            || self.service_expected().await
        {
            return Err(BridgeError::new("offline", "Waiting for the local service"));
        }
        self.desk
            .as_ref()
            .map(KubeDesk::core_node)
            .ok_or_else(|| BridgeError::new("offline", "Start the client first"))
    }
    #[allow(clippy::too_many_arguments)]
    async fn start(
        &mut self,
        directory: String,
        server: String,
        pin: Option<Vec<u8>>,
        approval_mode: ApprovalMode,
        otp_length: u32,
        permissions: Vec<String>,
        agent_enabled: bool,
        lan_discovery: bool,
        proxy: Option<kd_sdk::ProxyConfig>,
    ) -> Result<ClientInfo, BridgeError> {
        let started = Instant::now();
        let cold_start = self.desk.is_none();
        #[cfg(windows)]
        if self.elevation.busy() {
            return Err(BridgeError::new(
                "busy",
                "End administrator mode before changing host settings",
            ));
        }
        if self.windows_handoff {
            return Err(BridgeError::new(
                "busy",
                "The service installation is in progress",
            ));
        }
        if self.service.is_none()
            && let Some(desk) = &self.desk
        {
            desk.core_node()
                .require_settings_unlocked()
                .map_err(kd_sdk::Error::from)?;
        }
        if let Some(service) = &self.service
            && service.security_supported()
        {
            service
                .call(kd_agent::control_protocol::Command::CheckSettingsUnlocked)
                .await?;
        }
        if !self.sessions.borrow().is_empty()
            || !self.attempts.borrow().is_empty()
            || self.account_pending.get() != 0
        {
            return Err(BridgeError::new(
                "busy",
                "Close remote sessions before changing the server or host policy",
            ));
        }
        if agent_enabled && cfg!(any(target_os = "android", target_os = "ios")) {
            return Err(BridgeError::unsupported("agent hosting on mobile"));
        }
        let mut grants = wire_permissions(&permissions)?;
        grants.retain(|grant| *grant != kd_sdk::Permission::Agent);
        if cfg!(any(target_os = "macos", windows)) {
            grants.push(kd_sdk::Permission::Camera);
        }
        if agent_enabled {
            grants.push(kd_sdk::Permission::Agent);
        }
        if !(6..=32).contains(&otp_length) {
            return Err(BridgeError::new("invalid_argument", "Invalid OTP length"));
        }
        self.local_root = if cfg!(any(target_os = "android", target_os = "ios")) {
            let root = std::path::PathBuf::from(&directory).join("files");
            tokio::fs::create_dir_all(&root)
                .await
                .map_err(kd_sdk::Error::from)?;
            root
        } else {
            std::env::var_os(if cfg!(windows) { "USERPROFILE" } else { "HOME" })
                .map(std::path::PathBuf::from)
                .unwrap_or_else(|| std::path::PathBuf::from(&directory))
        };
        let pin = pin
            .map(|bytes| {
                bytes.try_into().map_err(|_| {
                    BridgeError::new("server_key_mismatch", "Invalid server key length")
                })
            })
            .transpose()?;
        if !server.is_empty() && pin.is_none() {
            return Err(BridgeError::new(
                "server_key_mismatch",
                "Verify and trust the server before starting the client",
            ));
        }
        let settings_authorization = self
            .desk
            .as_ref()
            .map(KubeDesk::settings_authorization)
            .transpose()?
            .flatten();
        let previous_proxy = self.desk.as_ref().and_then(KubeDesk::proxy);
        let applying_proxy = proxy.is_some() || previous_proxy.is_some();
        let proxy_changed = proxy.as_ref() != previous_proxy;
        let account_server_changed = self.app_server != server || self.app_pin != pin;
        self.cancel_startup().await;
        self.controller.shutdown().await;
        self.second_screen.reset().await;
        self.casting.reset().await;
        if let Some(mut host) = self.host.take() {
            host.stop().await?;
        }
        self.server_status = None;
        self.interface_addresses = None;
        self.agent_events = None;
        self.agent_enabled = false;
        self.close_agent_confirmations(None);
        self.agent_confirmation_events.clear();
        self.agent_paused.clear();
        self.host_peers.clear();
        emit(NativeEvent {
            kind: "host_reset".into(),
            ..Default::default()
        });
        self.emit_agent_state();
        self.service = None;
        #[cfg(windows)]
        self.publish_windows_host_status(None);
        self.set_desk(None);
        self.app_directory = std::path::PathBuf::from(&directory);
        self.service_directory = std::path::Path::new(&directory)
            .parent()
            .unwrap_or(std::path::Path::new(&directory))
            .to_path_buf();
        self.app_server = server.clone();
        self.app_pin = pin;
        self.app_proxy = proxy;
        self.macos_controller = self.macos_helper_enabled().await;
        self.macos_handoff = false;
        self.approval_mode = approval_mode;
        self.otp_length = otp_length as usize;
        self.host_permissions = grants;
        self.agent_enabled = agent_enabled;
        self.lan_discovery = lan_discovery;
        logging::set_directory(&directory);
        let linux_service = if cfg!(target_os = "linux") {
            Self::connect_service(&self.service_directory).await
        } else {
            None
        };
        #[cfg(target_os = "linux")]
        tracing::info!(support = %host_platform::support(), "desktop host platform");
        #[cfg(windows)]
        let windows_access = windows_desktop_access().await;
        #[cfg(windows)]
        let windows_controller = windows_access != WindowsServiceAccess::NotRunning;
        #[cfg(not(windows))]
        let windows_controller = false;
        self.kvm_service_mode = windows_controller;
        let desk = self
            .app_desk(self.macos_controller || windows_controller)
            .await?;
        if windows_controller {
            desk.core_node().mark_near_service_managed();
        }
        if let Some(authorization) = settings_authorization {
            desk.resume_settings_authorization(authorization)?;
        }
        if proxy_changed || account_server_changed {
            self.account = None;
            self.account_events = None;
            self.claim_retry_context = None;
        }
        #[cfg(target_os = "android")]
        crate::android::set_listen_port(if desk.proxy().is_some() {
            0
        } else {
            desk.local_addr()?.port()
        });
        let has_server = desk.core_node().server_address().is_some();
        let service_expected =
            windows_controller || self.macos_controller || linux_service.is_some();
        let can_host = linux_service.is_some() || host_platform::can_host();
        let mut info = local_client_info(&desk);
        if service_expected {
            info.device_id = None;
        }
        if !can_host {
            info.has_fixed_password = false;
        }
        if has_server {
            info.status = "connecting".into();
        }
        // Retain the local node when registration fails so direct viewing and
        // a later settings retry remain available.
        self.set_desk(Some(desk.clone()));
        self.casting.bind(&desk);
        self.second_screen.bind(desk.core_node());
        self.casting.publish_state();
        self.info = Some(info.clone());
        tracing::info!(
            stage = "client_local",
            version = env!("CARGO_PKG_VERSION"),
            elapsed_ms = started.elapsed().as_millis() as u64,
            "local client initialized"
        );
        if has_server {
            emit(NativeEvent {
                kind: "connecting".into(),
                ..Default::default()
            });
        }
        if !can_host {
            emit(NativeEvent {
                kind: "device_name".into(),
                text: desk.name(),
                ..Default::default()
            });
            self.start_controller_registration(desk).await?;
            return Ok(info);
        }
        #[cfg(windows)]
        {
            self.waiting_for_service = None;
            if windows_controller {
                self.wait_for_windows_service(WindowsServiceAccess::Starting)
                    .await?;
                return Ok(self.info.clone().expect("controller initialized"));
            }
        }
        if cold_start && (has_server || service_expected) {
            self.approval_mode = desk.core_node().approval_mode(self.approval_mode);
            emit_approval_mode(self.approval_mode);
            emit(NativeEvent {
                kind: "host_security".into(),
                text: crate::host_security::state_json(
                    &desk.core_node().stored_host_security(),
                    desk.core_node().settings_lock_state(),
                ),
                ..Default::default()
            });
            emit(NativeEvent {
                kind: "device_name".into(),
                text: desk.name(),
                ..Default::default()
            });
            if service_expected {
                desk.core_node()
                    .set_controller_only(true)
                    .await
                    .map_err(kd_sdk::Error::from)?;
            }
            let directory = self.service_directory.clone();
            let options = self.app_host_options();
            let otp_length = self.otp_length;
            self.startup.spawn_local(async move {
                if let Some(connection) = linux_service {
                    StartupHost::Service(connection)
                } else if cfg!(target_os = "macos")
                    && let Some(connection) = Self::connect_service(&directory).await
                {
                    StartupHost::Service(connection)
                } else if service_expected {
                    StartupHost::WaitingForService
                } else {
                    StartupHost::App(
                        desk.start_host_retrying(options, None, otp_length)
                            .await
                            .map(Box::new),
                    )
                }
            });
            return Ok(info);
        }
        let attached = if let Some((client, states)) = linux_service {
            self.attach_service(client, states).await?;
            true
        } else {
            cfg!(target_os = "macos") && self.try_service().await
        };
        if attached {
            return self
                .info
                .clone()
                .ok_or_else(|| BridgeError::new("offline", "Service identity unavailable"));
        }
        if self.macos_controller {
            desk.core_node()
                .set_controller_only(true)
                .await
                .map_err(kd_sdk::Error::from)?;
            let mut info = info;
            info.device_id = None;
            info.fingerprint.clear();
            self.info = Some(info.clone());
            return Ok(info);
        }
        match self.start_app_host().await {
            Ok(info) => Ok(info),
            Err(error) => {
                let info = self.publish_start_error(error.clone());
                if applying_proxy {
                    // Keep the selected route even while registration cannot complete.
                    Ok(info)
                } else {
                    Err(error)
                }
            }
        }
    }

    async fn cancel_startup(&mut self) {
        #[cfg(windows)]
        self.service_probe.shutdown().await;
        self.startup.abort_all();
        while let Some(result) = self.startup.join_next().await {
            if let Ok(StartupHost::App(Ok(mut host))) = result {
                let _ = host.0.stop().await;
            }
        }
    }

    async fn await_startup(&mut self) {
        if let Some(result) = self.startup.join_next().await {
            self.finish_startup(result).await;
        }
    }

    async fn finish_startup(&mut self, result: Result<StartupHost, JoinError>) {
        let result = match result {
            Ok(StartupHost::Service((client, states))) => self.attach_service(client, states).await,
            Ok(StartupHost::WaitingForService) => {
                if let Some(info) = &mut self.info {
                    info.device_id = None;
                    info.fingerprint.clear();
                    info.status = "offline".into();
                    info.one_time_password.clear();
                    emit(NativeEvent {
                        kind: "client".into(),
                        client: Some(info.clone()),
                        ..Default::default()
                    });
                }
                Ok(())
            }
            Ok(StartupHost::App(Ok(host))) => self.finish_app_host(*host).await.map(|_| ()),
            Ok(StartupHost::App(Err(error))) => Err(error.into()),
            Err(error) => Err(BridgeError::new("network", error.to_string())),
        };
        if let Err(error) = result {
            self.publish_start_error(error);
        }
    }

    fn publish_start_error(&mut self, error: BridgeError) -> ClientInfo {
        let info = self.info.as_mut().expect("local client initialized");
        info.status = "error".into();
        info.start_error = Some(error);
        info.retry_at_ms = None;
        info.retry_reason = None;
        emit(NativeEvent {
            kind: "client".into(),
            client: Some(info.clone()),
            ..Default::default()
        });
        info.clone()
    }

    async fn start_app_host(&mut self) -> Result<ClientInfo, BridgeError> {
        if self.casting.listener.is_some() {
            self.casting.reset().await;
        }
        self.controller.shutdown().await;
        #[cfg(any(windows, test))]
        {
            self.waiting_for_service = None;
        }
        if cfg!(windows)
            && self
                .desk
                .as_ref()
                .is_some_and(|desk| desk.data_dir() != self.app_directory)
        {
            self.set_desk(Some(self.app_desk(false).await?));
        }
        emit(NativeEvent {
            kind: "service_mode".into(),
            text: "{\"enabled\":false}".into(),
            ..Default::default()
        });
        let desk = self
            .desk
            .clone()
            .ok_or_else(|| BridgeError::new("offline", "Start the client first"))?;
        desk.core_node()
            .set_controller_only(false)
            .await
            .map_err(kd_sdk::Error::from)?;
        emit(NativeEvent {
            kind: "device_name".into(),
            text: desk.name(),
            ..Default::default()
        });
        self.approval_mode = desk.core_node().approval_mode(self.approval_mode);
        emit_approval_mode(self.approval_mode);
        // When a service is lost, clear its identity even if app registration fails.
        let mut info = local_client_info(&desk);
        if desk.core_node().server_address().is_some() {
            info.status = "connecting".into();
        }
        self.info = Some(info);
        emit(NativeEvent {
            kind: "client".into(),
            client: self.info.clone(),
            ..Default::default()
        });
        let options = self.app_host_options();
        let host = desk
            .start_host_retrying(options, None, self.otp_length)
            .await?;
        self.finish_app_host(host).await
    }

    fn app_host_options(&mut self) -> kd_sdk::HostOptions {
        let agent_enabled = self.agent_enabled;
        kd_sdk::HostOptions {
            agent: kd_sdk::AgentPolicy {
                enabled: agent_enabled,
                ..Default::default()
            },
            one_time: !cfg!(any(target_os = "android", target_os = "ios")),
            policy: kd_sdk::HostPolicy {
                echo_chat: false,
                permissions: if cfg!(any(target_os = "android", target_os = "ios")) {
                    Vec::new()
                } else {
                    self.host_permissions.clone()
                },
                ..Default::default()
            },
            approval: if cfg!(any(target_os = "android", target_os = "ios")) {
                Approval::Deny
            } else {
                Approval::Mode(self.approval_mode)
            },
            #[cfg(windows)]
            assistance: kd_sdk::AssistanceOptions {
                elevation: self.elevation.backend(
                    !agent_enabled
                        && !self
                            .host_permissions
                            .contains(&kd_sdk::Permission::Terminal),
                ),
                ..Default::default()
            },
            ..Default::default()
        }
    }

    async fn finish_app_host(
        &mut self,
        (host, password): AppHost,
    ) -> Result<ClientInfo, BridgeError> {
        let started = Instant::now();
        let desk = self.desk.as_ref().expect("local client initialized");
        let mut info = local_client_info(desk);
        info.one_time_password = password.unwrap_or_default();
        info.has_fixed_password = host.has_fixed_password();
        let mut status = host.server_status();
        apply_server_status(&mut info, status.borrow_and_update().clone(), Some(desk));
        self.info = Some(info.clone());
        let lan_started = Instant::now();
        host.set_lan_discovery_async(self.lan_discovery).await?;
        tracing::info!(
            stage = "host_ready",
            lan_advertisement_ms = lan_started.elapsed().as_millis() as u64,
            elapsed_ms = started.elapsed().as_millis() as u64,
            status = %info.status,
            "client host ready"
        );
        #[cfg(target_os = "android")]
        {
            self.android_permissions = self
                .host_permissions
                .iter()
                .copied()
                .filter(|permission| {
                    matches!(
                        permission,
                        kd_sdk::Permission::View
                            | kd_sdk::Permission::Input
                            | kd_sdk::Permission::Chat
                    )
                })
                .collect();
        }
        if control_switch::DESKTOP {
            host.switch_responder().set_available(event_sink_ready());
        }
        self.subscribe_agent(&host);
        emit_host_security(&host);
        self.host_collaboration = Some(crate::collaboration::HostObserver::new(
            host.collaboration(),
        ));
        self.host = Some(host);
        self.server_status = Some(status);
        #[cfg(windows)]
        self.elevation.emit();
        #[cfg(target_os = "android")]
        {
            self.android_host_enabled = false;
        }
        emit(NativeEvent {
            kind: "client".into(),
            client: Some(info.clone()),
            ..Default::default()
        });
        Ok(info)
    }
    #[cfg(target_os = "android")]
    async fn android_host(&mut self, enabled: bool) -> Result<ClientInfo, BridgeError> {
        use kd_sdk::unstable_internal::{
            internal::{kd_capture, kd_input},
            native_resources,
        };
        self.await_startup().await;
        if enabled
            && (!kd_capture::android::is_authorized()
                || kd_input::permission_status() != kd_input::PermissionStatus::Granted)
        {
            return Err(BridgeError::new(
                "permission_denied",
                "Screen sharing and accessibility consent are required",
            ));
        }
        if enabled == self.android_host_enabled {
            return self
                .info
                .clone()
                .ok_or_else(|| BridgeError::new("offline", "Start the client first"));
        }
        let desk = self
            .desk
            .clone()
            .ok_or_else(|| BridgeError::new("offline", "Start the client first"))?;
        if let Some(mut host) = self.host.take() {
            host.stop().await?;
        }
        let options = kd_sdk::HostOptions {
            one_time: enabled,
            approval: if !enabled {
                Approval::Deny
            } else {
                Approval::Mode(self.approval_mode)
            },
            policy: kd_sdk::HostPolicy {
                echo_chat: false,
                permissions: if enabled {
                    self.android_permissions.clone()
                } else {
                    Vec::new()
                },
                ..Default::default()
            },
            ..Default::default()
        };
        let resources = enabled
            .then(|| -> kd_sdk::unstable_internal::ResourceFactory { Rc::new(native_resources) });
        let (host, password) = desk
            .start_host_retrying(options, resources, self.otp_length)
            .await?;
        let mut info = self
            .info
            .clone()
            .ok_or_else(|| BridgeError::new("offline", "Client identity unavailable"))?;
        info.one_time_password = password.unwrap_or_default();
        let mut status = host.server_status();
        apply_server_status(&mut info, status.borrow_and_update().clone(), Some(&desk));
        host.set_lan_discovery_async(self.lan_discovery && enabled)
            .await?;
        self.subscribe_agent(&host);
        emit_host_security(&host);
        self.host_collaboration = Some(crate::collaboration::HostObserver::new(
            host.collaboration(),
        ));
        self.host = Some(host);
        self.server_status = Some(status);
        self.android_host_enabled = enabled;
        self.info = Some(info.clone());
        emit(NativeEvent {
            kind: "client".into(),
            client: Some(info.clone()),
            ..Default::default()
        });
        Ok(info)
    }
    #[cfg(not(target_os = "android"))]
    async fn android_host(&mut self, _: bool) -> Result<ClientInfo, BridgeError> {
        Err(BridgeError::new(
            "unsupported",
            "Screen sharing is available on Android",
        ))
    }
    fn spawn_connect(
        &self,
        operation: String,
        target: Target,
        mut options: kd_sdk::ConnectOptions,
        reply: Reply<SessionInfo>,
    ) {
        let Some(desk) = self.desk.clone() else {
            let _ = reply.send(Err(BridgeError::new(
                "offline",
                "The client has not started",
            )));
            return;
        };
        if self.attempts.borrow().contains_key(&operation) {
            let _ = reply.send(Err(BridgeError::new(
                "busy",
                "Duplicate connection operation",
            )));
            return;
        }
        options.account_display_name = self
            .account
            .as_ref()
            .and_then(|(_, account)| account.current_user())
            .map(|user| user.display_name);
        let sessions = self.sessions.clone();
        let attempts = self.attempts.clone();
        let key = operation.clone();
        let features = self.features.clone();
        let local_root = self.local_root.clone();
        let task = tokio::task::spawn_local(async move {
            let result = tokio::time::timeout(
                Duration::from_secs(30),
                open_session(
                    desk,
                    target,
                    options,
                    sessions.clone(),
                    features,
                    local_root,
                ),
            )
            .await
            .unwrap_or_else(|_| Err(BridgeError::new("timeout", "Connection timed out")));
            if let Err(Ok(info)) = reply.send(result) {
                let (reply, _) = oneshot::channel();
                close_viewer(&sessions, &info.session_id, reply);
            }
            attempts.borrow_mut().remove(&operation);
        });
        self.attempts.borrow_mut().insert(key, task.abort_handle());
    }
    async fn command(&mut self, command: Command) {
        match command {
            Command::AndroidHost(enabled, reply) => {
                let _ = reply.send(self.android_host(enabled).await);
            }
            Command::Start {
                directory,
                server,
                pin,
                approval_mode,
                otp_length,
                permissions,
                agent_enabled,
                lan_discovery,
                proxy,
                reply,
            } => {
                let config = match crate::api::parse_proxy(proxy.clone()) {
                    Ok(config) => config,
                    Err(error) => {
                        let _ = reply.send(Err(error));
                        return;
                    }
                };
                let result = self
                    .start(
                        directory,
                        server,
                        pin,
                        approval_mode,
                        otp_length,
                        permissions,
                        agent_enabled,
                        lan_discovery,
                        config,
                    )
                    .await;
                #[cfg(windows)]
                if result.is_ok() {
                    self.elevation.proxy_url = proxy;
                }
                let _ = reply.send(result);
            }
            Command::Connect {
                operation,
                peer,
                password,
                remember_password,
                path,
                view_only,
                accept,
                connect_code,
                cursor_follow,
                preferred_video_codec,
                defer_display_selection,
                tunnel_only,
                reply,
            } => {
                let options = connect_options(
                    &operation,
                    None,
                    &path,
                    view_only,
                    accept,
                    connect_code,
                    cursor_follow,
                    preferred_video_codec,
                );
                match options {
                    Ok(mut options) => {
                        options.defer_display_selection = defer_display_selection;
                        if tunnel_only {
                            options.permissions = vec![kd_sdk::Permission::Tunnel];
                            options.switch_control = false;
                        }
                        self.spawn_connect(
                            operation,
                            Target::Peer {
                                id: peer,
                                password,
                                remember_password,
                            },
                            options,
                            reply,
                        );
                    }
                    Err(error) => {
                        let _ = reply.send(Err(error));
                    }
                }
            }
            Command::HasSavedPassword(peer, reply) => {
                let result = match self.desk.clone() {
                    Some(desk) => {
                        tokio::task::spawn_blocking(move || desk.has_saved_password(&peer))
                            .await
                            .unwrap_or_else(|error| Err(std::io::Error::other(error).into()))
                    }
                    None => Ok(false),
                };
                let _ = reply.send(result.map_err(Into::into));
            }
            Command::ForgetPassword(peer, reply) => {
                let result = match self.desk.clone() {
                    Some(desk) => tokio::task::spawn_blocking(move || desk.forget_password(&peer))
                        .await
                        .unwrap_or_else(|error| Err(std::io::Error::other(error).into())),
                    None => Ok(()),
                };
                let _ = reply.send(result.map_err(Into::into));
            }
            Command::ConnectAssistance(operation, request, reply) => {
                let target = match request.kind.as_str() {
                    "connect_lan" => request
                        .device
                        .map(|device| Target::Lan(device.into()))
                        .ok_or_else(|| BridgeError::new("invalid_argument", "Missing LAN device")),
                    "connect_guest" => Ok(Target::Guest(request.url)),
                    _ => Err(BridgeError::new(
                        "invalid_argument",
                        "Unknown assistance connection",
                    )),
                };
                match target {
                    Ok(target) => self.spawn_connect(
                        operation.clone(),
                        target,
                        connect_options(
                            &operation,
                            request.password,
                            "auto",
                            request.view_only,
                            request.accept_new_peer_key,
                            String::new(),
                            request.cursor_follow,
                            None,
                        )
                        .expect("static connection path"),
                        reply,
                    ),
                    Err(error) => {
                        let _ = reply.send(Err(error));
                    }
                }
            }
            Command::Cancel(operation, reply) => {
                if let Some(task) = self.attempts.borrow_mut().remove(&operation) {
                    task.abort();
                }
                let _ = reply.send(Ok(()));
            }
            Command::Session(id, command, reply) if command.kind == "close" => {
                close_viewer(&self.sessions, &id, reply);
            }
            Command::Session(id, command, reply) => {
                let sender = self
                    .sessions
                    .borrow()
                    .get(&id)
                    .map(|actor| (actor.commands.clone(), actor.match_gate.clone()));
                match sender {
                    Some((sender, gate)) => {
                        if gate.blocked.get() && match_sensitive_command(&command.kind) {
                            let _ = reply.send(Ok(()));
                        } else if let Err(error) = sender.try_send((command, reply, gate.current()))
                        {
                            let (_, reply, _) = error.into_inner();
                            let _ = reply.send(Err(BridgeError::new(
                                "rate_limited",
                                "The session input queue is full or closed",
                            )));
                        }
                    }
                    None => {
                        let _ = reply.send(Err(BridgeError::new(
                            "closed",
                            "The remote session has closed",
                        )));
                    }
                }
            }
            Command::Approve(id, allow, permissions, reply) => {
                if let Some(listener) = &self.casting.listener
                    && listener.approval_permissions(id).is_some()
                {
                    let granted = permissions.contains(&"view".to_owned());
                    let _ = reply.send(if listener.approve(id, allow && granted) {
                        Ok(())
                    } else {
                        Err(cast::error(kd_core::cast::Status::CodeExpired))
                    });
                    return;
                }
                if let Some(service) = &mut self.service {
                    let _ = reply.send(service.approve(id, allow, permissions).await);
                    return;
                }
                let result = self
                    .host
                    .as_ref()
                    .filter(|host| {
                        wire_permissions(&permissions).ok().is_some_and(|grants| {
                            host.approve_permissions(id, allow.then_some(grants))
                        })
                    })
                    .map(|_| ())
                    .ok_or_else(|| BridgeError::new("timeout", "The approval request expired"));
                let _ = reply.send(result);
            }
            Command::ReconnectServer(reply) => {
                // Viewer sessions run in this process even when the service hosts.
                if let Some(desk) = &self.desk {
                    desk.core_node().reconnect_server();
                }
                if let Some(service) = &self.service {
                    let client = service.client.clone();
                    tokio::task::spawn_local(async move {
                        let result = client
                            .call(kd_agent::control_protocol::Command::ReconnectServer)
                            .await;
                        let result = match result {
                            Ok(_) => Ok(()),
                            Err(error) if error.code == "unsupported" => Ok(()),
                            Err(error) => Err(BridgeError::new(&error.code, &error.message)),
                        };
                        let _ = reply.send(result);
                    });
                    return;
                }
                let _ = reply.send(Ok(()));
            }
            Command::Account(request, reply) => self.account_call(request, reply).await,
            Command::Assistance(request, reply) => self.client_assistance(request, reply).await,
            Command::Feature(id, payload, reply) => {
                if let Some(request) = display_controls::request(&payload) {
                    let commands =
                        self.sessions.borrow().get(&id).map(|actor| {
                            (actor.display_commands.clone(), actor.match_gate.clone())
                        });
                    match (commands, request) {
                        (_, Err(error)) => {
                            let _ = reply.send(Err(error));
                        }
                        (None, _) => {
                            let _ = reply
                                .send(Err(BridgeError::new("closed", "The session has closed")));
                        }
                        (Some((commands, gate)), Ok(request)) => {
                            use display_controls::Request;
                            let generation = request.matching().map(|(generation, _)| generation);
                            if generation.is_some_and(|generation| generation <= gate.current()) {
                                let _ = reply.send(Err(BridgeError::new(
                                    "invalid_argument",
                                    "Window match generation must increase",
                                )));
                                return;
                            }
                            if gate.blocked.get()
                                && matches!(
                                    request,
                                    Request::SubscribeDisplays { .. }
                                        | Request::ProbeAppViewDrag { .. }
                                        | Request::SendAppViewPointer { .. }
                                )
                            {
                                let _ = reply.send(Ok(
                                    if matches!(request, Request::ProbeAppViewDrag { .. }) {
                                        r#"{"native_drag":false}"#.into()
                                    } else {
                                        "null".into()
                                    },
                                ));
                                return;
                            }
                            if let Err(error) = commands.try_send((request, reply)) {
                                let (_, reply) = error.into_inner();
                                let _ = reply.send(Err(BridgeError::new(
                                    "rate_limited",
                                    "The display request queue is full or closed",
                                )));
                            } else if let Some(generation) = generation {
                                gate.begin(generation);
                            }
                        }
                    }
                    return;
                }
                let feature = self.features.borrow().get(&id).cloned();
                tokio::task::spawn_local(async move {
                    let result = match feature {
                        Some(feature) => feature.call(&payload).await,
                        None => Err(BridgeError::new("closed", "The session has closed")),
                    };
                    let _ = reply.send(result);
                });
            }
            Command::WorkspaceScreenshot(id, clipboard, reply) => {
                let feature = self.features.borrow().get(&id).cloned();
                tokio::task::spawn_local(async move {
                    let result = match feature {
                        Some(feature) => feature.screenshot(clipboard).await,
                        None => Err(BridgeError::new("closed", "The session has closed")),
                    };
                    let _ = reply.send(result);
                });
            }
            Command::ClipboardSend(id, content, reply) => {
                let feature = self.features.borrow().get(&id).cloned();
                tokio::task::spawn_local(async move {
                    let result = match feature {
                        Some(feature) => feature.send_clipboard(content).await,
                        None => Err(BridgeError::new("closed", "The session has closed")),
                    };
                    let _ = reply.send(result);
                });
            }
            Command::Refresh(reply) => {
                self.await_startup().await;
                if let Some(service) = &self.service {
                    let result = service
                        .call(kd_agent::control_protocol::Command::RefreshPassword)
                        .await
                        .and_then(|value| {
                            value.as_str().map(str::to_owned).ok_or_else(|| {
                                BridgeError::new("network", "Invalid service password response")
                            })
                        });
                    let _ = reply.send(result);
                    return;
                }
                let result = self
                    .host
                    .as_ref()
                    .ok_or_else(|| BridgeError::new("offline", "Hosting unavailable"))
                    .and_then(|host| host.refresh_one_time_password().map_err(Into::into));
                let _ = reply.send(result);
            }
            Command::DisconnectHost(id, reply) => {
                if let Some(service) = &self.service {
                    let _ = reply.send(
                        service
                            .call(kd_agent::control_protocol::Command::Disconnect {
                                session_id: id,
                            })
                            .await
                            .map(|_| ()),
                    );
                    return;
                }
                let result = self
                    .host
                    .as_ref()
                    .filter(|host| host.disconnect_session(&id))
                    .map(|_| ())
                    .ok_or_else(|| BridgeError::new("closed", "Host session no longer active"));
                let _ = reply.send(result);
            }
            Command::Password(password, reply) => {
                self.await_startup().await;
                if let Some(host) = &self.host
                    && let Err(error) = host.require_settings_unlocked()
                {
                    let _ = reply.send(Err(error.into()));
                    return;
                }
                if let Some(service) = &self.service {
                    let _ = reply.send(
                        service
                            .call(kd_agent::control_protocol::Command::SetPassword { password })
                            .await
                            .map(|_| ()),
                    );
                    return;
                }
                let result = match (&self.host, self.desk.clone()) {
                    (Some(_), Some(desk)) => {
                        tokio::task::spawn_blocking(move || desk.set_password(password))
                            .await
                            .unwrap_or_else(|error| Err(std::io::Error::other(error).into()))
                            .map_err(Into::into)
                    }
                    _ => Err(BridgeError::new("offline", "Hosting is unavailable")),
                };
                if result.is_ok()
                    && let Some(info) = &mut self.info
                {
                    info.has_fixed_password = self
                        .host
                        .as_ref()
                        .is_some_and(|host| host.has_fixed_password());
                    emit(NativeEvent {
                        kind: "client".into(),
                        client: Some(info.clone()),
                        ..Default::default()
                    });
                }
                let _ = reply.send(result);
            }
            Command::Stop(reply) => {
                self.second_screen.reset().await;
                self.casting.reset().await;
                self.kvm.take();
                self.abandon_switches();
                let mut viewer_closes = self.close_viewers();
                self.cancel_startup().await;
                self.controller.shutdown().await;
                self.server_status = None;
                self.interface_addresses = None;
                #[cfg(windows)]
                let elevation = self.end_elevation(false).await;
                self.service = None;
                #[cfg(windows)]
                self.publish_windows_host_status(None);
                let result = if let Some(mut host) = self.host.take() {
                    host.stop().await.map_err(Into::into)
                } else {
                    Ok(())
                };
                while viewer_closes.join_next().await.is_some() {}
                self.agent_events = None;
                self.close_agent_confirmations(None);
                self.agent_confirmation_events.clear();
                self.account = None;
                self.account_events = None;
                self.claim_retry_context = None;
                self.set_desk(None);
                self.info = None;
                #[cfg(windows)]
                let result = elevation.and(result);
                let _ = reply.send(result);
            }
        }
    }
    fn close_viewers(&self) -> JoinSet<()> {
        for (_, task) in self.attempts.borrow_mut().drain() {
            task.abort();
        }
        // Close every viewer, including those without a tab.
        let mut viewer_closes = JoinSet::new();
        for actor in self.sessions.borrow().values() {
            let (reply, received) = oneshot::channel();
            if actor.closes.send(reply).is_ok() {
                viewer_closes.spawn_local(async move {
                    let _ = received.await;
                });
            }
        }
        viewer_closes
    }

    async fn close_update_sessions(&mut self) -> Result<(), BridgeError> {
        self.second_screen.reset().await;
        self.casting.reset().await;
        self.abandon_switches();
        let mut viewer_closes = self.close_viewers();
        if let Some(host) = &self.host {
            host.disconnect_all();
        }
        #[cfg(windows)]
        self.end_elevation(false).await?;
        while viewer_closes.join_next().await.is_some() {}
        Ok(())
    }

    fn host_event(&mut self, event: Result<HostEvent, kd_sdk::Error>) {
        match event {
            Ok(HostEvent::ControlSwitch(event)) => self.switch_event(event),
            Ok(HostEvent::OneTimePassword(password)) => {
                if let Some(info) = &mut self.info {
                    info.one_time_password = password;
                    emit(NativeEvent {
                        kind: "client".into(),
                        client: Some(info.clone()),
                        ..Default::default()
                    });
                }
            }
            Ok(HostEvent::ConnectionRequest(request)) => emit(NativeEvent {
                kind: if request.cast.is_some() { "cast_offer" } else { "incoming" }.into(),
                text: request.cast.as_ref().map_or_else(String::new, |offer| serde_json::json!({
                    "source_name": offer.request.source_name, "with_audio": offer.request.with_audio,
                    "allow_control": offer.request.allow_control, "replaces_current": offer.replaces_current,
                }).to_string()),
                incoming: Some(IncomingInfo {
                    request_id: request.request_id,
                    controller_id: request.peer.id,
                    controller_name: request.peer.name,
                    fingerprint: request.peer.fingerprint,
                    sas: request.peer.sas,
                    first_contact: request.first_contact,
                    permissions: permission_names(&request.requested_permissions),
                    online_participants: request.online_participants.into_iter().map(|participant| {
                        crate::api::IncomingParticipantInfo { display_name: participant.display_name, platform: participant.platform }
                    }).collect(),
                    expires_at_ms: request
                        .expires_at
                        .duration_since(std::time::UNIX_EPOCH)
                        .unwrap_or_default()
                        .as_millis() as i64,
                }),
                ..Default::default()
            }),
            Ok(HostEvent::ConnectionRequestClosed { request_id }) => emit_incoming_closed(request_id),
            Ok(HostEvent::SessionStarted {
                session_id,
                peer,
                permissions,
                path, bytes_sent, bytes_received, controller_platform, approval,
            }) => {
                self.host_peers.insert(
                    session_id.clone(),
                    if peer.name.is_empty() {
                        peer.id.clone()
                    } else {
                        peer.name.clone()
                    },
                );
                let annotation = self.host.as_ref().and_then(|host| host.annotation_status(&session_id));
                emit(NativeEvent {
                    kind: "host_started".into(),
                    session_id: session_id.clone(),
                    peer_id: peer.id,
                    permissions: permission_names(&permissions),
                    text: serde_json::json!({"peer_name":peer.name,"session_permissions":assistance::permission_names(&permissions),"max_permissions":assistance::permission_names(&permissions),"annotation":annotation,"path":path.as_str(),"direct_route":path.direct_route(),"bytes_sent":bytes_sent,"bytes_received":bytes_received,"controller_platform":format!("{controller_platform:?}").to_ascii_lowercase(),"approval":match approval { kd_sdk::SessionApproval::User => "user", kd_sdk::SessionApproval::Automatic => "automatic" }}).to_string(),
                    ..Default::default()
                });
                if let Some(feature) = self
                    .host
                    .as_ref()
                    .and_then(|host| host.features(&session_id))
                {
                    crate::voice::emit(&session_id, true, feature.voice().map(|voice| voice.state()));
                    crate::camera::emit(&session_id, true, feature.camera().map(|camera| camera.state()));
                    let mut changes = feature.permission_changes();
                    let id = session_id.clone();
                    tokio::task::spawn_local(async move {
                        // The watch can already contain a restriction that raced SessionStarted.
                        loop {
                            let grants = changes.borrow_and_update().clone();
                            emit(NativeEvent { kind: "host_permissions".into(), session_id: id.clone(), permissions: permission_names(&grants), text: serde_json::json!({"session_permissions":assistance::permission_names(&grants)}).to_string(), ..Default::default() });
                            if changes.changed().await.is_err() {
                                break;
                            }
                        }
                    });
                }
                self.publish_agent_confirmations(&session_id);
            }
            Ok(HostEvent::SessionTraffic { session_id, path, bytes_sent, bytes_received }) => emit(NativeEvent {
                kind: "host_traffic".into(), session_id,
                text: serde_json::json!({"path":path.as_str(),"direct_route":path.direct_route(),"bytes_sent":bytes_sent,"bytes_received":bytes_received}).to_string(),
                ..Default::default()
            }),
            Ok(HostEvent::SecurityChanged(_)) => {
                if let Some(host) = &self.host {
                    emit_host_security(host);
                }
            }
            Ok(HostEvent::SessionEnded {
                session_id,
                reason_code,
                disconnected_by,
                ..
            }) => {
                self.host_peers.remove(&session_id);
                self.close_agent_confirmations(Some(&session_id));
                self.agent_confirmation_events
                    .retain(|_, event| event.session_id != session_id);
                emit(NativeEvent {
                    kind: "host_ended".into(),
                    session_id,
                    text: end_text(reason_code, disconnected_by),
                    ..Default::default()
                });
            }
            Ok(HostEvent::Rejected(rejection)) => emit_host_rejection(rejection.into()),
            Ok(HostEvent::Chat { session_id, text }) => emit(NativeEvent { kind: "host_chat".into(), session_id, text, ..Default::default() }),
            Ok(HostEvent::Voice { session_id, state }) => crate::voice::emit(&session_id, true, Some(state)),
            Ok(HostEvent::Camera { session_id, state }) => crate::camera::emit(&session_id, true, Some(state)),
            Ok(HostEvent::Activity { session_id, kind, at }) => emit(NativeEvent { kind: "host_activity".into(), session_id, text: serde_json::json!({"kind":match kind { kd_sdk::ActivityKind::Input => "input", kd_sdk::ActivityKind::Clipboard => "clipboard", kd_sdk::ActivityKind::FileTransfer => "fileTransfer", kd_sdk::ActivityKind::Terminal => "terminal" },"at_ms":at.duration_since(std::time::UNIX_EPOCH).unwrap_or_default().as_millis() as i64}).to_string(), ..Default::default() }),
            Ok(HostEvent::Annotation { session_id, status }) => emit(NativeEvent { kind: "host_annotation".into(), session_id, text: serde_json::json!(status).to_string(), ..Default::default() }),
            Ok(HostEvent::VirtualDisplay { session_id, display }) => display_controls::emit_host(session_id, display),
            Ok(HostEvent::MatchWindow { session_id, display }) => display_controls::emit_host_match_window(session_id, display),
            Ok(HostEvent::AppView { session_id, display }) => display_controls::emit_host_app_view(session_id, display),
            Ok(HostEvent::WorkspaceAdjusted { session_id, window }) => emit(NativeEvent { kind: "host_workspace".into(), session_id, text: serde_json::json!({"workspace_adjustment": window}).to_string(), ..Default::default() }),
            Ok(HostEvent::Offline | HostEvent::Online) => {}
            Ok(HostEvent::Error(message)) => emit(NativeEvent {
                kind: "host_error".into(),
                text: message,
                ..Default::default()
            }),
            Err(error) => {
                emit(NativeEvent {
                    kind: "host_error".into(),
                    text: error.to_string(),
                    ..Default::default()
                });
                if matches!(error, kd_sdk::Error::Closed) {
                    self.host = None;
                    self.server_status = None;
                    self.agent_events = None;
                    self.host_peers.clear();
                    emit(NativeEvent {
                        kind: "host_reset".into(),
                        ..Default::default()
                    });
                }
            }
        }
    }
}

pub(crate) fn emit_incoming_closed(request_id: u64) {
    emit(NativeEvent {
        kind: "incoming_closed".into(),
        text: request_id.to_string(),
        ..Default::default()
    });
}

pub(crate) fn emit_host_rejection(rejection: kd_agent::control_protocol::Rejection) {
    emit(NativeEvent {
        kind: "host_rejection".into(),
        text: serde_json::to_string(&rejection).expect("serializable host rejection"),
        ..Default::default()
    });
}

struct Stages(String);
impl kd_sdk::ConnectDelegate for Stages {
    fn waiting_approval(&self, _: Duration) {
        emit(NativeEvent {
            kind: "waitingApproval".into(),
            operation_id: self.0.clone(),
            ..Default::default()
        });
    }
    fn show_sas(&self, peer: &kd_sdk::PeerInfo) {
        emit(NativeEvent {
            kind: "authenticating".into(),
            operation_id: self.0.clone(),
            text: peer.sas.clone(),
            ..Default::default()
        });
    }
}
struct RestartStages {
    id: String,
    state: assistance::State,
    waiting: Rc<std::cell::Cell<bool>>,
}
impl kd_sdk::ConnectDelegate for RestartStages {
    fn show_sas(&self, _: &kd_sdk::PeerInfo) {
        emit(NativeEvent {
            kind: "reconnect_authenticating".into(),
            session_id: self.id.clone(),
            ..Default::default()
        });
    }
    fn waiting_restart(&self) {
        self.waiting.set(true);
        self.state.emit(&self.id);
        emit(NativeEvent {
            kind: "reconnecting".into(),
            session_id: self.id.clone(),
            ..Default::default()
        });
    }
    fn waiting_approval(&self, _: Duration) {
        emit(NativeEvent {
            kind: "reconnect_approval".into(),
            session_id: self.id.clone(),
            ..Default::default()
        });
    }
}
fn displays(list: kd_sdk::DisplayList) -> Vec<DisplayInfo> {
    list.displays
        .into_iter()
        .map(|display| DisplayInfo {
            id: display.id,
            name: display.name,
            width: display.width,
            height: display.height,
            scale: f64::from(display.scale),
            primary: display.primary,
            x: Some(display.x),
            y: Some(display.y),
            logical_x: display.logical_x,
            logical_y: display.logical_y,
            is_virtual: Some(display.is_virtual),
            kind: (display.kind != 0).then_some(display.kind),
            virtual_ordinal: display.virtual_ordinal,
        })
        .collect()
}
enum Target {
    Peer {
        id: String,
        password: Option<zeroize::Zeroizing<String>>,
        remember_password: bool,
    },
    Lan(kd_sdk::LanDevice),
    Guest(String),
}
struct Reconnect {
    desk: KubeDesk,
    target: kd_sdk::ReconnectTarget,
    options: kd_sdk::ConnectOptions,
    password: Option<zeroize::Zeroizing<String>>,
    unattended: bool,
}
struct ViewerOptions {
    local_root: std::path::PathBuf,
    reconnect: Option<Reconnect>,
    game_control: Option<GameModeControl>,
    mouse_route: Option<crate::game_input::Route>,
    timing: Option<VideoMeasurement>,
    presentation: VideoPresentation,
}
#[allow(clippy::too_many_arguments)]
fn connect_options(
    operation: &str,
    password: Option<String>,
    path: &str,
    view_only: bool,
    accept: bool,
    connect_code: String,
    cursor_follow: bool,
    preferred_video_codec: Option<kd_sdk::VideoCodec>,
) -> Result<kd_sdk::ConnectOptions, BridgeError> {
    Ok(kd_sdk::ConnectOptions {
        password,
        connect_code,
        preferred_video_codec,
        view_only,
        cursor_follow: cursor_follow
            && cfg!(any(target_os = "macos", windows, target_os = "linux")),
        app_clipboard: host_platform::uses_app_clipboard(),
        path: match path {
            "auto" => kd_sdk::ConnectionPath::Auto,
            "direct" => kd_sdk::ConnectionPath::DirectOnly,
            "relay" => kd_sdk::ConnectionPath::RelayOnly,
            _ => {
                return Err(BridgeError::new(
                    "invalid_argument",
                    "Invalid connection path",
                ));
            }
        },
        accept_new_key: accept,
        #[cfg(target_os = "android")]
        voice: crate::android::Voice::available()
            .then(|| Arc::new(crate::android::Voice) as Arc<_>),
        switch_control: control_switch::DESKTOP && host_platform::can_host(),
        delegate: Some(Rc::new(Stages(operation.into()))),
        ..Default::default()
    })
}
fn session_info(
    session: &kd_sdk::RemoteSession,
    id: &str,
    texture_id: i64,
    displays: Vec<DisplayInfo>,
    game_control: Option<&GameModeControl>,
    native_input_handle: Option<u64>,
) -> SessionInfo {
    let stats = session.statistics();
    SessionInfo {
        session_id: id.into(),
        peer_id: session.peer().id.clone(),
        peer_name: session.peer().name.clone(),
        peer_platform: (session.peer_platform() != kd_sdk::Platform::Unspecified).then(|| {
            session
                .peer_platform()
                .as_str_name()
                .trim_start_matches("PLATFORM_")
                .to_ascii_lowercase()
        }),
        sas: session.peer().sas.clone(),
        texture_id,
        displays,
        input_allowed: session.permissions().contains(&kd_sdk::Permission::Input),
        password_saved: session.password_saved(),
        cursor_follow: session.cursor_follow(),
        app_managed_clipboard: Some(session.features().clipboard_app_managed()),
        mac_shortcut_mapping: session.mac_shortcut_mapping(),
        remote_input_method: session.input_method_mode() == kd_sdk::InputMethodMode::Remote,
        permissions: assistance::permission_names(&session.permissions()),
        path: stats.path.as_str().into(),
        direct_route: stats.path.direct_route().map(|route| route.as_str().into()),
        bytes_sent: Some(stats.bytes_sent),
        bytes_received: Some(stats.bytes_received),
        workspace_capabilities: crate::workspace::capabilities(session),
        supports_multiple_displays: Some(session.supports_multiple_displays()),
        game_mode: game_control.map(|game| game.status().into()),
        native_input_handle,
        can_add_virtual_display: Some(
            session.virtual_display_status() == kd_sdk::VirtualDisplayStatus::Success,
        ),
        video_codecs: Some(VideoCodecInfo {
            available: session
                .available_video_codecs()
                .iter()
                .copied()
                .filter_map(display_controls::video_codec_name)
                .map(str::to_owned)
                .collect(),
            preferred: session
                .preferred_video_codec()
                .and_then(display_controls::video_codec_name)
                .map(str::to_owned),
            supports_switch: session.supports_video_codec_switch(),
        }),
    }
}

fn emit_cursor(id: &str, event: kd_sdk::SessionEvent, cursor_follow: bool) {
    use base64::Engine;
    use kd_sdk::SessionEvent;

    let value = match event {
        SessionEvent::CursorShape(mut shape) => {
            if cursor_follow {
                // Use a visible pixel where the original cursor inverts its background.
                for (pixel, invert) in shape.rgba.chunks_exact_mut(4).zip(shape.xor_mask) {
                    if invert != 0 {
                        pixel.copy_from_slice(&[128, 128, 128, 255]);
                    }
                }
            }
            serde_json::json!({
                "kind": "shape",
                "width": shape.width,
                "height": shape.height,
                "hotspot_x": shape.hotspot_x,
                "hotspot_y": shape.hotspot_y,
                "rgba": base64::prelude::BASE64_STANDARD.encode(shape.rgba),
            })
        }
        SessionEvent::CursorPosition(position) => serde_json::json!({
            "kind": "position",
            "display_id": position.display_id,
            "x": position.x,
            "y": position.y,
            "external_move": position.external_move,
        }),
        SessionEvent::CursorHidden => serde_json::json!({"kind": "hidden"}),
        _ => return,
    };
    emit(NativeEvent {
        kind: "cursor".into(),
        session_id: id.into(),
        text: value.to_string(),
        ..Default::default()
    });
}

fn emit_cursor_snapshot(session: &kd_sdk::RemoteSession, id: &str) {
    use kd_sdk::SessionEvent;

    let snapshot = session.cursor_snapshot();
    if let Some(shape) = snapshot.shape {
        emit_cursor(
            id,
            SessionEvent::CursorShape(shape),
            session.cursor_follow(),
        );
    }
    if let Some(mut position) = snapshot.position {
        position.external_move = false;
        emit_cursor(
            id,
            SessionEvent::CursorPosition(position),
            session.cursor_follow(),
        );
    }
}

async fn open_session(
    desk: KubeDesk,
    mut target: Target,
    mut options: kd_sdk::ConnectOptions,
    sessions: Sessions,
    features: FeatureRegistry,
    local_root: std::path::PathBuf,
) -> Result<SessionInfo, BridgeError> {
    let unattended = !matches!(target, Target::Guest(_)) && !options.defer_display_selection;
    let password = match &mut target {
        Target::Peer { password, .. } => password.take(),
        _ => options.password.take().map(zeroize::Zeroizing::new),
    };
    let mut request = options.clone();
    request.password = password.as_ref().map(|value| value.as_str().to_owned());
    let (session, reconnect_target) = match target {
        Target::Peer {
            id,
            remember_password,
            ..
        } => {
            if let Ok(address) = id.parse() {
                (
                    desk.connect_direct(address, None, request).await?,
                    kd_sdk::ReconnectTarget::Direct(address),
                )
            } else {
                (
                    desk.connect_with_saved_password(&id, request, remember_password)
                        .await?,
                    kd_sdk::ReconnectTarget::DeviceId(id),
                )
            }
        }
        Target::Lan(device) => (
            desk.connect_lan(&device, request).await?,
            kd_sdk::ReconnectTarget::Lan(device.id),
        ),
        Target::Guest(url) => {
            let session = desk.connect_guest(&url, request).await?;
            let target = kd_sdk::ReconnectTarget::DeviceId(session.peer().id.clone());
            (session, target)
        }
    };
    if options.permissions == [kd_sdk::Permission::Tunnel] {
        return Ok(tunnel::register(session, sessions, features, local_root));
    }
    let observer = desk.clone();
    let result = register_viewer(
        session,
        sessions,
        features,
        local_root,
        Some(Reconnect {
            desk,
            target: reconnect_target,
            options,
            password,
            unattended,
        }),
    )
    .await?;
    second_screen::publish_companion(observer, result.session_id.clone());
    Ok(result)
}

async fn register_viewer(
    mut session: kd_sdk::RemoteSession,
    sessions: Sessions,
    features: FeatureRegistry,
    local_root: std::path::PathBuf,
    reconnect: Option<Reconnect>,
) -> Result<SessionInfo, BridgeError> {
    let inventory = async {
        if !session.permissions().contains(&kd_sdk::Permission::View) {
            return Err(BridgeError::new(
                "permission_denied",
                "View permission was not granted",
            ));
        }
        session_displays(&session).await
    }
    .await;
    let inventory = match inventory {
        Ok(inventory) => inventory,
        Err(error) => {
            let _ = session.close().await;
            return Err(error);
        }
    };
    let texture_id = match texture::register_video().await {
        Ok(id) => id,
        Err(error) => {
            let _ = session.close().await;
            return Err(error);
        }
    };
    let mut diagnostics = session.take_diagnostics();
    let Some(presentation) = diagnostics
        .as_mut()
        .and_then(|state| state.video_presentation.take())
    else {
        texture::unregister(texture_id);
        let _ = session.close().await;
        return Err(BridgeError::new(
            "network",
            "The video session closed before texture registration",
        ));
    };
    presentation.set_decode_target(texture::target(texture_id));
    let id = session.session_id().to_owned();
    features.borrow_mut().insert(
        id.clone(),
        crate::features::Features::new(id.clone(), &session, local_root.clone()),
    );
    let timing = viewer_video_timing(diagnostics.as_ref());
    let game_control = diagnostics.and_then(|diagnostics| diagnostics.game_mode_control);
    let mouse_route = game_control.clone().map(crate::game_input::Route::register);
    let info = session_info(
        &session,
        &id,
        texture_id,
        inventory,
        game_control.as_ref(),
        mouse_route.as_ref().map(crate::game_input::Route::handle),
    );
    if let Some(windows) = session.windows_sessions() {
        crate::windows_sessions::emit(&id, Some(&windows.borrow()));
    }
    let (sender, receiver) = mpsc::channel(128);
    let (display_commands, display_requests) = mpsc::channel(16);
    let (close, closes) = mpsc::unbounded_channel();
    let match_gate = Rc::new(MatchGate::default());
    sessions.borrow_mut().insert(
        id.clone(),
        ViewerActor {
            commands: sender,
            display_commands,
            closes: close,
            switch: session.switch_initiator(),
            match_gate: match_gate.clone(),
        },
    );
    tokio::task::spawn_local(session_loop(
        session,
        id,
        texture_id,
        ViewerCommands {
            commands: receiver,
            display_requests,
            closes,
            match_gate,
        },
        sessions,
        features,
        ViewerOptions {
            local_root,
            reconnect,
            game_control,
            mouse_route,
            timing,
            presentation,
        },
    ));
    Ok(info)
}

fn viewer_video_timing(diagnostics: Option<&SessionDiagnostics>) -> Option<VideoMeasurement> {
    std::env::var_os("KD_VIDEO_TIMING")
        .filter(|value| value == "1")
        .and_then(|_| diagnostics?.video_measurement.clone())
}

fn close_viewer(sessions: &Sessions, id: &str, reply: Reply<()>) {
    if let Some(actor) = sessions.borrow().get(id) {
        let _ = actor.closes.send(reply);
    } else {
        let _ = reply.send(Ok(()));
    }
}

async fn session_displays(
    session: &kd_sdk::RemoteSession,
) -> Result<Vec<DisplayInfo>, BridgeError> {
    if session.windows_sessions().is_some_and(|windows| {
        windows.borrow().status.phase() != kd_sdk::WindowsSessionPhase::Active
    }) {
        return Ok(Vec::new());
    }
    Ok(displays(session.displays().await?))
}

const MATCH_CHANGE_LIMIT: Duration = Duration::from_secs(15);
const MATCH_RESIZE_TIMEOUT: &str = "Window match resize timed out";

struct MatchTransition {
    generation: u64,
    resizing: bool,
    started: Instant,
    previous: Option<(u64, u32, u32)>,
    presentation: Option<MatchPresentation>,
    deadline: Option<tokio::time::Instant>,
    dropped: BTreeMap<&'static str, Instant>,
}

struct MatchPresentation {
    target: (u64, u32, u32),
    frames: DisplayPresentationReceiver,
    outcome: Result<Option<kd_sdk::MatchedDisplay>, BridgeError>,
    reply: Reply<String>,
}

impl MatchTransition {
    fn present(
        &mut self,
        frame: Arc<PresentationFrame>,
        output: &display_controls::Output,
        textures: &display_controls::Textures,
        gate: &MatchGate,
    ) {
        let geometry = (frame.display_id, frame.width, frame.height);
        let target = self
            .presentation
            .as_ref()
            .map(|presentation| presentation.target);
        let reason = if self.generation != gate.current() {
            "match_generation"
        } else if let Some(target) = target {
            if target != geometry {
                "match_geometry"
            } else if frame.decoded_at < self.started {
                "match_frame_predates_request"
            } else {
                // The main tab uses its original texture. Other views can use
                // the display texture, which can also confirm this generation.
                if let Some(display_output) = textures.output_for(frame.display_id) {
                    display_output.present_match(
                        frame.clone(),
                        self.generation,
                        gate.presenting_generation.clone(),
                    );
                }
                output.present_match(frame, self.generation, gate.presenting_generation.clone());
                return;
            }
        } else if self.previous == Some(geometry) {
            output.present(frame);
            return;
        } else {
            "awaiting_match_result"
        };
        if display_controls::frame_drop_log_due(&mut self.dropped, reason) {
            tracing::info!(
                generation = self.generation,
                reason,
                ?geometry,
                ?target,
                "video frame skipped during window match transition"
            );
        }
    }
}

fn match_frame_target(session: &kd_sdk::RemoteSession, id: u64) -> Option<(u64, u32, u32)> {
    session
        .displays()
        .now_or_never()?
        .ok()?
        .displays
        .into_iter()
        .find(|display| display.id == id)
        .map(|display| (id, display.width, display.height))
}

async fn resume_match_source(
    session: &kd_sdk::RemoteSession,
    source: Option<u64>,
) -> Result<(), BridgeError> {
    if session.subscribed_displays().is_empty()
        && session.permissions().contains(&kd_sdk::Permission::View)
    {
        let inventory = session.displays().await?;
        let physical = inventory
            .displays
            .iter()
            .filter(|display| !display.is_virtual);
        if let Some(target) = physical
            .clone()
            .find(|display| Some(display.id) == source)
            .or_else(|| physical.clone().find(|display| display.primary))
            .or_else(|| physical.into_iter().next())
        {
            session.select_display(target.id).await?;
        }
    }
    Ok(())
}

fn reply_match(
    reply: Reply<String>,
    generation: u64,
    outcome: Result<Option<kd_sdk::MatchedDisplay>, BridgeError>,
    display_ids: Vec<u64>,
) {
    let payload = match outcome {
        Ok(display) => serde_json::json!({
            "generation": generation, "display": display, "display_ids": display_ids,
        }),
        Err(error) => serde_json::json!({
            "generation": generation, "display_ids": display_ids,
            "error": { "code": error.code, "message": error.message },
        }),
    };
    let _ = reply.send(Ok(payload.to_string()));
}

async fn session_loop(
    session: kd_sdk::RemoteSession,
    id: String,
    texture_id: i64,
    ViewerCommands {
        mut commands,
        mut display_requests,
        mut closes,
        match_gate,
    }: ViewerCommands,
    sessions: Sessions,
    features: FeatureRegistry,
    ViewerOptions {
        local_root,
        mut reconnect,
        mut game_control,
        mut mouse_route,
        timing,
        mut presentation,
    }: ViewerOptions,
) {
    use display_controls::{MatchAction, Request};

    let mut session = Rc::new(session);
    let mut match_jobs = FuturesUnordered::new();
    let mut match_transition: Option<MatchTransition> = None;
    let mut match_source = None;
    let match_releases = Rc::new(tokio::sync::Mutex::new(()));
    let (match_presented, mut match_frames) = watch::channel(0);
    let mut output =
        display_controls::Output::new(texture_id, &id, timing, match_presented.clone(), None);
    let mut textures = display_controls::Textures::new(match_presented.clone());
    let mut texture_changes = textures.changes();
    let mut session_events = session.events();
    let watch_game_mode = |game: Option<&GameModeControl>| {
        game.map(GameModeControl::changes)
            .unwrap_or_else(|| watch::channel(GameModeStatus::default()).1)
    };
    let mut game_mode = watch_game_mode(game_control.as_ref());
    let mut input_source = session.remote_input_source();
    let mut match_window = session.match_window_changes();
    let mut matched_display = match_window.borrow().display;
    display_controls::emit_match_window(&id, *match_window.borrow_and_update());
    let mut app_view = session.app_view_changes();
    let mut app_windows = session.app_view_window_lists();
    let mut app_icons_sent = BTreeSet::new();
    let mut app_view_display = app_view.borrow().display.clone();
    display_controls::emit_app_view(
        &id,
        &app_view.borrow_and_update(),
        session.subscribed_displays(),
    );
    display_controls::emit_app_view_window_lists(
        &id,
        &app_windows.borrow_and_update(),
        &mut app_icons_sent,
        session.subscribed_displays(),
        app_view.borrow().multi_supported,
    );
    emit_cursor_snapshot(&session, &id);
    emit_input_source(&id, input_source.borrow_and_update().as_ref());
    let mut feature_events = session.features().subscribe();
    let mut clipboard_state = session.features().clipboard_state();
    let mut workspace_target = session
        .workspace()
        .map(|workspace| workspace.target_changes());
    let mut windows_sessions = session.windows_sessions();
    let mut windows_epoch = windows_sessions
        .as_mut()
        .map(|windows| crate::windows_sessions::active_epoch(&windows.borrow_and_update()));
    let mut tick = tokio::time::interval(Duration::from_millis(500));
    tick.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
    let mut last_log = Instant::now();
    let mut active_display = session
        .displays()
        .now_or_never()
        .and_then(Result::ok)
        .and_then(|list| list.displays.into_iter().find(|display| display.primary))
        .map(|display| display.id)
        .unwrap_or(0);
    let mut keys = BTreeSet::new();
    let mut buttons = BTreeSet::new();
    let mut view_only =
        session.view_only() || !session.permissions().contains(&kd_sdk::Permission::Input);
    let mut set_initial_view_only = view_only && !session.view_only();
    let mut assistance = assistance::State::default();
    let mut sound = JoinSet::new();
    let mut background = false;
    let mut reason = "remote".to_owned();
    let mut disconnected_by = None;
    let mut close_reply = None;
    let mut replacement: Option<(kd_sdk::RemoteSession, Option<Reply<()>>)> = None;
    'session: loop {
        // A network wait can outlive the close request. Let local texture
        // changes finish so that every registration is released on this thread.
        macro_rules! until_close {
            ($operation:expr) => {
                tokio::select! {
                    biased;
                    close = closes.recv() => {
                        close_reply = close;
                        break 'session;
                    }
                    result = $operation => result,
                }
            };
        }
        macro_rules! wait_for_reconnect {
            ($operation:expr) => {{
                let pending = $operation;
                tokio::pin!(pending);
                loop {
                    tokio::select! {
                        biased;
                        close = closes.recv() => { close_reply = close; break None; }
                        result = &mut pending => break Some(result),
                        command = commands.recv() => match command {
                            // The session that comes back starts out as this one was left.
                            Some((command, reply, _)) if command.kind == "background" => {
                                background = command.down;
                                let _ = reply.send(Ok(()));
                            }
                            Some((_, reply, _)) => { let _ = reply.send(Err(BridgeError::new("busy", "A host change is in progress"))); }
                            None => break None,
                        }
                    }
                }
            }};
        }
        if let Some((mut next, reply)) = replacement.take() {
            let prepared = until_close!(async {
                if !next.permissions().contains(&kd_sdk::Permission::View) {
                    return Err(BridgeError::new(
                        "permission_denied",
                        "View permission was not granted after reconnect",
                    ));
                }
                let inventory = session_displays(&next).await?;
                let mut diagnostics = next.take_diagnostics();
                let presentation = diagnostics
                    .as_mut()
                    .and_then(|state| state.video_presentation.take())
                    .ok_or_else(|| {
                        BridgeError::new(
                            "network",
                            "The replacement video session closed before texture registration",
                        )
                    })?;
                Ok::<_, BridgeError>((inventory, diagnostics, presentation))
            });
            let (inventory, diagnostics, next_presentation) = match prepared {
                Ok(prepared) => prepared,
                Err(error) => {
                    let _ = until_close!(next.close());
                    if let Some(reply) = reply {
                        reason = error.code.clone();
                        let _ = reply.send(Err(error));
                    }
                    break 'session;
                }
            };
            if let (Some(previous), Some(current)) = (session.collaboration(), next.collaboration())
            {
                current.set_follow_operator(previous.follow_operator());
            }
            next_presentation.set_decode_target(texture::target(texture_id));
            let timing = viewer_video_timing(diagnostics.as_ref());
            let _ = until_close!(
                Rc::get_mut(&mut session)
                    .expect("exclusive viewer during reconnect")
                    .close()
            );
            session = Rc::new(next);
            view_only =
                session.view_only() || !session.permissions().contains(&kd_sdk::Permission::Input);
            set_initial_view_only = view_only && !session.view_only();
            game_control = diagnostics.and_then(|diagnostics| diagnostics.game_mode_control);
            mouse_route = game_control.clone().map(crate::game_input::Route::register);
            game_mode = watch_game_mode(game_control.as_ref());
            presentation = next_presentation;
            textures.clear().await;
            textures.log_resources(&id, true);
            output = output.restart(&id, timing, match_presented.clone()).await;
            if let Some(actor) = sessions.borrow_mut().get_mut(&id) {
                actor.switch = session.switch_initiator();
            }
            session_events = session.events();
            input_source = session.remote_input_source();
            match_window = session.match_window_changes();
            matched_display = match_window.borrow().display;
            app_view = session.app_view_changes();
            app_windows = session.app_view_window_lists();
            app_view_display = app_view.borrow().display.clone();
            feature_events = session.features().subscribe();
            clipboard_state = session.features().clipboard_state();
            workspace_target = session
                .workspace()
                .map(|workspace| workspace.target_changes());
            windows_sessions = session.windows_sessions();
            windows_epoch = windows_sessions
                .as_mut()
                .map(|windows| crate::windows_sessions::active_epoch(&windows.borrow_and_update()));
            crate::windows_sessions::emit(
                &id,
                windows_sessions
                    .as_ref()
                    .map(|windows| windows.borrow().clone())
                    .as_ref(),
            );
            features.borrow_mut().insert(
                id.clone(),
                crate::features::Features::new(id.clone(), &session, local_root.clone()),
            );
            active_display = inventory
                .iter()
                .find(|display| display.primary)
                .or(inventory.first())
                .map_or(0, |display| display.id);
            assistance = assistance.carried_over(&session);
            assistance.emit(&id);
            emit(NativeEvent {
                kind: "reconnected".into(),
                session_id: id.clone(),
                session: Some(session_info(
                    &session,
                    &id,
                    texture_id,
                    inventory,
                    game_control.as_ref(),
                    mouse_route.as_ref().map(crate::game_input::Route::handle),
                )),
                ..Default::default()
            });
            display_controls::emit_match_window(&id, *match_window.borrow_and_update());
            display_controls::emit_app_view(
                &id,
                &app_view.borrow_and_update(),
                session.subscribed_displays(),
            );
            app_icons_sent.clear();
            display_controls::emit_app_view_window_lists(
                &id,
                &app_windows.borrow_and_update(),
                &mut app_icons_sent,
                session.subscribed_displays(),
                app_view.borrow().multi_supported,
            );
            emit_cursor_snapshot(&session, &id);
            emit_input_source(&id, input_source.borrow_and_update().as_ref());
            if let Some(reply) = reply {
                let _ = reply.send(Ok(()));
            }
            reason = "remote".into();
            sound = JoinSet::new();
            if background {
                let _ = until_close!(session.set_video_paused(true));
            } else {
                assistance.follow_background(&session, false, &mut sound);
            }
        }
        if std::mem::take(&mut set_initial_view_only) {
            let _ = until_close!(session.set_view_only(true));
        }
        let chat_allowed = session.permissions().contains(&kd_sdk::Permission::Chat);
        let match_display = match_transition
            .as_ref()
            .and_then(|transition| transition.presentation.as_ref())
            .map(|presentation| presentation.target.0);
        let match_deadline = match_transition
            .as_ref()
            .filter(|transition| {
                match_display.is_some() && transition.generation == match_gate.current()
            })
            .and_then(|transition| {
                transition
                    .deadline
                    .map(|deadline| (deadline, transition.generation))
            });
        tokio::select! {
            close = closes.recv() => { close_reply = close; break; }
            command = commands.recv() => {
                let Some((command, reply, generation)) = command else { break; };
                if match_sensitive_command(&command.kind) && (match_gate.blocked.get() || generation != match_gate.current()) {
                    let _ = reply.send(Ok(()));
                    continue;
                }
                if command.kind == "assistance" {
                    let request = match assistance::request(&command.text) {
                        Ok(request) => request,
                        Err(error) => { let _ = reply.send(Err(error)); continue; }
                    };
                    if (request.kind == "restart" && request.reconnect) || request.kind == "elevate" {
                        let elevate = request.kind == "elevate";
                        let Some(reconnect) = &mut reconnect else {
                            let message = if elevate { "This session cannot reconnect" } else { "Restart permission was not granted" };
                            let _ = reply.send(Err(BridgeError::new("permission_denied", message)));
                            continue;
                        };
                        if let Err(error) = until_close!(release(&session, &mut keys, &mut buttons)) {
                            let _ = reply.send(Err(error)); continue;
                        }
                        reconnect.options.view_only = view_only;
                        reconnect.options.mac_shortcut_mapping = session.mac_shortcut_mapping();
                        reconnect.options.input_method_mode = session.input_method_mode();
                        reconnect.options.preferred_video_codec = session.preferred_video_codec();
                        let waiting = Rc::new(std::cell::Cell::new(false));
                        let mut state = assistance.clone();
                        state.waiting_restart = !elevate;
                        let stages = Rc::new(RestartStages { id: id.clone(), state, waiting: waiting.clone() });
                        reconnect.options.delegate = Some(stages.clone());
                        match_jobs.clear();
                        match_transition = None;
                        match_source = None;
                        match_gate.finish(match_gate.current());
                        let result = {
                            let session = Rc::get_mut(&mut session).expect("exclusive viewer during reconnect");
                            wait_for_reconnect!(async {
                                if elevate {
                                    let options = reconnect.options.clone();
                                    reconnect.desk.elevate_and_reconnect_to(
                                        session, &reconnect.target, options, Duration::from_secs(120),
                                        |progress| {
                                            use kd_sdk::{ConnectDelegate, ElevationProgress};
                                            if progress == ElevationProgress::Reconnecting {
                                                stages.waiting_restart();
                                            }
                                            let reason = match &progress { ElevationProgress::Failed { reason } => Some(reason), _ => None };
                                            emit(NativeEvent {
                                                kind: "session_elevation".into(), session_id: id.clone(),
                                                text: serde_json::json!({"phase": progress.phase(), "reason": reason}).to_string(),
                                                ..Default::default()
                                            });
                                        }
                                    ).await
                                } else {
                                    let mut options = reconnect.options.clone();
                                    options.password = reconnect.password.as_ref().map(|value| value.as_str().to_owned());
                                    match request.expected_other_participants {
                                        Some(expected) => reconnect.desk.confirmed_restart_and_reconnect_to(
                                            session, &reconnect.target, options, Duration::from_secs(300), expected,
                                        ).await,
                                        None => reconnect.desk.restart_and_reconnect_to(
                                            session, &reconnect.target, options, Duration::from_secs(300),
                                        ).await,
                                    }.map(Some)
                                }
                            })
                        };
                        let Some(result) = result else {
                            let _ = reply.send(Err(BridgeError::new("cancelled", "Host change cancelled")));
                            break 'session;
                        };
                        match result {
                            Ok(Some(next)) => replacement = Some((next, Some(reply))),
                            Ok(None) => { let _ = reply.send(Ok(())); }
                            Err(error) => {
                                let error = BridgeError::from(error);
                                let close = waiting.get();
                                if close { reason = error.code.clone(); }
                                let _ = reply.send(Err(error));
                                if close { break 'session; }
                            }
                        }
                    } else {
                        if request.kind == "audio" {
                            sound.detach_all();
                        }
                        let result = until_close!(assistance.apply(&session, request));
                        // An earlier part of an operation may have succeeded even
                        // when its later step returned an error.
                        assistance.emit(&id);
                        let _ = reply.send(result);
                    }
                    continue;
                }
                if command.kind == "background" {
                    background = command.down;
                    let result = until_close!(async {
                        if background {
                            release(&session, &mut keys, &mut buttons).await?;
                        }
                        session.set_video_paused(background).await?;
                        Ok(())
                    });
                    assistance.follow_background(&session, background, &mut sound);
                    let _ = reply.send(result);
                    continue;
                }
                if command.kind == "game_mode" {
                    let result = match &game_control {
                        Some(game) => until_close!(game.set(command.down, command.code)).map_err(kd_sdk::Error::from).map_err(BridgeError::from),
                        None => Err(BridgeError::new("game_mode_unsupported", "Game mode is not supported")),
                    };
                    let _ = reply.send(result);
                    continue;
                }
                let selects_display = command.kind == "display";
                let result = until_close!(execute(&session, command, &mut active_display, &mut keys, &mut buttons, &mut view_only));
                if selects_display && result.is_ok() && !match_gate.blocked.get() {
                    textures.reconcile(&session, &presentation, &id, match_gate.current()).await;
                }
                let _ = reply.send(result);
            }
            Some((request, reply)) = display_requests.recv() => {
                if let Some((generation, action)) = request.matching() {
                    if generation != match_gate.current() {
                        reply_match(reply, generation, Err(BridgeError::new("cancelled", "Window match superseded")), Vec::new());
                        continue;
                    }
                    let ending = matches!(action, MatchAction::End);
                    let resizing = matches!(action, MatchAction::Resize(_));
                    if matches!(action, MatchAction::Start(_) | MatchAction::TakeOver(_)) {
                        match_source = Some(active_display);
                    }
                    let source = match_source;
                    let previous = (!ending).then(|| match_frame_target(&session, active_display)).flatten();
                    let deadline = (ending || resizing).then(|| tokio::time::Instant::now() + MATCH_CHANGE_LIMIT);
                    match_transition = Some(MatchTransition {
                        generation, resizing, started: Instant::now(), previous, presentation: None,
                        deadline, dropped: BTreeMap::new(),
                    });
                    let mut pressed_keys = std::mem::take(&mut keys);
                    let mut pressed_buttons = std::mem::take(&mut buttons);
                    let session = session.clone();
                    let gate = match_gate.clone();
                    let releases = match_releases.clone();
                    // The viewer handles its command on the control stream while this
                    // loop continues consuming events and decoded frames.
                    match_jobs.push(async move {
                        let command = async {
                            let released = {
                                let _release = releases.lock().await;
                                release(&session, &mut pressed_keys, &mut pressed_buttons).await
                            };
                            let outcome = match released {
                                _ if gate.current() != generation => Err(BridgeError::new("cancelled", "Window match superseded")),
                                Err(error) if !ending => Err(error),
                                _ => action.apply(&session).await,
                            };
                            let restore_failed = outcome.as_ref().is_err_and(|error| error.code == "virtual_display_move_failed")
                                && session.match_window_changes().borrow().display.is_none();
                            if ending && gate.current() == generation && (restore_failed
                                || outcome.is_ok() || outcome.as_ref().is_err_and(|error| error.code == "virtual_display_not_found")) {
                                match resume_match_source(&session, source).await {
                                    Ok(()) if restore_failed => outcome,
                                    result => result.map(|()| None),
                                }
                            } else {
                                outcome
                            }
                        };
                        let outcome = if let Some(deadline) = deadline {
                            tokio::time::timeout_at(deadline, command).await.unwrap_or_else(|_| {
                                Err(BridgeError::new("timeout", if ending { "Ending window match timed out" } else { MATCH_RESIZE_TIMEOUT }))
                            })
                        } else {
                            command.await
                        };
                        (generation, action, reply, outcome)
                    });
                    continue;
                }
                if match_gate.blocked.get() && matches!(request, Request::SubscribeDisplays { .. }
                    | Request::SendAppViewPointer { .. }) {
                    let _ = reply.send(Ok("null".into()));
                    continue;
                }
                let mut reconcile = false;
                let result: Result<String, BridgeError> = until_close!(async {
                    match request {
                        Request::SubscribeDisplays { ids, retain_textures } => {
                            let previous = session.subscribed_displays();
                            if retain_textures.is_none() || previous != ids {
                                if previous.first() != ids.first() {
                                    release(&session, &mut keys, &mut buttons).await?;
                                }
                                session.subscribe_displays(ids).await?;
                            }
                            if session.supports_multiple_displays() { textures.enable(); }
                            if let Some(ids) = retain_textures { textures.retain_textures(ids); }
                            let subscribed = session.subscribed_displays();
                            active_display = subscribed.first().copied().unwrap_or_default();
                            reconcile = true;
                            for display_id in subscribed.into_iter().filter(|id| !previous.contains(id)) {
                                session.request_app_view_keyframe(display_id).await?;
                            }
                            Ok("null".into())
                        }
                        Request::AddVirtualDisplay { width, height } =>
                            Ok(session.add_virtual_display(width, height).await?.to_string()),
                        Request::RemoveVirtualDisplay { id } => {
                            session.remove_virtual_display(id).await?;
                            Ok("null".into())
                        }
                        Request::StartMatchWindow { .. } | Request::TakeOverMatchWindow { .. }
                        | Request::ResizeMatchWindow { .. } | Request::EndMatchWindow { .. } => unreachable!(),
                        Request::ListAppViewApps => {
                            let apps: Vec<_> = session.list_app_view_apps().await?.into_iter().map(crate::workspace::application).collect();
                            Ok(serde_json::json!({"apps": apps}).to_string())
                        }
                        Request::ListAppViewChoices { app_id } => {
                            let catalog = session.list_app_view_choices(app_id).await?;
                            Ok(display_controls::app_view_window_catalog(&catalog).to_string())
                        }
                        Request::StartAppView { app_id, size, seamless, window_selection } => {
                            release(&session, &mut keys, &mut buttons).await?;
                            let display = session.start_app_view_selected(
                                app_id, size.into(), seamless, window_selection.map(Into::into),
                            ).await?;
                            Ok(serde_json::json!(display).to_string())
                        }
                        Request::OpenAppViewWindows { app_view_id, window_selection } => {
                            session.open_app_view_windows(app_view_id, window_selection.into()).await?;
                            Ok("null".into())
                        }
                        Request::ResizeAppView { size, app_view_id } => {
                            let display = if let Some(id) = app_view_id {
                                session.resize_app_view_for(id, size.into()).await?
                            } else {
                                release(&session, &mut keys, &mut buttons).await?;
                                session.resize_app_view(size.into()).await?
                            };
                            Ok(serde_json::json!(display).to_string())
                        }
                        Request::EndAppView { app_view_id } => {
                            if let Some(id) = app_view_id {
                                session.end_app_view_for(id).await?;
                            } else {
                                release(&session, &mut keys, &mut buttons).await?;
                                session.end_app_view().await?;
                            }
                            Ok("null".into())
                        }
                        Request::FocusAppViewDisplay { display_id } => {
                            session.focus_app_view_display(display_id).await?;
                            Ok("null".into())
                        }
                        Request::SetAppViewKeyMapping { enabled, app_view_id } => {
                            let mapping = if let Some(id) = app_view_id {
                                session.set_app_view_key_mapping_for(id, enabled).await?
                            } else {
                                session.set_app_view_key_mapping(enabled).await?
                            };
                            Ok(display_controls::app_view_key_mapping_result(mapping))
                        }
                        Request::AppViewWindowOperation { window_id, action, width_px, height_px, app_view_id } => {
                            let operation = kd_sdk::AppViewWindowOperation {
                                window_id, action: kd_sdk::AppViewWindowAction::from(action) as i32,
                                width_px, height_px,
                            };
                            let window = if let Some(id) = app_view_id {
                                session.operate_app_view_window_for(id, operation).await?
                            } else {
                                session.operate_app_view_window(operation).await?
                            };
                            Ok(serde_json::json!(window.as_ref().map(display_controls::app_view_window)).to_string())
                        }
                        Request::ReportAppViewWindowVisibility { window_id, stream_id, visible, presence } => {
                            if let Some(presence) = presence {
                                session.report_app_view_window_presence(window_id, stream_id, presence.into()).await?;
                            } else {
                                session.report_app_view_window_visibility(window_id, stream_id, visible).await?;
                            }
                            Ok("null".into())
                        }
                        Request::SetAppViewWindowsSubscribed { app_view_id, window_ids, subscribed } => {
                            let app_view_id = app_view_id.unwrap_or_default();
                            let removed = if subscribed || !session.supports_multiple_displays() {
                                BTreeSet::new()
                            } else {
                                app_windows.borrow().get(&app_view_id)
                                    .map(|snapshot| display_controls::closed_app_window_streams(snapshot, &window_ids))
                                    .unwrap_or_default()
                            };
                            session.set_app_view_windows_subscribed(kd_sdk::AppViewWindowSubscription {
                                app_view_id, window_ids, subscribed,
                            }).await?;
                            reconcile = true;
                            if !removed.is_empty() {
                                let mut kept = session.subscribed_displays();
                                let before = kept.len();
                                kept.retain(|id| !removed.contains(id));
                                if kept.len() != before {
                                    // A window subscription reply is sent by the host later.
                                    // Retire our video stream as soon as this window closes.
                                    session.subscribe_displays(kept).await?;
                                }
                            }
                            active_display = session.subscribed_displays().first().copied().unwrap_or_default();
                            Ok("null".into())
                        }
                        Request::RefreshAppViewWindow { stream_id } => {
                            session.request_app_view_keyframe(stream_id).await?;
                            Ok("null".into())
                        }
                        Request::ProbeAppViewDrag { stream_id, window_id, x, y } => {
                            let native_drag = !view_only && session.probe_app_view_window_drag(kd_sdk::MouseMove { display_id: stream_id, x, y }, window_id.unwrap_or(0)).await?;
                            Ok(serde_json::json!({"native_drag": native_drag}).to_string())
                        }
                        Request::SendAppViewPointer { stream_id, window_id, x, y, event } => {
                            let edge = match &event {
                                display_controls::WindowPointer::Button { button, down } => Some((*button, *down)),
                                _ => None,
                            };
                            let pointer = app_view_pointer(stream_id, x, y, event)?;
                            if let Some(window_id) = window_id {
                                session.send_app_stage_pointer(window_id, pointer).await?;
                            } else {
                                session.send_app_view_pointer(pointer).await?;
                            }
                            if let Some((button, down)) = edge {
                                if down {
                                    buttons.insert(button);
                                } else {
                                    buttons.remove(&button);
                                }
                            }
                            Ok("null".into())
                        }
                        Request::SetPreferredVideoCodec { codec } => {
                            let codec = display_controls::parse_video_codec(&codec)?;
                            let outcome = session.set_preferred_video_codec(codec).await?;
                            let outcome = match outcome {
                                kd_sdk::VideoCodecSwitchResult::Sent => "sent",
                                kd_sdk::VideoCodecSwitchResult::NextConnection => "next_connection",
                            };
                            Ok(serde_json::json!(outcome).to_string())
                        }
                    }
                });
                if reconcile && !match_gate.blocked.get() {
                    textures.reconcile(&session, &presentation, &id, match_gate.current()).await;
                }
                let _ = reply.send(result);
            }
            Some(Ok(Some(audible))) = sound.join_next() => {
                assistance.audio_enabled = audible;
                assistance.emit(&id);
            }
            Some((generation, action, reply, outcome)) = match_jobs.next(), if !match_jobs.is_empty() => {
                if generation != match_gate.current() {
                    reply_match(reply, generation, outcome, Vec::new());
                    continue;
                }
                let selected = session.subscribed_displays();
                let ending = matches!(action, MatchAction::End);
                let resizing = matches!(action, MatchAction::Resize(_));
                let timed_out = outcome.as_ref().is_err_and(|error| error.code == "timeout");
                if timed_out {
                    if resizing {
                        tracing::info!(session_id = %id, generation, "window match resize timed out waiting for the host");
                    } else if !ending {
                        // A late start can still change the layout. Keep the
                        // input gate closed while Dart asks the host to restore.
                        if let Some(transition) = &mut match_transition {
                            transition.previous = None;
                        }
                        reply_match(reply, generation, outcome, selected);
                        continue;
                    }
                }
                let target = match &outcome {
                    Ok(Some(display)) => Some((display.id, display.width, display.height)),
                    Ok(None) if ending => selected.first().and_then(|&id| match_frame_target(&session, id)),
                    Err(error) if ending && error.code == "virtual_display_move_failed" && match_window.borrow().display.is_none() =>
                        selected.first().and_then(|&id| match_frame_target(&session, id)),
                    _ => None,
                };
                if let Some(target) = target
                    && session.permissions().contains(&kd_sdk::Permission::View)
                    && let Some(transition) = &mut match_transition
                {
                    // Prepare the new texture while the current mapping still holds
                    // the last picture. Registration itself may wait on the UI thread.
                    if textures.enabled && selected.contains(&target.0) {
                        let register = textures.prepare_output(target.0, &presentation, &id);
                        if let Some(deadline) = transition.deadline {
                            let _ = tokio::time::timeout_at(deadline, register).await;
                        } else {
                            register.await;
                        }
                    }
                    let frames = presentation.for_display(target.0);
                    tracing::debug!(session_id = %id, generation, ending, ?target, "waiting for window match frame");
                    let latest = frames.latest();
                    transition.presentation = Some(MatchPresentation { target, frames, outcome, reply });
                    if let Some(frame) = latest {
                        #[cfg(target_os = "windows")]
                        textures.observe_decoder(&frame);
                        transition.present(frame, &output, &textures, &match_gate);
                    }
                } else {
                    match_transition = None;
                    match_gate.finish(generation);
                    if ending || resizing {
                        active_display = selected.first().copied().unwrap_or_default();
                        if ending || !timed_out {
                            textures.reconcile(&session, &presentation, &id, generation).await;
                        }
                    }
                    reply_match(reply, generation, outcome, selected);
                }
            }
            Some(frame) = async {
                match_transition.as_mut()?.presentation.as_mut()?.frames.recv().await
            }, if match_display.is_some() => {
                if let Some(transition) = &mut match_transition {
                    #[cfg(target_os = "windows")]
                    textures.observe_decoder(&frame);
                    transition.present(frame, &output, &textures, &match_gate);
                }
            }
            Some((generation, timed_out)) = async {
                tokio::select! {
                    biased;
                    Ok(()) = match_frames.changed() => Some((*match_frames.borrow_and_update(), false)),
                    () = async {
                        if let Some((deadline, _)) = match_deadline {
                            tokio::time::sleep_until(deadline).await;
                        } else {
                            std::future::pending().await
                        }
                    } => match_deadline.map(|(_, generation)| (generation, true)),
                }
            } => {
                if generation == match_gate.current() && let Some(transition) = match_transition.take()
                    && let Some(matched) = transition.presentation {
                    let selected = session.subscribed_displays();
                    let outcome = if timed_out && transition.resizing {
                        tracing::info!(session_id = %id, generation, target = ?matched.target, "window match resize timed out waiting for a frame");
                        Err(BridgeError::new("timeout", MATCH_RESIZE_TIMEOUT))
                    } else {
                        if timed_out {
                            tracing::debug!(session_id = %id, generation, "window match ended while waiting for a restored frame");
                        }
                        matched.outcome
                    };
                    active_display = selected.first().copied().unwrap_or_default();
                    match_gate.finish(generation);
                    if !timed_out || !transition.resizing {
                        textures.reconcile(&session, &presentation, &id, generation).await;
                    }
                    reply_match(matched.reply, generation, outcome, selected);
                }
            }
            event = session_events.recv() => {
                use kd_sdk::SessionEvent;
                match event {
                    Ok(SessionEvent::AppViewNotice(notice)) => {
                        display_controls::emit_app_view_notice(&id, &app_view.borrow(), session.subscribed_displays(), Some(notice));
                    }
                    Ok(SessionEvent::AppViewNotification(notification))
                        if app_view_event_is_current(&app_view.borrow(), notification.app_view_id) =>
                    {
                        display_controls::emit_app_view_notification(&id, notification);
                    }
                    Ok(SessionEvent::AppViewBadge(badge))
                        if app_view_event_is_current(&app_view.borrow(), badge.app_view_id) =>
                    {
                        display_controls::emit_app_view_badge(&id, badge);
                    }
                    Ok(SessionEvent::AppViewCaret(caret))
                        if app_view_event_is_current(&app_view.borrow(), caret.app_view_id) =>
                    {
                        crate::app_view_input::emit_caret(&id, caret);
                    }
                    Ok(SessionEvent::AppViewFiles(selection)) => crate::app_view_input::emit_files(&id, selection),
                    Ok(cursor @ (SessionEvent::CursorShape(_) | SessionEvent::CursorPosition(_) | SessionEvent::CursorHidden)) => {
                        emit_cursor(&id, cursor, session.cursor_follow());
                    }
                    Ok(SessionEvent::RecordingSegment(_)) => {
                        assistance.recording_path = session.recording_path().map(|path| path.to_string_lossy().into_owned());
                        assistance.emit(&id);
                    }
                    Ok(SessionEvent::Permissions(grants)) => {
                        if !grants.contains(&kd_sdk::Permission::Input) {
                            keys.clear();
                            buttons.clear();
                            view_only = true;
                            let _ = until_close!(session.set_view_only(true));
                        }
                        assistance.revoke(&grants);
                        assistance.emit(&id);
                        emit(NativeEvent { kind:"session_permissions".into(), session_id:id.clone(), permissions:assistance::permission_names(&grants), ..Default::default() });
                        emit(NativeEvent { kind:"permissions".into(), session_id:id.clone(), permissions:permission_names(&grants), ..Default::default() });
                    },
                    Ok(SessionEvent::DisplayStreamFailed(failure)) => {
                        let code = failure.status().as_str_name().trim_start_matches("DISPLAY_STREAM_STATUS_").to_ascii_lowercase();
                        display_controls::emit_failure(&id, failure.display_id, &code);
                    }
                    Ok(SessionEvent::DisplayStreamRecovered { display_id }) => {
                        display_controls::emit_recovery(&id, display_id);
                    }
                    Ok(SessionEvent::MacosScreenLocked(_)) => {
                        emit_health(&id, session.link_status(), session.host_input_status(), session.macos_screen_locked());
                    }
                    Ok(SessionEvent::Displays(list)) => {
                        let present = |id| list.displays.iter().any(|display| display.id == id);
                        if !present(active_display) {
                            active_display = session.subscribed_displays().into_iter().find(|&id| present(id))
                                .or_else(|| list.displays.iter().find(|display| display.primary).or(list.displays.first()).map(|display| display.id))
                                .unwrap_or_default();
                        }
                        let available = display_controls::virtual_display_available(list.virtual_display_status());
                        if !match_gate.blocked.get() { textures.reconcile(&session, &presentation, &id, match_gate.current()).await; }
                        emit(NativeEvent { kind: "displays".into(), session_id: id.clone(), displays: Some(displays(list)), text: serde_json::json!({"can_add_virtual_display": available}).to_string(), ..Default::default() });
                    },
                    _ => {},
                }
            },
            source = async {
                if input_source.changed().await.is_ok() {
                    return input_source.borrow_and_update().clone();
                }
                std::future::pending().await
            } => emit_input_source(&id, source.as_ref()),
            Ok(()) = game_mode.changed() => {
                emit(NativeEvent { kind: "game_mode".into(), session_id: id.clone(), game_mode: Some((*game_mode.borrow_and_update()).into()), ..Default::default() });
            }
            state = async {
                if match_window.changed().await.is_ok() {
                    return *match_window.borrow_and_update();
                }
                std::future::pending().await
            } => {
                if matched_display != state.display {
                    matched_display = state.display;
                    keys.clear();
                    buttons.clear();
                    active_display = session.subscribed_displays().first().copied().unwrap_or_default();
                    if !match_gate.blocked.get() { textures.reconcile(&session, &presentation, &id, match_gate.current()).await; }
                }
                display_controls::emit_match_window(&id, state);
            },
            state = async {
                if app_view.changed().await.is_ok() {
                    return app_view.borrow_and_update().clone();
                }
                std::future::pending().await
            } => {
                let subscribed = session.subscribed_displays();
                if app_view_display != state.display {
                    app_view_display.clone_from(&state.display);
                    if !textures.enabled && state.display.is_some() && session.supports_multiple_displays() {
                        textures.enable();
                    }
                    keys.clear();
                    buttons.clear();
                    active_display = subscribed.first().copied().unwrap_or_default();
                }
                if !match_gate.blocked.get() { textures.reconcile(&session, &presentation, &id, match_gate.current()).await; }
                display_controls::emit_app_view(&id, &state, subscribed);
            },
            snapshot = async {
                if app_windows.changed().await.is_ok() {
                    return app_windows.borrow_and_update().clone();
                }
                std::future::pending().await
            } => {
                if !match_gate.blocked.get() { textures.reconcile(&session, &presentation, &id, match_gate.current()).await; }
                display_controls::emit_app_view_window_lists(&id, &snapshot, &mut app_icons_sent, session.subscribed_displays(), app_view.borrow().multi_supported);
            },
            windows = crate::windows_sessions::next(&mut windows_sessions) => {
                let epoch = crate::windows_sessions::active_epoch(&windows);
                if windows_epoch != Some(epoch) {
                    windows_epoch = Some(epoch);
                    keys.clear();
                    buttons.clear();
                    features.borrow_mut().insert(id.clone(), crate::features::Features::new(id.clone(), &session, local_root.clone()));
                    crate::windows_sessions::emit(&id, Some(&windows));
                    emit_cursor_snapshot(&session, &id);
                } else {
                    crate::windows_sessions::emit(&id, Some(&windows));
                }
            },
            event = feature_events.recv() => match event {
                Ok(kd_sdk::FeatureEvent::Chat(text)) if chat_allowed => {
                    emit(NativeEvent { kind: "chat".into(), session_id: id.clone(), text, ..Default::default() });
                }
                Ok(kd_sdk::FeatureEvent::Clipboard { format, received, preview, content, unsupported }) => {
                    let clipboard_content = content.and_then(|item| match std::sync::Arc::unwrap_or_clone(item) {
                        kd_sdk::ClipboardContent::Text(text) => Some(ClipboardContentInfo { text: Some(text), png: None }),
                        kd_sdk::ClipboardContent::Image(png) => Some(ClipboardContentInfo { text: None, png: Some(png) }),
                        _ => None,
                    });
                    emit(NativeEvent {
                        kind: "clipboard".into(),
                        session_id: id.clone(),
                        text: serde_json::json!({"format":format.as_str_name(),"received":received,"preview":preview,"supported":!unsupported}).to_string(),
                        clipboard_content,
                        ..Default::default()
                    });
                }
                Ok(kd_sdk::FeatureEvent::Error(error)) => emit(NativeEvent { kind:"feature_error".into(),session_id:id.clone(),text:error, ..Default::default() }),
                Err(tokio::sync::broadcast::error::RecvError::Lagged(_)) => emit(NativeEvent { kind:"feature_error".into(),session_id:id.clone(),text:"Feature events lagged".into(), ..Default::default() }),
                _ => {},
            },
            state = async {
                if clipboard_state.changed().await.is_ok() {
                    return *clipboard_state.borrow_and_update();
                }
                std::future::pending().await
            } => emit(NativeEvent {
                kind: "clipboard_state".into(), session_id: id.clone(),
                text: crate::features::clipboard_state(state).to_string(), ..Default::default()
            }),
            target = async {
                if let Some(target) = &mut workspace_target
                    && target.changed().await.is_ok() {
                    return target.borrow_and_update().clone();
                }
                std::future::pending().await
            } => emit(NativeEvent {
                kind: "workspace_target".into(), session_id: id.clone(),
                text: crate::workspace::target(target).to_string(), ..Default::default()
            }),
            frame = async {
                tokio::select! {
                    biased;
                    _ = session.wait_closed() => None,
                    frame = presentation.recv() => frame,
                }
            } => {
                let Some(frame) = frame else {
                    if !session.connection_lost() { break; }
                    // The numbers that windows of an application go by end with the connection. A
                    // phone has none of these windows: its one picture goes back to the desktop.
                    let phone = cfg!(any(target_os = "android", target_os = "ios"));
                    let Some(reconnect) = reconnect.as_ref().filter(|target| target.unattended && (phone || app_view_display.is_none())) else { break; };
                    match_jobs.clear();
                    match_transition = None;
                    match_source = None;
                    match_gate.finish(match_gate.current());
                    keys.clear();
                    buttons.clear();
                    let mut options = reconnect.options.clone();
                    options.view_only = view_only;
                    options.mac_shortcut_mapping = session.mac_shortcut_mapping();
                    options.input_method_mode = session.input_method_mode();
                    options.preferred_video_codec = session.preferred_video_codec();
                    emit(NativeEvent { kind: "reconnect_authenticating".into(), session_id: id.clone(), ..Default::default() });
                    match wait_for_reconnect!(reconnect.desk.reconnect_lost_session(&session, &reconnect.target, options)) {
                        Some(Ok(next)) => { replacement = Some((next, None)); continue; }
                        Some(Err(error)) => {
                            tracing::debug!(%error, "could not reopen the lost viewer session");
                            if let kd_sdk::Error::SessionNotResumable { reason: ended, disconnected_by: by } = error {
                                reason = ended.into();
                                disconnected_by = by;
                            }
                        }
                        None => {},
                    }
                    break;
                };
                #[cfg(target_os = "windows")]
                textures.observe_decoder(&frame);
                if match_gate.blocked.get() && match_display.is_none() {
                    if let Some(transition) = &mut match_transition {
                        transition.present(frame, &output, &textures, &match_gate);
                    }
                } else if !match_gate.blocked.get() {
                    textures.reconcile(&session, &presentation, &id, match_gate.current()).await;
                    if !textures.enabled || frame.display_id >= 1 << 40 {
                        output.present(frame);
                    }
                }
                if textures.enabled && !match_gate.blocked.get() { textures.present(&output, Some(active_display)); }
            }
            () = textures.present_next(&output, (!match_gate.blocked.get()).then_some(active_display), match_display),
                if textures.enabled && (!match_gate.blocked.get() || match_transition.as_ref().is_some_and(|transition| transition.previous.is_some())) => {}
            Ok(()) = texture_changes.changed(), if !match_gate.blocked.get() => {
                textures.publish(&id, match_gate.current());
            }
            _ = tick.tick() => {
                #[cfg(target_os = "windows")]
                textures.log_gpu_resources(&id, Some(&output));
                emit_health(&id, session.link_status(), session.host_input_status(), session.macos_screen_locked());
                let inventory = session.displays().now_or_never().and_then(Result::ok).map(displays);
                let stats = session.statistics();
                let metrics = output.presentation();
                let display_fps = session.app_view_display_fps();
                emit(NativeEvent { kind: "stats".into(), session_id: id.clone(), displays: inventory,
                    text: serde_json::json!({
                        "first_frame_events": true,
                        "display_fps": display_fps,
                        "display_frame_sizes": stats.display_frame_sizes,
                    }).to_string(),
                    stats: Some(StatsInfo {
                    fps: stats.fps, bitrate_kbps: stats.bitrate_bps / 1000, rtt_ms: stats.rtt_ms, decode_ms: metrics.decode_ms,
                    codec: stats.codec.clone(),
                    submitted_frames: metrics.frames, conversion_ms: metrics.conversion_ms, submit_ms: metrics.submit_ms,
                    path: Some(stats.path.as_str().into()), direct_route: stats.path.direct_route().map(|route| route.as_str().into()),
                    bytes_sent: Some(stats.bytes_sent), bytes_received: Some(stats.bytes_received),
                }), ..Default::default() });
                let elapsed = last_log.elapsed();
                if elapsed >= Duration::from_secs(2) {
                    let diagnostics = session.take_diagnostics();
                    let diagnostics = diagnostics.as_ref();
                    if !textures.enabled || !textures.log_presentation(&id, elapsed, &stats, diagnostics) {
                        output.log_presentation(&id, None, elapsed, &stats, diagnostics);
                    }
                    last_log = Instant::now();
                }
            }
        }
    }
    drop(commands);
    drop(mouse_route);
    drop(display_requests);
    drop(match_jobs);
    drop(match_transition);
    match_gate.begin(0);
    if close_reply.is_some() {
        reason = "local".into();
    } else if reason == "remote" {
        reason = session.close_reason().unwrap_or("remote").into();
    }
    let link_lost = async {
        while session.link_status().health != kd_sdk::LinkHealth::Reconnecting {
            if let Err(tokio::sync::broadcast::error::RecvError::Closed) =
                session_events.recv().await
            {
                break;
            }
        }
    };
    tokio::select! {
        biased;
        () = link_lost => {},
        _ = release(&session, &mut keys, &mut buttons) => {},
    }
    let result = Rc::get_mut(&mut session)
        .expect("exclusive viewer during close")
        .close()
        .await
        .map_err(BridgeError::from);
    if app_view_display.is_some() {
        let mut state = app_view.borrow().clone();
        state.display = None;
        state.key_mapping = None;
        if state.end_reason == kd_sdk::AppViewEndReason::Unspecified {
            state.end_reason = kd_sdk::AppViewEndReason::Disconnected;
        }
        for view in state.views.values_mut() {
            if view.display.take().is_some() {
                view.key_mapping = None;
                view.end_reason = kd_sdk::AppViewEndReason::Disconnected;
            }
        }
        display_controls::emit_app_view(&id, &state, Vec::new());
    }
    if !app_icons_sent.is_empty() {
        display_controls::emit_app_view_window_lists(
            &id,
            &Default::default(),
            &mut app_icons_sent,
            Vec::new(),
            app_view.borrow().multi_supported,
        );
    }
    if reason != "local"
        && let Err(error) = &result
        && error.code == "video_decode"
    {
        tracing::info!(target: "kd_codec", reason = %error.message, "video decoding ended the session");
        reason = error.code.clone();
    }
    if matches!(reason.as_str(), "remote" | "network")
        && let Some(ended) = session.close_reason()
    {
        reason = ended.into();
    }
    let disconnected_by = disconnected_by.or_else(|| session.disconnected_by());
    assistance = assistance::State::default();
    assistance.emit(&id);
    textures.clear().await;
    output.close().await;
    #[cfg(target_os = "windows")]
    {
        drop(presentation);
        drop(session);
        textures.log_gpu_resources(&id, None);
    }
    textures.log_resources(&id, false);
    sessions.borrow_mut().remove(&id);
    features.borrow_mut().remove(&id);
    emit(NativeEvent {
        kind: "closed".into(),
        session_id: id,
        text: end_text(&reason, disconnected_by),
        ..Default::default()
    });
    closes.close();
    if let Some(reply) = close_reply {
        let _ = reply.send(result.clone());
    }
    while let Some(reply) = closes.recv().await {
        let _ = reply.send(result.clone());
    }
}

/// The end reason, as JSON with the controller's name when another controller ended the session.
pub(crate) fn end_text(reason: &str, disconnected_by: Option<String>) -> String {
    match disconnected_by {
        Some(by) => serde_json::json!({"reason": reason, "disconnected_by": by}).to_string(),
        None => reason.into(),
    }
}

async fn release(
    session: &kd_sdk::RemoteSession,
    keys: &mut BTreeSet<String>,
    buttons: &mut BTreeSet<u32>,
) -> Result<(), BridgeError> {
    for code in std::mem::take(keys) {
        session
            .send_input(kd_sdk::InputEvent::Key { code, down: false })
            .await?;
    }
    for code in std::mem::take(buttons) {
        session
            .send_input(kd_sdk::InputEvent::MouseButton {
                button: button(code)?,
                down: false,
            })
            .await?;
    }
    Ok(())
}
fn button(code: u32) -> Result<kd_sdk::MouseButtonKind, BridgeError> {
    match code {
        0 => Ok(kd_sdk::MouseButtonKind::Left),
        1 => Ok(kd_sdk::MouseButtonKind::Right),
        2 => Ok(kd_sdk::MouseButtonKind::Middle),
        3 => Ok(kd_sdk::MouseButtonKind::Back),
        4 => Ok(kd_sdk::MouseButtonKind::Forward),
        _ => Err(BridgeError::new("invalid_argument", "Invalid mouse button")),
    }
}

// The state watch can report an application end before its queued events are read.
fn app_view_event_is_current(state: &kd_sdk::AppViewState, app_view_id: u64) -> bool {
    if state.multi_supported {
        state
            .views
            .get(&app_view_id)
            .is_some_and(|view| view.display.is_some())
    } else {
        state.display.is_some()
    }
}

fn app_view_pointer(
    stream_id: u64,
    x: i32,
    y: i32,
    event: display_controls::WindowPointer,
) -> Result<kd_sdk::AppViewPointer, BridgeError> {
    use display_controls::WindowPointer;
    use kd_sdk::AppViewPointerAction as Action;
    let invalid_scroll = || BridgeError::new("invalid_argument", "Invalid window scroll event");
    let action = match event {
        WindowPointer::Move => None,
        WindowPointer::Button { button: code, down } => Some(Action::Button(kd_sdk::MouseButton {
            button: button(code)? as i32,
            state: if down {
                kd_sdk::KeyState::Down
            } else {
                kd_sdk::KeyState::Up
            } as i32,
        })),
        WindowPointer::Wheel {
            dx,
            dy,
            pixels,
            phase,
            momentum,
        } => {
            let phase = phase
                .map(kd_sdk::ScrollPhase::try_from)
                .transpose()
                .map_err(|_| invalid_scroll())?;
            let momentum = momentum
                .map(kd_sdk::MomentumPhase::try_from)
                .transpose()
                .map_err(|_| invalid_scroll())?;
            Some(Action::Wheel(kd_sdk::MouseWheel {
                delta_x: dx,
                delta_y: dy,
                unit: if pixels {
                    kd_sdk::WheelUnit::Pixel
                } else {
                    kd_sdk::WheelUnit::Line
                } as i32,
                phase: phase.map(|value| value as i32),
                momentum: momentum.map(|value| value as i32),
            }))
        }
    };
    Ok(kd_sdk::AppViewPointer {
        position: Some(kd_sdk::MouseMove {
            display_id: stream_id,
            x,
            y,
        }),
        action,
    })
}
async fn execute(
    session: &kd_sdk::RemoteSession,
    command: SessionCommand,
    display: &mut u64,
    keys: &mut BTreeSet<String>,
    buttons: &mut BTreeSet<u32>,
    view_only: &mut bool,
) -> Result<(), BridgeError> {
    if command.kind == "release" {
        return release(session, keys, buttons).await;
    }
    if command.kind == "view_only" {
        release(session, keys, buttons).await?;
        session.set_view_only(command.down).await?;
        *view_only = command.down;
        return Ok(());
    }
    if command.kind == "mac_shortcut_mapping" {
        if session.mac_shortcut_mapping() != command.down {
            session.set_mac_shortcut_mapping(command.down).await?;
            keys.clear();
            buttons.clear();
        }
        return Ok(());
    }
    if command.kind == "input_method_mode" {
        session
            .set_input_method_mode(if command.down {
                kd_sdk::InputMethodMode::Remote
            } else {
                kd_sdk::InputMethodMode::Local
            })
            .await?;
        return Ok(());
    }
    if command.kind == "switch_input_source" {
        session.switch_remote_input_source().await?;
        return Ok(());
    }
    if let Some(input) = controller_input(&command, *display, keys, buttons)? {
        if !*view_only {
            session.send_input(input).await?;
        }
        return Ok(());
    }
    match command.kind.as_str() {
        "chat" => {
            session.send_chat(command.text).await?;
        }
        "display" => {
            let id = command
                .text
                .parse()
                .map_err(|_| BridgeError::new("invalid_argument", "Invalid display ID"))?;
            release(session, keys, buttons).await?;
            session.select_display(id).await?;
            *display = session
                .subscribed_displays()
                .first()
                .copied()
                .unwrap_or_default();
        }
        "quality" => {
            let (preset, fps, bitrate) = match command.text.as_str() {
                "auto" => (kd_sdk::QualityPreset::Unspecified, 0, 0),
                "speed" => (kd_sdk::QualityPreset::Low, 0, 0),
                "balanced" => (kd_sdk::QualityPreset::Balanced, 0, 0),
                "quality" => (kd_sdk::QualityPreset::High, 0, 0),
                "custom"
                    if (1.0..=240.0).contains(&command.x)
                        && (1.0..=100000.0).contains(&command.y) =>
                {
                    (
                        kd_sdk::QualityPreset::Unspecified,
                        command.x as u32,
                        command.y as u64 * 1000,
                    )
                }
                _ => {
                    return Err(BridgeError::new(
                        "invalid_argument",
                        "Invalid quality preset",
                    ));
                }
            };
            session
                .request_quality(kd_sdk::QualityRequest {
                    preset: preset as i32,
                    target_fps: fps,
                    max_bitrate_bps: bitrate,
                    automatic: command.text == "auto",
                    game_mode: false,
                })
                .await?;
        }
        _ => return Err(BridgeError::unsupported(&command.kind)),
    }
    Ok(())
}

fn controller_input(
    command: &SessionCommand,
    display: u64,
    keys: &mut BTreeSet<String>,
    buttons: &mut BTreeSet<u32>,
) -> Result<Option<kd_sdk::InputEvent>, BridgeError> {
    use kd_sdk::InputEvent;
    let input = match command.kind.as_str() {
        "move" => {
            if !command.x.is_finite() || !command.y.is_finite() {
                return Err(BridgeError::new(
                    "invalid_argument",
                    "Non-finite pointer position",
                ));
            }
            Some(InputEvent::MouseMove {
                display_id: command.text.parse().unwrap_or(display),
                x: command.x.round() as i32,
                y: command.y.round() as i32,
            })
        }
        "button" => {
            let button = button(command.code)?;
            if command.down {
                buttons.insert(command.code);
            } else {
                buttons.remove(&command.code);
            }
            Some(InputEvent::MouseButton {
                button,
                down: command.down,
            })
        }
        "wheel" => {
            if !command.x.is_finite() || !command.y.is_finite() {
                return Err(BridgeError::new(
                    "invalid_argument",
                    "Non-finite wheel delta",
                ));
            }
            let dx = command.x;
            let dy = command.y;
            if command.down && (command.scroll_phase.is_some() || command.momentum_phase.is_some())
            {
                let phase = command
                    .scroll_phase
                    .map(kd_sdk::ScrollPhase::try_from)
                    .transpose()
                    .map_err(|_| BridgeError::new("invalid_argument", "Unknown scroll phase"))?;
                let momentum = command
                    .momentum_phase
                    .map(kd_sdk::MomentumPhase::try_from)
                    .transpose()
                    .map_err(|_| BridgeError::new("invalid_argument", "Unknown momentum phase"))?;
                Some(InputEvent::Scroll {
                    dx,
                    dy,
                    phase,
                    momentum,
                })
            } else {
                Some(InputEvent::Wheel {
                    dx,
                    dy,
                    unit: if command.down {
                        kd_sdk::WheelUnit::Pixel
                    } else {
                        kd_sdk::WheelUnit::Line
                    },
                })
            }
        }
        "key" => {
            let code = kd_sdk::physical_key_from_hid(command.code)
                .ok_or_else(|| BridgeError::new("unsupported", "Unassigned physical key"))?
                .to_owned();
            if command.down {
                keys.insert(code.clone());
            } else {
                keys.remove(&code);
            }
            Some(InputEvent::Key {
                code,
                down: command.down,
            })
        }
        "text" => Some(InputEvent::Text(command.text.clone())),
        _ => None,
    };
    Ok(input)
}

fn emit_input_source(id: &str, source: Option<&kd_sdk::InputSource>) {
    emit(NativeEvent {
        kind: "input_source".into(),
        session_id: id.into(),
        text: source.map_or_else(
            || "null".into(),
            |source| {
                serde_json::json!({
                    "id": source.id,
                    "localized_name": source.localized_name,
                    "ascii_capable": source.ascii_capable,
                })
                .to_string()
            },
        ),
        ..Default::default()
    });
}

fn emit_health(
    id: &str,
    link: kd_sdk::LinkStatus,
    input: kd_sdk::HostInputIssue,
    macos_screen_locked: Option<bool>,
) {
    emit(NativeEvent {
        kind: "health".into(),
        session_id: id.into(),
        text: serde_json::json!({
            "link": match link.health {
                kd_sdk::LinkHealth::Good => "good",
                kd_sdk::LinkHealth::Stalled => "stalled",
                kd_sdk::LinkHealth::Reconnecting => "reconnecting",
            },
            "attempt": link.attempt,
            "input": match input {
                kd_sdk::HostInputIssue::Ok => "ok",
                kd_sdk::HostInputIssue::AccessibilityMissing => "accessibilityMissing",
                kd_sdk::HostInputIssue::SecureDesktop => "secureDesktop",
                kd_sdk::HostInputIssue::ElevatedWindow => "elevatedWindow",
                kd_sdk::HostInputIssue::InjectionFailed => "injectionFailed",
            },
            "macosScreenLocked": macos_screen_locked,
        })
        .to_string(),
        ..Default::default()
    });
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::{AtomicBool, AtomicU64, AtomicUsize, Ordering};

    #[test]
    fn queued_app_events_require_their_own_view_to_still_be_open() {
        let display = kd_sdk::AppViewDisplay {
            app_view_id: 2,
            id: 4,
            width: 640,
            height: 480,
            hi_dpi: false,
            app_name: "Example".into(),
            seamless: false,
        };
        let state = kd_sdk::AppViewState {
            multi_supported: true,
            display: Some(display.clone()),
            views: [
                (1, Default::default()),
                (
                    2,
                    kd_sdk::AppViewInstanceState {
                        display: Some(display),
                        ..Default::default()
                    },
                ),
            ]
            .into(),
            ..Default::default()
        };
        assert!(!app_view_event_is_current(&state, 1));
        assert!(app_view_event_is_current(&state, 2));
        assert!(!app_view_event_is_current(&state, 3));
    }

    #[test]
    fn a_session_that_cannot_be_reopened_tells_who_disconnected_it() {
        use kd_sdk::unstable_internal::internal::{
            kd_proto::v1::{Close, CloseReason},
            kd_session,
        };
        for (reason, by, expected) in [
            (
                CloseReason::DisconnectedByHost,
                Some("Laptop"),
                "disconnected_by_participant",
            ),
            (
                CloseReason::DisconnectedByHost,
                None,
                "disconnected_by_host",
            ),
            (CloseReason::Unspecified, None, "peer_session_lost"),
        ] {
            let error = kd_session::Error::SessionNotResumable(Close {
                reason: reason as i32,
                disconnected_by: by.map(Into::into),
            });
            let kd_sdk::Error::SessionNotResumable {
                reason,
                disconnected_by,
            } = error.into()
            else {
                panic!("expected a refusal");
            };
            assert_eq!((reason, disconnected_by.as_deref()), (expected, by));
        }
    }

    #[test]
    fn match_window_event_carries_the_negotiated_multi_display_flag() {
        for multi_display in [true, false] {
            display_controls::emit_match_window(
                "session-one",
                kd_sdk::MatchWindowState {
                    supported: true,
                    multi_display,
                    availability: kd_sdk::VirtualDisplayStatus::Success,
                    display: None,
                    failure: None,
                    occupant_participant_id: None,
                    taken_over_by_participant_id: None,
                    restored_locally: false,
                },
            );
            let event = TEST_EVENTS.with(|events| events.borrow_mut().pop().unwrap());
            assert_eq!(event.kind, "match_window");
            assert_eq!(event.session_id, "session-one");
            let state: serde_json::Value = serde_json::from_str(&event.text).unwrap();
            assert_eq!(state["multi_display"], multi_display);
        }
    }

    #[test]
    fn app_view_json_contract_reports_display_ownership_and_end_reason() {
        let first = r#"{"kind":"start_app_view","app_id":7,"size":{"width":1920,"height":1080,"hi_dpi":false,"max_width":2560,"max_height":1440}}"#;
        assert!(matches!(
            display_controls::request(first),
            Some(Ok(display_controls::Request::StartAppView {
                app_id: 7,
                ..
            }))
        ));
        assert!(
            display_controls::request(r#"{"kind":"start_app_view","app_id":7}"#)
                .unwrap()
                .is_err()
        );
        let display = kd_sdk::AppViewDisplay {
            app_view_id: 0,
            id: 3,
            width: 1920,
            height: 1080,
            hi_dpi: false,
            app_name: "Browser".into(),
            seamless: false,
        };
        display_controls::emit_host_app_view("session-one".into(), Some(display));
        let event = TEST_EVENTS.with(|events| events.borrow_mut().pop().unwrap());
        assert_eq!(event.kind, "host_app_view");
        assert_eq!(event.session_id, "session-one");
        let host: serde_json::Value = serde_json::from_str(&event.text).unwrap();
        assert_eq!(host["id"], 3);
        assert_eq!(host["app_name"], "Browser");

        display_controls::emit_app_view(
            "session-one",
            &kd_sdk::AppViewState {
                supported: true,
                availability: kd_sdk::AppViewStatus::Occupied,
                occupant_participant_id: Some(5),
                taken_over_by_participant_id: Some(5),
                end_reason: kd_sdk::AppViewEndReason::TakenOver,
                ..Default::default()
            },
            vec![1],
        );
        let event = TEST_EVENTS.with(|events| events.borrow_mut().pop().unwrap());
        assert_eq!(event.kind, "app_view");
        let state: serde_json::Value = serde_json::from_str(&event.text).unwrap();
        assert!(state["display"].is_null());
        assert_eq!(state["unavailable_code"], "app_view_occupied");
        assert_eq!(state["taken_over_by_participant_id"], 5);
        assert_eq!(state["end_reason"], "taken_over");
        assert_eq!(state["subscribed_display_ids"], serde_json::json!([1]));
        assert_eq!(
            BridgeError::from(kd_sdk::Error::AppView(
                kd_sdk::AppViewStatus::ScreenRecordingDenied
            ))
            .code,
            "app_view_screen_recording_denied"
        );
    }

    #[test]
    fn seamless_window_json_reports_atomic_input_crop_and_icon_once() {
        use display_controls::Request;
        let start = r#"{"kind":"start_app_view","app_id":7,"seamless":true,"size":{"width":1920,"height":1080,"hi_dpi":false,"max_width":2560,"max_height":1440}}"#;
        assert!(matches!(
            display_controls::request(start),
            Some(Ok(Request::StartAppView { seamless: true, .. }))
        ));
        let pointer = r#"{"kind":"send_app_view_pointer","stream_id":6,"x":-14,"y":21,"event":{"kind":"button","button":0,"down":true}}"#;
        let Some(Ok(Request::SendAppViewPointer {
            stream_id,
            x,
            y,
            event,
            window_id,
        })) = display_controls::request(pointer)
        else {
            panic!("expected a window pointer");
        };
        assert_eq!(window_id, None);
        let pointer = app_view_pointer(stream_id, x, y, event).unwrap();
        assert_eq!(
            pointer.position.unwrap(),
            kd_sdk::MouseMove {
                display_id: 6,
                x: -14,
                y: 21
            }
        );
        assert!(
            matches!(pointer.action, Some(kd_sdk::AppViewPointerAction::Button(button))
            if button.button() == kd_sdk::MouseButtonKind::Left && button.state() == kd_sdk::KeyState::Down)
        );

        let snapshot = kd_sdk::AppViewWindows {
            display_id: 3,
            windows: vec![kd_sdk::AppViewWindow {
                window_id: 12,
                kind: kd_sdk::AppViewWindowKind::Normal as i32,
                stream_id: Some(6),
                capture_x_px: -14,
                capture_width_px: 820,
                title_bar: Some(kd_sdk::AppViewWindowRect {
                    width: 400.0,
                    height: 28.0,
                    ..Default::default()
                }),
                window_buttons: Some(kd_sdk::AppViewWindowRect {
                    x: 8.0,
                    y: 5.0,
                    width: 58.0,
                    height: 14.0,
                }),
                ..Default::default()
            }],
            icon_png: vec![137, 80, 78, 71],
            ..Default::default()
        };
        let windows = std::collections::BTreeMap::from([(0, snapshot)]);
        let mut sent = BTreeSet::new();
        for first in [true, false] {
            display_controls::emit_app_view_window_lists(
                "session-one",
                &windows,
                &mut sent,
                vec![1, 6],
                false,
            );
            let native = TEST_EVENTS.with(|events| events.borrow_mut().pop().unwrap());
            assert_eq!(native.kind, "app_view_windows");
            let json: serde_json::Value = serde_json::from_str(&native.text).unwrap();
            assert_eq!(json["windows"][0]["kind"], "normal");
            assert_eq!(json["windows"][0]["capture_x_px"], -14);
            assert_eq!(json["windows"][0]["stream_id"], 6);
            assert_eq!(json["windows"][0]["title_bar"]["height"], 28.0);
            assert_eq!(json["windows"][0]["window_buttons"]["x"], 8.0);
            assert_eq!(json.get("icon_png").is_some(), first);
        }
    }

    #[test]
    fn app_view_notification_and_badge_keep_the_session_and_json_fields() {
        use serde_json::json;
        display_controls::emit_app_view_notification(
            "session-one",
            kd_sdk::AppViewNotification {
                app_view_id: 0,
                app_name: "Example".into(),
                title: "消息".into(),
                body: "First line\nSecond line".into(),
                timestamp_ms: 1_800_000_000_000,
                sequence: 2,
            },
        );
        let event = TEST_EVENTS.with(|events| events.borrow_mut().pop().unwrap());
        assert_eq!(event.kind, "app_view_notification");
        assert_eq!(event.session_id, "session-one");
        assert_eq!(
            serde_json::from_str::<serde_json::Value>(&event.text).unwrap(),
            json!({
                "app_name": "Example", "title": "消息", "body": "First line\nSecond line",
                "timestamp_ms": 1_800_000_000_000u64, "sequence": 2, "app_view_id": 0,
            })
        );
        for text in ["7", ""] {
            display_controls::emit_app_view_badge(
                "session-one",
                kd_sdk::AppViewBadge {
                    text: text.into(),
                    app_view_id: 12,
                },
            );
            let event = TEST_EVENTS.with(|events| events.borrow_mut().pop().unwrap());
            assert_eq!(event.kind, "app_view_badge");
            assert_eq!(event.session_id, "session-one");
            assert_eq!(
                serde_json::from_str::<serde_json::Value>(&event.text).unwrap(),
                json!({"text": text, "app_view_id": 12})
            );
        }
    }

    #[test]
    fn app_view_focus_mapping_and_notice_use_the_feature_json_contract() {
        use display_controls::Request;
        use kd_sdk::{AppViewKeyMapping, AppViewNotice, AppViewNoticeKind};

        for (json, id) in [
            (
                r#"{"kind":"focus_app_view_display","display_id":3}"#,
                Some(3),
            ),
            (
                r#"{"kind":"focus_app_view_display","display_id":null}"#,
                None,
            ),
        ] {
            assert!(
                matches!(display_controls::request(json), Some(Ok(Request::FocusAppViewDisplay { display_id })) if display_id == id)
            );
        }
        assert!(matches!(
            display_controls::request(r#"{"kind":"set_app_view_key_mapping","enabled":false}"#),
            Some(Ok(Request::SetAppViewKeyMapping {
                enabled: false,
                app_view_id: None
            }))
        ));
        assert!(
            display_controls::request(r#"{"kind":"set_app_view_key_mapping"}"#)
                .unwrap()
                .is_err()
        );

        let mapping = AppViewKeyMapping {
            applies: true,
            enabled: false,
            default: true,
        };
        let response: serde_json::Value =
            serde_json::from_str(&display_controls::app_view_key_mapping_result(mapping)).unwrap();
        assert_eq!(
            response,
            serde_json::json!({"enabled": false, "default": true, "applies": true})
        );
        let state = kd_sdk::AppViewState {
            key_mapping: Some(mapping),
            ..Default::default()
        };
        display_controls::emit_app_view_notice(
            "session-one",
            &state,
            vec![1, 3],
            Some(AppViewNotice {
                app_view_id: 17,
                kind: AppViewNoticeKind::SystemWindow,
                app_name: "Browser".into(),
                owner: "SecurityAgent".into(),
                seq: 12,
                display_id: Some(1),
            }),
        );
        let event = TEST_EVENTS.with(|events| events.borrow_mut().pop().unwrap());
        assert_eq!(event.kind, "app_view");
        let json: serde_json::Value = serde_json::from_str(&event.text).unwrap();
        assert_eq!(
            json["key_mapping"],
            serde_json::json!({"applies": true, "enabled": false, "default": true})
        );
        assert_eq!(
            json["notice"],
            serde_json::json!({"kind":"system_window","app_name":"Browser","owner":"SecurityAgent","seq":12,"display_id":1,"app_view_id":17})
        );
        display_controls::emit_app_view("session-one", &state, vec![1, 3]);
        let event = TEST_EVENTS.with(|events| events.borrow_mut().pop().unwrap());
        let json: serde_json::Value = serde_json::from_str(&event.text).unwrap();
        assert!(json["notice"].is_null());
    }

    #[test]
    fn runtime_watchdog_reports_stall_and_recovery_once() {
        use std::io::{self, Write};

        #[derive(Clone, Default)]
        struct Log(Arc<Mutex<Vec<u8>>>);
        impl Write for Log {
            fn write(&mut self, bytes: &[u8]) -> io::Result<usize> {
                self.0.lock().unwrap().write(bytes)
            }
            fn flush(&mut self) -> io::Result<()> {
                Ok(())
            }
        }

        let log = Log::default();
        let writer = log.clone();
        let subscriber = tracing_subscriber::fmt()
            .without_time()
            .with_ansi(false)
            .with_target(false)
            .with_writer(move || writer.clone())
            .finish();
        tracing::subscriber::with_default(subscriber, || {
            let mut stalled = false;
            for idle_ms in [0, 10_000, 10_001, 11_000, 40, 1_000] {
                kd_sdk::unstable_internal::internal::check_runtime_heartbeat(
                    &mut stalled,
                    Duration::from_millis(idle_ms),
                );
            }
        });
        let bytes = log.0.lock().unwrap();
        let lines: Vec<_> = std::str::from_utf8(&bytes).unwrap().lines().collect();
        assert_eq!(lines.len(), 2, "{lines:?}");
        assert!(lines[0].contains("ERROR native runtime heartbeat stalled"));
        assert!(lines[0].contains("idle_ms=10001"));
        assert!(lines[1].contains("INFO native runtime heartbeat resumed"));
    }

    static SUBMITTED: AtomicUsize = AtomicUsize::new(0);
    static UNREGISTERED: AtomicUsize = AtomicUsize::new(0);
    static HASH: AtomicU64 = AtomicU64::new(0);
    static CHANGED: AtomicBool = AtomicBool::new(false);
    static NEXT_TEXTURE: AtomicU64 = AtomicU64::new(7);
    static REGISTERED_TEXTURES: std::sync::Mutex<BTreeSet<i64>> =
        std::sync::Mutex::new(BTreeSet::new());
    static EXHAUSTED_TEXTURE: AtomicU64 = AtomicU64::new(0);
    static CAMERA_SUBMITTED: AtomicUsize = AtomicUsize::new(0);
    static CAMERA_UNREGISTERED: AtomicBool = AtomicBool::new(false);

    static SECOND_DISPLAY_SUBMITTED: AtomicUsize = AtomicUsize::new(0);
    static SECOND_DISPLAY_UNREGISTERED: AtomicBool = AtomicBool::new(false);
    static SECOND_DISPLAY_ATTEMPTS: AtomicUsize = AtomicUsize::new(0);
    static ACCEPT_SECOND_DISPLAY: AtomicBool = AtomicBool::new(false);
    static ACCEPT_MAIN_DISPLAY: AtomicBool = AtomicBool::new(true);
    static MAIN_DISPLAY_ATTEMPTS: AtomicUsize = AtomicUsize::new(0);
    static MAIN_DISPLAY_GEOMETRY: AtomicU64 = AtomicU64::new(0);
    static ACCEPT_DISPLAY_TEXTURES: AtomicBool = AtomicBool::new(true);

    use kd_sdk::unstable_internal::internal::kd_capture as capture;

    const MATCH_SCREEN: &str = "Synthetic matched display";
    const REPLACEMENT_SCREEN: &str = "Synthetic replacement display";

    struct MatchPattern {
        physical: Box<dyn capture::Capturer>,
        resized: Arc<AtomicBool>,
        worker: Option<(std::sync::mpsc::Sender<()>, std::thread::JoinHandle<()>)>,
    }

    impl MatchPattern {
        fn new(resized: Arc<AtomicBool>) -> Self {
            Self {
                physical: kd_sdk::unstable_internal::two_display_pattern_resources()
                    .unwrap()
                    .capturer,
                resized,
                worker: None,
            }
        }

        fn size(&self, id: &str) -> Option<(u32, u32)> {
            match id {
                MATCH_SCREEN if self.resized.load(Ordering::Relaxed) => Some((352, 192)),
                MATCH_SCREEN => Some((320, 180)),
                REPLACEMENT_SCREEN => Some((384, 240)),
                _ => None,
            }
        }
    }

    impl capture::Capturer for MatchPattern {
        fn displays(&self) -> capture::Result<Vec<capture::DisplayInfo>> {
            let mut displays = self.physical.displays()?;
            for name in [MATCH_SCREEN, REPLACEMENT_SCREEN] {
                let (width, height) = self.size(name).unwrap();
                displays.push(capture::DisplayInfo {
                    id: name.into(),
                    name: name.into(),
                    width,
                    height,
                    is_primary: false,
                    is_virtual: true,
                    ..displays[0].clone()
                });
            }
            Ok(displays)
        }

        fn display_capture_factory(&self) -> Option<capture::DisplayCaptureFactory> {
            let resized = self.resized.clone();
            Some(Box::new(move || Box::new(Self::new(resized))))
        }

        fn independent_display_capturer(&self) -> Option<Box<dyn capture::Capturer>> {
            Some(Box::new(Self::new(self.resized.clone())))
        }

        fn start(
            &mut self,
            id: &str,
            options: capture::CaptureOptions,
        ) -> capture::Result<capture::FrameReceiver> {
            self.stop()?;
            let Some((width, height)) = self.size(id) else {
                return self.physical.start(id, options);
            };
            let (frames, received) = capture::frame_channel();
            let (stop, stopped) = std::sync::mpsc::channel();
            let worker = std::thread::spawn(move || {
                let interval = Duration::from_secs_f64(1.0 / f64::from(options.target_fps));
                for tone in [32, 96].into_iter().cycle() {
                    let pixels = capture::Frame {
                        width,
                        height,
                        stride: width as usize * 4,
                        format: capture::PixelFormat::Bgra,
                        data: [tone, tone, tone, 255]
                            .repeat(width as usize * height as usize)
                            .into(),
                        timestamp: Instant::now(),
                        dirty_rects: None,
                    };
                    if !frames.send(pixels)
                        || !matches!(
                            stopped.recv_timeout(interval),
                            Err(std::sync::mpsc::RecvTimeoutError::Timeout)
                        )
                    {
                        break;
                    }
                }
            });
            self.worker = Some((stop, worker));
            Ok(received)
        }

        fn stop(&mut self) -> capture::Result<()> {
            if let Some((stop, worker)) = self.worker.take() {
                let _ = stop.send(());
                worker.join().unwrap();
            }
            self.physical.stop()
        }
    }

    #[derive(Default)]
    struct RestartSystem(AtomicUsize);
    struct Guard;
    impl kd_sdk::PrivacyGuard for Guard {}
    impl kd_sdk::SystemBackend for RestartSystem {
        fn power(&self, action: kd_sdk::PowerAction) -> kd_assist::Result<()> {
            assert_eq!(action, kd_sdk::PowerAction::Restart);
            self.0.fetch_add(1, Ordering::SeqCst);
            Ok(())
        }
        fn privacy(&self, _: bool) -> kd_assist::Result<Box<dyn kd_sdk::PrivacyGuard>> {
            Ok(Box::new(Guard))
        }
        fn macs(&self) -> kd_assist::Result<Vec<[u8; 6]>> {
            Ok(vec![])
        }
    }

    /// A tone on the host, and on the viewer the number of frames played and the last peak.
    #[derive(Default)]
    struct Tone(Arc<(AtomicU64, AtomicU64)>);
    impl kd_sdk::AudioBackend for Tone {
        fn capture(&self) -> kd_assist::Result<kd_sdk::AudioCapture> {
            let (frames, receiver) = mpsc::channel(3);
            std::thread::spawn(move || {
                let tone: Vec<f32> = (0..kd_assist::audio::FRAME_SAMPLES)
                    .map(|sample| (sample as f32 * 0.03).sin() * 0.4)
                    .collect();
                while frames.blocking_send(tone.clone()).is_ok() {
                    std::thread::sleep(Duration::from_millis(20));
                }
            });
            Ok(kd_sdk::AudioCapture::from_receiver(receiver))
        }
        fn playback(&self) -> kd_assist::Result<Box<dyn kd_sdk::Playback>> {
            Ok(Box::new(Self(self.0.clone())))
        }
    }
    impl kd_sdk::Playback for Tone {
        fn push(&self, samples: &[f32]) -> kd_assist::Result<()> {
            let peak = samples
                .iter()
                .fold(0_f32, |peak, sample| peak.max(sample.abs()));
            self.0.1.store((peak * 1000.0) as u64, Ordering::Relaxed);
            self.0.0.fetch_add(1, Ordering::Relaxed);
            Ok(())
        }
    }

    unsafe extern "C" fn register() -> i64 {
        let id = NEXT_TEXTURE.fetch_add(1, Ordering::Relaxed) as i64;
        assert!(REGISTERED_TEXTURES.lock().unwrap().insert(id));
        id
    }
    unsafe extern "C" fn submit(
        id: i64,
        bytes: *const u8,
        length: usize,
        width: u32,
        height: u32,
        stride: usize,
    ) -> bool {
        assert!(REGISTERED_TEXTURES.lock().unwrap().contains(&id));
        if EXHAUSTED_TEXTURE.load(Ordering::Relaxed) == id as u64 {
            return false;
        }
        assert_eq!(stride, width as usize * 4);
        assert_eq!(length, stride * height as usize);
        // SAFETY: the bridge retains the complete BGRA allocation for this call.
        let pixels = unsafe { std::slice::from_raw_parts(bytes, length) };
        assert!(pixels.chunks_exact(4).all(|pixel| pixel[3] == 255));
        if id == 10 {
            assert_eq!((width, height), (160, 90));
            SECOND_DISPLAY_ATTEMPTS.fetch_add(1, Ordering::Relaxed);
            if !ACCEPT_SECOND_DISPLAY.load(Ordering::Relaxed) {
                return false;
            }
            SECOND_DISPLAY_SUBMITTED.fetch_add(1, Ordering::Relaxed);
            return true;
        }
        if id == 9 {
            assert_eq!((width, height), (320, 180));
            return ACCEPT_DISPLAY_TEXTURES.load(Ordering::Relaxed);
        }
        if id > 10 {
            return ACCEPT_DISPLAY_TEXTURES.load(Ordering::Relaxed);
        }
        if id == 8 {
            assert_eq!((width, height), (320, 240));
            assert!(pixels[2] > pixels[0]);
            CAMERA_SUBMITTED.fetch_add(1, Ordering::Relaxed);
            return true;
        }
        assert_eq!(id, 7);
        assert!(matches!(
            (width, height),
            (320, 180) | (352, 192) | (384, 240)
        ));
        MAIN_DISPLAY_ATTEMPTS.fetch_add(1, Ordering::Relaxed);
        if !ACCEPT_MAIN_DISPLAY.load(Ordering::Relaxed) {
            return false;
        }
        let hash = pixels.iter().fold(0_u64, |hash, value| {
            hash.wrapping_mul(31).wrapping_add(u64::from(*value))
        });
        let previous = HASH.swap(hash, Ordering::Relaxed);
        if previous != 0 && previous != hash {
            CHANGED.store(true, Ordering::Relaxed);
        }
        MAIN_DISPLAY_GEOMETRY.store(
            (u64::from(width) << 32) | u64::from(height),
            Ordering::Relaxed,
        );
        SUBMITTED.fetch_add(1, Ordering::Relaxed);
        true
    }
    unsafe extern "C" fn unregister(id: i64) {
        assert!(REGISTERED_TEXTURES.lock().unwrap().remove(&id));
        if id == 10 {
            SECOND_DISPLAY_UNREGISTERED.store(true, Ordering::Relaxed);
            return;
        }
        if id == 9 {
            return;
        }
        if id > 10 {
            return;
        }
        if id == 8 {
            CAMERA_UNREGISTERED.store(true, Ordering::Relaxed);
            return;
        }
        assert_eq!(id, 7);
        UNREGISTERED.fetch_add(1, Ordering::Relaxed);
    }

    unsafe extern "C" fn test_texture_backend(id: i64, _: *mut u64) -> u32 {
        if EXHAUSTED_TEXTURE.load(Ordering::Relaxed) == id as u64 {
            2
        } else {
            0
        }
    }

    #[cfg(not(target_os = "windows"))]
    unsafe extern "C" fn test_dxgi_submit(
        _: i64,
        _: *const std::ffi::c_void,
        _: usize,
        _: u64,
        _: u32,
        _: u32,
        _: texture::SubmissionGuard,
    ) -> bool {
        false
    }
    #[cfg(target_os = "windows")]
    unsafe extern "C" fn test_dxgi_submit(
        _: i64,
        _: u64,
        _: u32,
        _: u32,
        _: texture::SubmissionGuard,
        lease: texture::DxgiLease,
    ) -> bool {
        // SAFETY: ownership of the input lease transfers even on rejection.
        unsafe { lease.finish(true) };
        false
    }
    fn command(kind: &str) -> SessionCommand {
        SessionCommand {
            kind: kind.into(),
            x: 0.0,
            y: 0.0,
            code: 0,
            down: false,
            text: String::new(),
            scroll_phase: None,
            momentum_phase: None,
        }
    }

    #[test]
    fn decoded_video_uses_native_callbacks_and_drains_before_unregister() {
        assert!(!unsafe { texture::kd_flutter_initialize(std::ptr::null()) });
        let callbacks = texture::TextureCallbacks {
            abi_version: 1,
            struct_size: std::mem::size_of::<texture::TextureCallbacks>(),
            register_texture: Some(register),
            submit_bgra: Some(submit),
            unregister_texture: Some(unregister),
        };
        // SAFETY: static callbacks and a readable table, lifecycle on this thread.
        assert!(unsafe { texture::kd_flutter_initialize(&callbacks) });
        let host_dir = tempfile::tempdir().unwrap();
        let viewer_dir = tempfile::tempdir().unwrap();
        kd_sdk::run(async {
            let system = Arc::new(RestartSystem::default());
            let speaker = Arc::new(Tone::default());
            let resized = Arc::new(AtomicBool::new(false));
            let host_node = KubeDesk::builder()
                .data_dir(host_dir.path())
                .server("")
                .listen("127.0.0.1:0".parse().unwrap())
                .build()
                .unwrap();
            let mut host = host_node
                .host_with_resources(
                    kd_sdk::HostOptions {
                        approval: kd_sdk::Approval::Auto,
                        pattern: true,
                        assistance: kd_sdk::AssistanceOptions {
                            system: system.clone(),
                            audio: Arc::new(Tone::default()),
                            camera: Some(Arc::new(kd_sdk::SyntheticCamera)),
                            ..Default::default()
                        },
                        ..Default::default()
                    },
                    Rc::new({
                        let resized = resized.clone();
                        move || {
                            let mut resources = kd_sdk::unstable_internal::pattern_resources()?;
                            resources.capturer = Box::new(MatchPattern::new(resized.clone()));
                            Ok(resources)
                        }
                    }),
                )
                .await
                .unwrap();
            let viewer = KubeDesk::builder()
                .data_dir(viewer_dir.path())
                .server("")
                .build()
                .unwrap();
            let sessions = Sessions::default();
            let features = FeatureRegistry::default();
            let mut options = connect_options(
                "native-test",
                None,
                "direct",
                false,
                false,
                String::new(),
                false,
                None,
            )
            .unwrap();
            options.audio = speaker.clone();
            let info = open_session(
                viewer,
                Target::Peer {
                    id: host_node.local_addr().unwrap().to_string(),
                    password: None,
                    remember_password: false,
                },
                options,
                sessions.clone(),
                features.clone(),
                viewer_dir.path().into(),
            )
            .await
            .unwrap();
            assert_eq!(info.texture_id, 7);
            let first_frames = |texture_id| {
                TEST_EVENTS.with(|events| {
                    events
                        .borrow()
                        .iter()
                        .filter(|event| {
                            event.kind == "first_frame" && event.session_id == info.session_id
                        })
                        .map(|event| {
                            serde_json::from_str::<serde_json::Value>(&event.text).unwrap()
                        })
                        .filter(|payload| payload["texture_id"] == texture_id)
                        .map(|payload| payload["display_id"].as_u64().unwrap())
                        .collect::<Vec<_>>()
                })
            };
            assert!(info.mac_shortcut_mapping);
            assert!(!info.remote_input_method);
            #[cfg(target_os = "macos")]
            assert_eq!(info.peer_platform.as_deref(), Some("macos"));
            let sender = sessions
                .borrow()
                .get(&info.session_id)
                .unwrap()
                .commands
                .clone();
            let mut key = command("key");
            key.code = 0x70004;
            key.down = true;
            for input in [key, command("release")] {
                let (reply, received) = oneshot::channel();
                sender.send((input, reply, 0)).await.unwrap();
                received.await.unwrap().unwrap();
            }
            tokio::time::timeout(Duration::from_secs(15), async {
                while SUBMITTED.load(Ordering::Relaxed) < 30 {
                    tokio::time::sleep(Duration::from_millis(20)).await;
                }
            })
            .await
            .unwrap();
            assert!(CHANGED.load(Ordering::Relaxed));
            assert_eq!(first_frames(7), [info.displays[0].id]);
            let remote = features.borrow()[&info.session_id]
                .handle()
                .camera()
                .unwrap();
            let local = host.camera(&info.session_id).unwrap();
            let mut consent = local.changes();
            remote.open(1).await.unwrap();
            let request = tokio::time::timeout(
                Duration::from_secs(5),
                consent.wait_for(|state| state.phase == kd_sdk::CameraPhase::AwaitingConsent),
            )
            .await
            .unwrap()
            .unwrap()
            .id;
            local.answer(request, true).unwrap();
            tokio::time::timeout(Duration::from_secs(5), async {
                while CAMERA_SUBMITTED.load(Ordering::Relaxed) == 0 {
                    tokio::time::sleep(Duration::from_millis(10)).await;
                }
            })
            .await
            .unwrap();
            assert!(
                TEST_EVENTS.with(|events| events.borrow().iter().any(|event| {
                    event.kind == "camera_state"
                        && serde_json::from_str::<serde_json::Value>(&event.text)
                            .is_ok_and(|state| state["texture_id"] == 8)
                }))
            );
            remote.close().await.unwrap();
            tokio::time::timeout(Duration::from_secs(5), async {
                while !CAMERA_UNREGISTERED.load(Ordering::Relaxed) {
                    tokio::time::sleep(Duration::from_millis(10)).await;
                }
            })
            .await
            .unwrap();
            assert_eq!(UNREGISTERED.load(Ordering::Relaxed), 0);
            if info.supports_multiple_displays == Some(true) {
                let display_commands = sessions.borrow()[&info.session_id].display_commands.clone();
                let first = info.displays[0].id;
                let second = info.displays[1].id;
                let subscribe_with_retention = |ids, retain_textures| {
                    let display_commands = display_commands.clone();
                    async move {
                        let (reply, received) = oneshot::channel();
                        display_commands
                            .send((
                                display_controls::Request::SubscribeDisplays {
                                    ids,
                                    retain_textures,
                                },
                                reply,
                            ))
                            .await
                            .unwrap();
                        received.await.unwrap().unwrap();
                    }
                };
                let subscribe = |ids| subscribe_with_retention(ids, None);
                subscribe(vec![first, second]).await;
                tokio::time::timeout(Duration::from_secs(5), async {
                    while SECOND_DISPLAY_ATTEMPTS.load(Ordering::Relaxed) == 0 {
                        tokio::time::sleep(Duration::from_millis(10)).await;
                    }
                })
                .await
                .unwrap();
                assert!(first_frames(10).is_empty());
                ACCEPT_SECOND_DISPLAY.store(true, Ordering::Relaxed);
                tokio::time::timeout(Duration::from_secs(5), async {
                    while SECOND_DISPLAY_SUBMITTED.load(Ordering::Relaxed) == 0 {
                        tokio::time::sleep(Duration::from_millis(10)).await;
                    }
                })
                .await
                .unwrap();
                subscribe_with_retention(vec![first], Some(BTreeSet::from([second]))).await;
                assert!(!SECOND_DISPLAY_UNREGISTERED.load(Ordering::Relaxed));
                assert!(REGISTERED_TEXTURES.lock().unwrap().contains(&10));
                assert!(TEST_EVENTS.with(|events| {
                    events
                        .borrow()
                        .iter()
                        .rev()
                        .find(|event| {
                            event.kind == "display_textures" && event.session_id == info.session_id
                        })
                        .is_some_and(|event| {
                            let metadata =
                                serde_json::from_str::<serde_json::Value>(&event.text).unwrap();
                            metadata["ids"] == serde_json::json!([first])
                                && metadata["textures"][second.to_string()] == 10
                        })
                }));
                assert_eq!(first_frames(10), [second]);
                let submitted = SECOND_DISPLAY_SUBMITTED.load(Ordering::Relaxed);
                tokio::time::sleep(Duration::from_millis(60)).await;
                assert_eq!(SECOND_DISPLAY_SUBMITTED.load(Ordering::Relaxed), submitted);
                let resumed_at = Instant::now();
                subscribe_with_retention(vec![first, second], Some(BTreeSet::new())).await;
                tokio::time::timeout(Duration::from_secs(5), async {
                    while first_frames(10).len() < 2 {
                        tokio::time::sleep(Duration::from_millis(10)).await;
                    }
                })
                .await
                .expect("the restored display did not submit to its original texture");
                eprintln!(
                    "display resubscribed to first texture submission: {:?}",
                    resumed_at.elapsed()
                );
                assert!(!SECOND_DISPLAY_UNREGISTERED.load(Ordering::Relaxed));
                subscribe_with_retention(vec![first], Some(BTreeSet::from([second]))).await;
                subscribe_with_retention(vec![first], Some(BTreeSet::new())).await;
                assert!(SECOND_DISPLAY_UNREGISTERED.load(Ordering::Relaxed));

                let callbacks = texture::TextureSurfaceCallbacks {
                    abi_version: texture::SURFACE_ABI_VERSION,
                    struct_size: size_of::<texture::TextureSurfaceCallbacks>(),
                    register_video: None,
                    backend: Some(test_texture_backend),
                    submit_bgra: None,
                    submit_macos: None,
                    submit_dxgi: Some(test_dxgi_submit),
                    #[cfg(target_os = "windows")]
                    resources: None,
                    #[cfg(target_os = "windows")]
                    discard_dxgi: None,
                };
                // SAFETY: both test callbacks remain valid through texture shutdown.
                assert!(unsafe { texture::kd_flutter_set_texture_surface_callbacks(&callbacks) });
                let baseline = REGISTERED_TEXTURES.lock().unwrap().clone();
                let desktop_frames = SUBMITTED.load(Ordering::Relaxed);
                for index in 0..8 {
                    let texture_id = NEXT_TEXTURE.load(Ordering::Relaxed);
                    let exhaust = index == 0;
                    if exhaust {
                        EXHAUSTED_TEXTURE.store(texture_id, Ordering::Relaxed);
                        ACCEPT_DISPLAY_TEXTURES.store(false, Ordering::Relaxed);
                    }
                    subscribe(vec![first, second]).await;
                    // The failing stream gets a CPU texture. Its sibling keeps its registration.
                    let usable = (texture_id + u64::from(exhaust)) as i64;
                    if exhaust {
                        tokio::time::timeout(Duration::from_secs(5), async {
                            while !REGISTERED_TEXTURES.lock().unwrap().contains(&usable) {
                                tokio::time::sleep(Duration::from_millis(10)).await;
                            }
                        })
                        .await
                        .expect("the CPU fallback did not register a texture");
                        assert!(
                            REGISTERED_TEXTURES
                                .lock()
                                .unwrap()
                                .contains(&(texture_id as i64))
                        );
                        assert!(first_frames(usable).is_empty());
                        ACCEPT_DISPLAY_TEXTURES.store(true, Ordering::Relaxed);
                    }
                    tokio::time::timeout(Duration::from_secs(5), async {
                        while first_frames(usable).is_empty() {
                            tokio::time::sleep(Duration::from_millis(10)).await;
                        }
                    })
                    .await
                    .expect("the secondary stream did not present");
                    EXHAUSTED_TEXTURE.store(0, Ordering::Relaxed);
                    let mut open = baseline.clone();
                    open.insert(usable);
                    assert_eq!(*REGISTERED_TEXTURES.lock().unwrap(), open);
                    assert_eq!(first_frames(usable), [second]);
                    subscribe(vec![first]).await;
                    assert_eq!(*REGISTERED_TEXTURES.lock().unwrap(), baseline);
                }
                assert!(SUBMITTED.load(Ordering::Relaxed) > desktop_frames);
            }
            tokio::time::timeout(
                MATCH_CHANGE_LIMIT + Duration::from_secs(5),
                exercise_match_transitions(&sessions, &host, &info),
            )
            .await
            .expect("window matching stalled the viewer");
            tokio::time::timeout(
                MATCH_CHANGE_LIMIT + MATCH_CHANGE_LIMIT + Duration::from_secs(12),
                exercise_split_match_resize(&sessions, &info, resized),
            )
            .await
            .expect("a match with display textures stalled the viewer");
            let mut remote_mode = command("input_method_mode");
            remote_mode.down = true;
            for option in [remote_mode, command("mac_shortcut_mapping")] {
                let (reply, received) = oneshot::channel();
                sender.send((option, reply, 0)).await.unwrap();
                received.await.unwrap().unwrap();
            }
            // The sound that the user turns on comes back with every session below, as loud.
            let mut sound = command("assistance");
            sound.text = r#"{"kind":"audio","enabled":true,"volume":0.25}"#.into();
            let (reply, received) = oneshot::channel();
            sender.send((sound, reply, 0)).await.unwrap();
            received.await.unwrap().unwrap();
            let frames_played = || {
                TEST_EVENTS.with(|events| {
                    let events = events.borrow();
                    let state = events
                        .iter()
                        .rfind(|event| {
                            event.kind == "assistance" && event.session_id == info.session_id
                        })
                        .unwrap();
                    let state: serde_json::Value = serde_json::from_str(&state.text).unwrap();
                    assert_eq!(state["audio_enabled"], true);
                    assert_eq!(state["volume"], 0.25);
                });
                speaker.0.0.load(Ordering::Relaxed)
            };
            let hear = async || {
                let before = frames_played();
                tokio::time::timeout(Duration::from_secs(10), async {
                    while frames_played() < before + 10 {
                        tokio::time::sleep(Duration::from_millis(20)).await;
                    }
                })
                .await
                .expect("there is no sound");
                assert!((20..200).contains(&speaker.0.1.load(Ordering::Relaxed)));
            };
            hear().await;
            let restart = || {
                let mut request = command("assistance");
                request.text = r#"{"kind":"restart","reconnect":true}"#.into();
                request
            };
            let old_first_frames = first_frames(7).len();
            let (reply, reconnected) = oneshot::channel();
            sender.send((restart(), reply, 0)).await.unwrap();
            tokio::time::timeout(Duration::from_secs(5), async {
                while TEST_EVENTS.with(|events| {
                    events
                        .borrow()
                        .iter()
                        .filter(|event| event.kind == "reconnecting")
                        .count()
                }) < 1
                {
                    tokio::task::yield_now().await;
                }
            })
            .await
            .unwrap();
            assert_eq!(system.0.load(Ordering::SeqCst), 1);
            host.stop().await.unwrap();
            let address = host_node.local_addr().unwrap();
            drop((local, consent, host, host_node));
            let shut_down = async || {
                tokio::time::timeout(Duration::from_secs(6), async {
                    while std::net::UdpSocket::bind(address).is_err() {
                        tokio::time::sleep(Duration::from_millis(10)).await;
                    }
                })
                .await
                .expect("the old device did not shut down");
            };
            shut_down().await;
            let device = {
                let directory = host_dir.path().to_owned();
                move || {
                    KubeDesk::builder()
                        .data_dir(&directory)
                        .server("")
                        .listen(address)
                        .build()
                        .unwrap()
                }
            };
            let host_options = {
                let system = system.clone();
                move || kd_sdk::HostOptions {
                    approval: kd_sdk::Approval::Auto,
                    pattern: true,
                    assistance: kd_sdk::AssistanceOptions {
                        system: system.clone(),
                        audio: Arc::new(Tone::default()),
                        ..Default::default()
                    },
                    ..Default::default()
                }
            };
            // The restarted device has a thread of its own. Nothing on it runs again once it
            // vanishes, so it cannot tell the viewer.
            let (vanish, vanished) = oneshot::channel::<()>();
            let restarted = std::thread::spawn({
                let (device, host_options) = (device.clone(), host_options.clone());
                move || {
                    kd_sdk::run(async move {
                        let _host = device().host(host_options()).await.unwrap();
                        let _ = vanished.await;
                    })
                }
            });
            tokio::time::timeout(Duration::from_secs(10), reconnected)
                .await
                .unwrap()
                .unwrap()
                .unwrap();
            assert!(sessions.borrow().contains_key(&info.session_id));
            TEST_EVENTS.with(|events| {
                let events = events.borrow();
                let reconnected = events
                    .iter()
                    .find(|event| {
                        event.kind == "reconnected" && event.session_id == info.session_id
                    })
                    .unwrap()
                    .session
                    .as_ref()
                    .unwrap();
                assert!(reconnected.remote_input_method);
                assert!(!reconnected.mac_shortcut_mapping);
            });
            assert_eq!(UNREGISTERED.load(Ordering::Relaxed), 0);
            let before = SUBMITTED.load(Ordering::Relaxed);
            tokio::time::timeout(Duration::from_secs(5), async {
                while SUBMITTED.load(Ordering::Relaxed) < before + 10 {
                    tokio::time::sleep(Duration::from_millis(20)).await;
                }
            })
            .await
            .unwrap();
            assert_eq!(first_frames(7).len(), old_first_frames + 1);
            TEST_EVENTS.with(|events| {
                let events = events.borrow();
                let reconnect = events
                    .iter()
                    .position(|event| event.kind == "reconnected")
                    .unwrap();
                let frame = events
                    .iter()
                    .rposition(|event| event.kind == "first_frame")
                    .unwrap();
                assert!(frame > reconnect);
            });

            hear().await;

            // A session in the background that loses its connection comes back without a picture
            // and without sound.
            let background = async |down| {
                let mut request = command("background");
                request.down = down;
                let (reply, received) = oneshot::channel();
                sender.send((request, reply, 0)).await.unwrap();
                received.await.unwrap().unwrap();
            };
            background(true).await;
            drop(vanish);
            tokio::task::spawn_blocking(|| restarted.join().unwrap().unwrap())
                .await
                .unwrap();
            shut_down().await;
            let host_node = device();
            let mut host = host_node.host(host_options()).await.unwrap();
            tokio::time::timeout(Duration::from_secs(30), async {
                while TEST_EVENTS.with(|events| {
                    events
                        .borrow()
                        .iter()
                        .filter(|event| event.kind == "reconnected")
                        .count()
                }) < 2
                {
                    tokio::time::sleep(Duration::from_millis(10)).await;
                }
            })
            .await
            .expect("the lost session did not come back");
            tokio::time::sleep(Duration::from_millis(500)).await;
            let paused = SUBMITTED.load(Ordering::Relaxed);
            let silent = frames_played();
            tokio::time::sleep(Duration::from_secs(1)).await;
            assert_eq!(SUBMITTED.load(Ordering::Relaxed), paused);
            assert_eq!(frames_played(), silent);
            background(false).await;
            hear().await;
            tokio::time::timeout(Duration::from_secs(5), async {
                while SUBMITTED.load(Ordering::Relaxed) < paused + 10 {
                    tokio::time::sleep(Duration::from_millis(20)).await;
                }
            })
            .await
            .expect("the picture did not come back with the page");
            let (reply, cancelled) = oneshot::channel();
            sender.send((restart(), reply, 0)).await.unwrap();
            tokio::time::timeout(Duration::from_secs(5), async {
                while TEST_EVENTS.with(|events| {
                    events
                        .borrow()
                        .iter()
                        .filter(|event| event.kind == "reconnecting")
                        .count()
                }) < 2
                {
                    tokio::task::yield_now().await;
                }
            })
            .await
            .unwrap();
            assert_eq!(system.0.load(Ordering::SeqCst), 2);
            host.stop().await.unwrap();
            let mut root = Root {
                sessions: sessions.clone(),
                ..Default::default()
            };
            let (reply, received) = oneshot::channel();
            root.command(Command::Session(
                info.session_id.clone(),
                command("close"),
                reply,
            ))
            .await;
            tokio::time::timeout(Duration::from_secs(1), received)
                .await
                .expect("close must cancel the restart wait")
                .unwrap()
                .unwrap();
            assert_eq!(cancelled.await.unwrap().unwrap_err().code, "cancelled");
            assert!(sessions.borrow().is_empty());
            assert!(features.borrow().is_empty());
            assert_eq!(UNREGISTERED.load(Ordering::Relaxed), 1);
            assert!(REGISTERED_TEXTURES.lock().unwrap().is_empty());
            let count = SUBMITTED.load(Ordering::Relaxed);
            tokio::time::sleep(Duration::from_millis(100)).await;
            assert_eq!(SUBMITTED.load(Ordering::Relaxed), count);
            host.stop().await.unwrap();
        })
        .unwrap();
        texture::kd_flutter_shutdown();
    }

    async fn exercise_match_transitions(
        sessions: &Sessions,
        host: &kd_sdk::HostHandle,
        info: &SessionInfo,
    ) {
        use display_controls::{MATCH_TEST_JOB, MatchAction};
        let mut root = Root {
            sessions: sessions.clone(),
            ..Default::default()
        };
        let (requested, mut requests) = mpsc::unbounded_channel();
        MATCH_TEST_JOB.with(|slot| {
            *slot.borrow_mut() = Some(Box::new(move |action, _| {
                let (reply, result) = oneshot::channel();
                requested.send((action, reply)).unwrap();
                async move { result.await.unwrap() }.boxed_local()
            }));
        });
        let screen = &info.displays[0];
        let geometry = kd_sdk::MatchedDisplay {
            id: screen.id,
            width: screen.width,
            height: screen.height,
            hi_dpi: false,
        };
        let request = |kind, generation| {
            let (reply, received) = oneshot::channel();
            let mut payload = serde_json::json!({"kind": kind, "generation": generation});
            if kind != "end_match_window" {
                payload["size"] = serde_json::json!({
                    "width": screen.width, "height": screen.height, "hi_dpi": false,
                    "max_width": screen.width, "max_height": screen.height,
                });
            }
            (
                Command::Feature(info.session_id.clone(), payload.to_string(), reply),
                received,
            )
        };
        let stats = || {
            TEST_EVENTS.with(|events| {
                events
                    .borrow()
                    .iter()
                    .filter(|event| event.kind == "stats" && event.session_id == info.session_id)
                    .count()
            })
        };
        let (start, mut opening) = request("start_match_window", 1);
        root.command(start).await;
        let (MatchAction::Start(_), start_reply) = requests.recv().await.unwrap() else {
            panic!("expected start");
        };
        let frames_before = SUBMITTED.load(Ordering::Relaxed);
        let stats_before = stats();
        for kind in ["move", "button", "wheel", "key", "text"] {
            let (reply, done) = oneshot::channel();
            root.command(Command::Session(
                info.session_id.clone(),
                command(kind),
                reply,
            ))
            .await;
            done.await.unwrap().unwrap();
        }
        host.send_chat(&info.session_id, "Still connected")
            .await
            .unwrap();
        let received_chat = || {
            TEST_EVENTS.with(|events| {
                events.borrow().iter().any(|event| {
                    event.kind == "chat"
                        && event.session_id == info.session_id
                        && event.text == "Still connected"
                })
            })
        };
        while SUBMITTED.load(Ordering::Relaxed) <= frames_before
            || stats() <= stats_before
            || !received_chat()
        {
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
        assert!(opening.try_recv().is_err());

        let (end, mut ended) = request("end_match_window", 2);
        root.command(end).await;
        let (MatchAction::End, end_reply) = requests.recv().await.unwrap() else {
            panic!("expected end before opening answered");
        };
        let stats_before = stats();
        while stats() == stats_before {
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
        let held = SUBMITTED.load(Ordering::Relaxed);
        tokio::time::sleep(Duration::from_millis(80)).await;
        assert_eq!(SUBMITTED.load(Ordering::Relaxed), held);
        ACCEPT_DISPLAY_TEXTURES.store(false, Ordering::Relaxed);
        ACCEPT_MAIN_DISPLAY.store(false, Ordering::Relaxed);
        let attempts = MAIN_DISPLAY_ATTEMPTS.load(Ordering::Relaxed);
        end_reply.send(Ok(None)).unwrap();
        while MAIN_DISPLAY_ATTEMPTS.load(Ordering::Relaxed) == attempts {
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
        assert!(matches!(
            ended.try_recv(),
            Err(oneshot::error::TryRecvError::Empty)
        ));
        assert_eq!(SUBMITTED.load(Ordering::Relaxed), held);
        ACCEPT_MAIN_DISPLAY.store(true, Ordering::Relaxed);
        let payload: serde_json::Value =
            serde_json::from_str(&ended.await.unwrap().unwrap()).unwrap();
        assert_eq!(payload["generation"], 2);
        assert!(SUBMITTED.load(Ordering::Relaxed) > held);
        start_reply.send(Ok(Some(geometry))).unwrap();
        let payload: serde_json::Value =
            serde_json::from_str(&opening.await.unwrap().unwrap()).unwrap();
        assert_eq!(payload["generation"], 1);
        assert_eq!(payload["display_ids"], serde_json::json!([]));

        let (resize, mut adjusting) = request("resize_match_window", 3);
        root.command(resize).await;
        let (MatchAction::Resize(_), resize_reply) = requests.recv().await.unwrap() else {
            panic!("expected resize");
        };
        resize_reply.send(Ok(Some(geometry))).unwrap();
        let payload: serde_json::Value =
            serde_json::from_str(&(&mut adjusting).await.unwrap().unwrap()).unwrap();
        assert_eq!(payload["generation"], 3);
        let generations = TEST_EVENTS.with(|events| {
            events
                .borrow()
                .iter()
                .filter_map(|event| {
                    if event.kind != "first_frame" || event.session_id != info.session_id {
                        return None;
                    }
                    let payload: serde_json::Value = serde_json::from_str(&event.text).unwrap();
                    payload["match_generation"].as_u64()
                })
                .collect::<Vec<_>>()
        });
        assert_eq!(generations, [2, 3]);

        ACCEPT_MAIN_DISPLAY.store(false, Ordering::Relaxed);
        let started = Instant::now();
        let (end, ended) = request("end_match_window", 4);
        root.command(end).await;
        let (MatchAction::End, end_reply) = requests.recv().await.unwrap() else {
            panic!("expected end");
        };
        end_reply.send(Ok(None)).unwrap();
        let payload: serde_json::Value =
            serde_json::from_str(&ended.await.unwrap().unwrap()).unwrap();
        assert_eq!(payload["generation"], 4);
        assert!(payload["error"].is_null());
        assert!(started.elapsed() >= MATCH_CHANGE_LIMIT);
        assert!(!sessions.borrow()[&info.session_id].match_gate.blocked.get());
        let submitted = SUBMITTED.load(Ordering::Relaxed);
        ACCEPT_MAIN_DISPLAY.store(true, Ordering::Relaxed);
        while SUBMITTED.load(Ordering::Relaxed) == submitted {
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
        assert!(TEST_EVENTS.with(|events| {
            !events.borrow().iter().any(|event| {
                event.kind == "first_frame"
                    && event.session_id == info.session_id
                    && serde_json::from_str::<serde_json::Value>(&event.text)
                        .is_ok_and(|payload| payload["match_generation"] == 4)
            })
        }));
        ACCEPT_DISPLAY_TEXTURES.store(true, Ordering::Relaxed);
        MATCH_TEST_JOB.with(|slot| slot.borrow_mut().take());
    }

    async fn exercise_split_match_resize(
        sessions: &Sessions,
        info: &SessionInfo,
        resized: Arc<AtomicBool>,
    ) {
        use display_controls::{MATCH_TEST_JOB, MatchAction};
        use kd_sdk::MatchedDisplay;
        use serde_json::{Value, json};

        let mut root = Root {
            sessions: sessions.clone(),
            ..Default::default()
        };
        let (requested, mut requests) = mpsc::unbounded_channel();
        MATCH_TEST_JOB.with(|slot| {
            *slot.borrow_mut() = Some(Box::new(move |action, session| {
                let (reply, result) = oneshot::channel::<(MatchedDisplay, Vec<u64>)>();
                requested.send((action, reply)).unwrap();
                async move {
                    let (target, ids) = result.await.unwrap();
                    let mut events = session.events();
                    let ready =
                        |list: kd_sdk::unstable_internal::internal::kd_proto::v1::DisplayList| {
                            list.displays.iter().any(|display| {
                                (display.id, display.width, display.height)
                                    == (target.id, target.width, target.height)
                            })
                        };
                    if !ready(session.displays().await?) {
                        while let Ok(event) = events.recv().await {
                            if let kd_sdk::SessionEvent::Displays(list) = event
                                && ready(list)
                            {
                                break;
                            }
                        }
                    }
                    session.subscribe_displays(ids).await?;
                    Ok(Some(target))
                }
                .boxed_local()
            }));
        });

        let subscribe = |ids: Vec<u64>| {
            let (reply, received) = oneshot::channel();
            let command = Command::Feature(
                info.session_id.clone(),
                json!({"kind": "subscribe_displays", "ids": ids}).to_string(),
                reply,
            );
            (command, received)
        };
        let primary = info.displays[0].id;
        let secondary = info.displays[1].id;
        let (command, received) = subscribe(vec![primary, secondary]);
        root.command(command).await;
        received.await.unwrap().unwrap();

        let display = |name| {
            info.displays
                .iter()
                .find(|display| display.name == name)
                .unwrap()
                .id
        };
        let matched = MatchedDisplay {
            id: display(MATCH_SCREEN),
            width: 320,
            height: 180,
            hi_dpi: false,
        };
        let adjusted = MatchedDisplay {
            width: 352,
            height: 192,
            ..matched
        };
        let replacement = MatchedDisplay {
            id: display(REPLACEMENT_SCREEN),
            width: 384,
            height: 240,
            hi_dpi: true,
        };
        let request = |kind, generation, target: MatchedDisplay| {
            let (reply, received) = oneshot::channel();
            let command = Command::Feature(info.session_id.clone(), json!({
                "kind": kind, "generation": generation,
                "size": {"width": target.width, "height": target.height, "hi_dpi": target.hi_dpi,
                    "max_width": 480, "max_height": 320},
            }).to_string(), reply);
            (command, received)
        };
        let main_presented = |display_id: u64| {
            TEST_EVENTS.with(|events| {
                events.borrow().iter().any(|event| {
                    event.session_id == info.session_id
                        && event.kind == "first_frame"
                        && serde_json::from_str::<Value>(&event.text).is_ok_and(|frame| {
                            frame["display_id"] == display_id
                                && frame["texture_id"] == info.texture_id
                        })
                })
            })
        };
        let mut last_texture = None;
        for (generation, target) in [(5, matched), (6, adjusted), (7, replacement)] {
            let kind = if generation == 5 {
                "start_match_window"
            } else {
                "resize_match_window"
            };
            ACCEPT_MAIN_DISPLAY.store(false, Ordering::Relaxed);
            let (command, received) = request(kind, generation, target);
            root.command(command).await;
            let (action, answer) = requests.recv().await.unwrap();
            assert!(matches!(
                (generation, action),
                (5, MatchAction::Start(_)) | (6 | 7, MatchAction::Resize(_))
            ));
            if generation == 6 {
                resized.store(true, Ordering::Relaxed);
            }
            answer.send((target, vec![target.id, secondary])).unwrap();
            let payload: Value = serde_json::from_str(&tokio::time::timeout(Duration::from_secs(5), received)
                .await.expect("the divided texture must finish the match even if the main texture rejects frames")
                .unwrap().unwrap()).unwrap();
            assert_eq!(payload["generation"], generation);
            assert_eq!(payload["display"], json!(target));
            assert_eq!(payload["display_ids"], json!([target.id, secondary]));
            let texture_id = TEST_EVENTS
                .with(|events| {
                    events
                        .borrow()
                        .iter()
                        .rev()
                        .filter(|event| {
                            event.kind == "display_textures" && event.session_id == info.session_id
                        })
                        .find_map(|event| {
                            serde_json::from_str::<Value>(&event.text).unwrap()["textures"]
                                [target.id.to_string()]
                            .as_i64()
                        })
                })
                .expect("the matched display has its own texture");
            if generation == 6 {
                assert_eq!(last_texture, Some(texture_id));
            } else {
                assert_ne!(last_texture, Some(texture_id));
            }
            last_texture = Some(texture_id);
            assert!(
                TEST_EVENTS.with(|events| events.borrow().iter().any(|event| {
                    event.session_id == info.session_id
                        && event.kind == "first_frame"
                        && serde_json::from_str::<Value>(&event.text).is_ok_and(|frame| {
                            frame["display_id"] == target.id
                                && frame["texture_id"] == texture_id
                                && frame["width"] == target.width
                                && frame["height"] == target.height
                                && frame["match_generation"] == generation
                        })
                }))
            );
            assert!(!sessions.borrow()[&info.session_id].match_gate.blocked.get());

            ACCEPT_MAIN_DISPLAY.store(true, Ordering::Relaxed);
            let geometry = (u64::from(target.width) << 32) | u64::from(target.height);
            tokio::time::timeout(Duration::from_secs(3), async {
                while MAIN_DISPLAY_GEOMETRY.load(Ordering::Relaxed) != geometry
                    || !main_presented(target.id)
                {
                    tokio::time::sleep(Duration::from_millis(10)).await;
                }
            })
            .await
            .expect("the active tab must also receive the matched picture");
        }

        for (generation, host_replied) in [(8, false), (9, true)] {
            ACCEPT_MAIN_DISPLAY.store(false, Ordering::Relaxed);
            ACCEPT_DISPLAY_TEXTURES.store(false, Ordering::Relaxed);
            let (command, received) = request("resize_match_window", generation, replacement);
            let started = Instant::now();
            root.command(command).await;
            let (MatchAction::Resize(_), answer) = requests.recv().await.unwrap() else {
                panic!("expected resize");
            };
            let pending = if host_replied {
                answer
                    .send((replacement, vec![replacement.id, secondary]))
                    .unwrap();
                None
            } else {
                Some(answer)
            };
            let payload: Value = serde_json::from_str(&received.await.unwrap().unwrap()).unwrap();
            assert_eq!(payload["generation"], generation);
            assert_eq!(payload["error"]["code"], "timeout");
            assert_eq!(payload["display_ids"], json!([replacement.id, secondary]));
            assert!(started.elapsed() >= MATCH_CHANGE_LIMIT);
            assert!(!sessions.borrow()[&info.session_id].match_gate.blocked.get());
            if let Some(answer) = pending {
                assert!(answer.is_closed());
            }
        }
        ACCEPT_MAIN_DISPLAY.store(true, Ordering::Relaxed);
        ACCEPT_DISPLAY_TEXTURES.store(true, Ordering::Relaxed);
        MATCH_TEST_JOB.with(|slot| slot.borrow_mut().take());
    }
}
