use super::*;
use kd_core::cast::{self as core, Incoming, Invite, Route, Source, Status};
#[cfg(not(target_os = "ios"))]
use kd_core::cast::{Options, Sender};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

#[derive(Deserialize)]
#[serde(tag = "action", rename_all = "snake_case", deny_unknown_fields)]
pub(crate) enum Request {
    Receive {
        screen: Option<Screen>,
        enabled: Option<bool>,
    },
    TrustedDirect {
        enabled: bool,
    },
    Sources,
    Targets,
    Start(Box<Start>),
    Stop {
        id: String,
    },
    StopAll,
    StopIncoming {
        session_id: String,
    },
}

#[derive(Deserialize)]
pub(crate) struct Screen {
    pub(super) pixel_width: u32,
    pub(super) pixel_height: u32,
    pub(super) scale: f64,
    pub(super) refresh_hz: f64,
    pub(super) touch: bool,
}

#[derive(Deserialize)]
pub(crate) struct Start {
    #[cfg(not(target_os = "ios"))]
    id: String,
    target: Option<Target>,
    qr: Option<String>,
    source: Source,
    #[cfg(not(target_os = "ios"))]
    with_audio: bool,
    #[cfg(not(target_os = "ios"))]
    allow_control: bool,
    code: Option<String>,
    #[cfg(target_os = "ios")]
    proxy: Option<String>,
}

#[derive(Deserialize, Serialize)]
pub(crate) struct Target {
    id: String,
    name: String,
    platform: String,
    reach: String,
    accepts_casts: bool,
    trusted: bool,
    online: Option<bool>,
    #[serde(default)]
    addresses: Vec<std::net::SocketAddr>,
    fingerprint: Option<String>,
}

type Outgoing = Rc<RefCell<HashMap<String, watch::Sender<bool>>>>;

#[derive(Default)]
pub(super) struct Casting {
    desk: Option<KubeDesk>,
    #[cfg(not(target_os = "ios"))]
    sender: Option<Sender>,
    incoming: Option<mpsc::UnboundedReceiver<Incoming>>,
    changes: Option<watch::Receiver<()>>,
    pub(super) listener: Option<kd_core::HostHandle>,
    sending: Outgoing,
    trust_refresh: Option<tokio::task::JoinHandle<()>>,
    trust_at: Option<Instant>,
}

pub(super) enum Update {
    State,
    Incoming(Box<Incoming>),
    Host(Box<HostEvent>),
}

impl Casting {
    pub(super) fn bind(&mut self, desk: &KubeDesk) {
        if self
            .desk
            .as_ref()
            .is_some_and(|current| std::ptr::eq(current.core_node(), desk.core_node()))
        {
            return;
        }
        let node = desk.core_node();
        self.incoming = Some(node.cast_incoming());
        self.changes = Some(node.cast_changes());
        self.desk = Some(desk.clone());
        #[cfg(not(target_os = "ios"))]
        {
            self.sender = None;
        }
    }

    pub(super) fn active_sends(&self) -> bool {
        !self.sending.borrow().is_empty()
    }

    pub(super) async fn reset(&mut self) {
        self.stop_all();
        if let Some(task) = self.trust_refresh.take() {
            task.abort();
        }
        let desk = self.desk.take();
        if let Some(desk) = &desk {
            let _ = desk.core_node().set_cast_screen(None);
        }
        if let Some(mut listener) = self.listener.take() {
            let _ = listener.stop().await;
            if let Some(desk) = desk {
                let _ = desk.core_node().set_controller_only(true).await;
            }
        }
        #[cfg(not(target_os = "ios"))]
        {
            self.sender = None;
        }
        self.changes = None;
        self.incoming = None;
        self.trust_at = None;
        emit(NativeEvent {
            kind: "cast_receiver".into(),
            text: receiver_json(None).to_string(),
            ..Default::default()
        });
    }

    fn stop_all(&self) {
        for stop in self.sending.borrow().values() {
            stop.send_replace(true);
        }
    }

    pub(super) async fn next(&mut self) -> Update {
        let Self {
            changes,
            incoming,
            listener,
            ..
        } = self;
        tokio::select! {
            update = async {
                match changes {
                    Some(changes) => changes.changed().await.is_ok(),
                    None => std::future::pending().await,
                }
            } => {
                if !update { *changes = None; }
                Update::State
            }
            update = async {
                match incoming {
                    Some(incoming) => incoming.recv().await,
                    None => std::future::pending().await,
                }
            } => match update {
                Some(incoming) => Update::Incoming(Box::new(incoming)),
                None => { *incoming = None; Update::State }
            },
            event = async {
                match listener {
                    Some(listener) => listener.next_event().await,
                    None => std::future::pending().await,
                }
            } => match event {
                Ok(event) => Update::Host(Box::new(event)),
                Err(tokio::sync::broadcast::error::RecvError::Lagged(_)) => Update::State,
                Err(tokio::sync::broadcast::error::RecvError::Closed) => { *listener = None; Update::State }
            },
        }
    }

    pub(super) fn publish_state(&self) {
        emit(NativeEvent {
            kind: "cast_receiver".into(),
            text: receiver_json(self.desk.as_ref()).to_string(),
            ..Default::default()
        });
    }

    pub(super) fn refresh_trust(&mut self, account: Option<kd_sdk::account::AccountClient>) {
        let Some(desk) = self
            .desk
            .clone()
            .filter(|desk| desk.core_node().cast_receiving())
        else {
            return;
        };
        let Some(account) = account.filter(|account| account.current_user().is_some()) else {
            if let Some(task) = self.trust_refresh.take() {
                task.abort();
            }
            self.trust_at = None;
            desk.core_node()
                .set_cast_account_devices(Default::default());
            return;
        };
        let now = Instant::now();
        if self.trust_at.is_some_and(|when| when > now) {
            return;
        }
        self.trust_at = Some(now + Duration::from_secs(15));
        if self
            .trust_refresh
            .as_ref()
            .is_some_and(|task| !task.is_finished())
        {
            return;
        }
        self.trust_refresh = Some(tokio::task::spawn_local(async move {
            if let Ok(devices) = account.devices().await {
                remember_account_devices(&desk, &account, &devices);
            }
        }));
    }
}

impl Root {
    pub(super) async fn cast_call(&mut self, request: Request, reply: Reply<String>) {
        let Some(desk) = self.desk.clone() else {
            let _ = reply.send(Err(error(Status::Unreachable)));
            return;
        };
        self.casting.bind(&desk);
        let node = desk.core_node();
        let account = self.account.as_ref().map(|(_, account)| account.clone());
        let result = match request {
            Request::Receive { screen, enabled } => {
                self.await_startup().await;
                let enabled = enabled.unwrap_or(screen.is_some());
                if enabled {
                    let error = if self.remote_service_session() {
                        Some(remote_near_error())
                    } else if node.near_service_managed()
                        && self
                            .service
                            .as_ref()
                            .is_none_or(|service| service.near.is_none())
                    {
                        Some(BridgeError::new("offline", "Waiting for the local service"))
                    } else {
                        None
                    };
                    if let Some(error) = error {
                        let _ = reply.send(Err(error));
                        return;
                    }
                }
                let screen = if enabled {
                    match super::second_screen::resolve_screen(screen, None).await {
                        Ok(screen) => Some(screen),
                        Err(error) => {
                            tracing::warn!(code = %error.code, "cast receiving has no usable screen");
                            let _ = reply.send(Err(error));
                            return;
                        }
                    }
                } else {
                    None
                };
                if enabled
                    && self.host.is_none()
                    && self.casting.listener.is_none()
                    && !node.near_service_managed()
                {
                    match node.cast_listener().await {
                        Ok(listener) => self.casting.listener = Some(listener),
                        Err(cause) => {
                            tracing::warn!(%cause, "cast receiver could not listen");
                            let _ = reply.send(Err(error(core::status(&cause))));
                            return;
                        }
                    }
                }
                let result = node.set_cast_screen(screen).map_err(|cause| {
                    tracing::warn!(%cause, enabled, "cast receiving was not switched");
                    error(core::status(&cause))
                });
                if !enabled
                    && node.near_desktop_identity().is_none()
                    && let Some(mut listener) = self.casting.listener.take()
                {
                    let _ = listener.stop().await;
                    let _ = node.set_controller_only(true).await;
                }
                self.update_near_discovery().await;
                self.casting.refresh_trust(account);
                result.map(|_| receiver_json(Some(&desk)).to_string())
            }
            Request::TrustedDirect { enabled } => node
                .set_cast_trusted_direct(enabled)
                .map(|_| receiver_json(Some(&desk)).to_string())
                .map_err(|cause| error(core::status(&cause))),
            #[cfg(target_os = "ios")]
            Request::Sources => Ok(json!([{
                "kind": "display", "id": "screen", "name": "Screen", "width": 0, "height": 0
            }])
            .to_string()),
            #[cfg(not(target_os = "ios"))]
            Request::Sources => {
                #[cfg(target_os = "android")]
                if !kd_sdk::unstable_internal::internal::kd_capture::android::is_authorized() {
                    // A display ID can be resolved after the user grants MediaProjection.
                    let _ = reply.send(Ok(json!([{
                        "kind": "display", "id": "", "name": "Screen", "width": 0, "height": 0
                    }])
                    .to_string()));
                    return;
                }
                Sender::new(node)
                    .and_then(|sender| sender.sources())
                    .map(|sources| json!(sources).to_string())
                    .map_err(|cause| {
                        tracing::warn!(%cause, "cast sources unavailable");
                        error(core::status(&cause))
                    })
            }
            Request::Targets => {
                tokio::task::spawn_local(async move {
                    let values = targets(&desk, account).await;
                    let _ = reply.send(Ok(json!(values).to_string()));
                });
                return;
            }
            #[cfg(target_os = "ios")]
            Request::Start(mut request) => parse_destination(&mut request)
                .and_then(|(route, code, generation)| {
                    core::broadcast::prepare(
                        node,
                        route,
                        request.source,
                        code,
                        generation,
                        request.proxy.take().map(zeroize::Zeroizing::new),
                    )
                })
                .map(|configuration| json!({ "broadcast": configuration }).to_string())
                .map_err(|cause| error(core::status(&cause))),
            #[cfg(not(target_os = "ios"))]
            Request::Start(request) => {
                if self.casting.sending.borrow().contains_key(&request.id) {
                    let _ = reply.send(Err(error(Status::Busy)));
                    return;
                }
                let sender = match self
                    .casting
                    .sender
                    .clone()
                    .map_or_else(|| Sender::new(node), Ok)
                {
                    Ok(sender) => sender,
                    Err(cause) => {
                        let _ = reply.send(Err(error(core::status(&cause))));
                        return;
                    }
                };
                self.casting.sender = Some(sender.clone());
                let (stop, stopped) = watch::channel(false);
                self.casting
                    .sending
                    .borrow_mut()
                    .insert(request.id.clone(), stop);
                let sending = self.casting.sending.clone();
                tokio::task::spawn_local(start(sender, *request, stopped, sending, reply));
                return;
            }
            Request::Stop { id } => {
                if let Some(stop) = self.casting.sending.borrow().get(&id) {
                    stop.send_replace(true);
                }
                Ok("null".into())
            }
            Request::StopAll => {
                self.casting.stop_all();
                Ok("null".into())
            }
            Request::StopIncoming { session_id } => {
                node.stop_incoming_cast(&session_id);
                Ok("null".into())
            }
        };
        let _ = reply.send(result);
    }
}

pub(super) fn local_platform() -> kd_sdk::Platform {
    use kd_sdk::Platform;
    if cfg!(target_os = "macos") {
        Platform::Macos
    } else if cfg!(target_os = "windows") {
        Platform::Windows
    } else if cfg!(target_os = "android") {
        Platform::Android
    } else if cfg!(target_os = "ios") {
        Platform::Ios
    } else {
        Platform::Linux
    }
}

fn receiver_json(desk: Option<&KubeDesk>) -> Value {
    let node = desk.map(KubeDesk::core_node);
    let invite = node.and_then(kd_core::Node::cast_invite);
    json!({
        "receiving": node.is_some_and(kd_core::Node::cast_receiving),
        "send_allowed": node.is_none_or(kd_core::Node::cast_sending_allowed),
        "trusted_direct": node.is_some_and(kd_core::Node::cast_trusted_direct),
        "code": invite.as_ref().map(|(code, _)| code.as_str()),
        "qr_payload": invite.as_ref().map(|(_, url)| url.as_str()),
    })
}

fn remember_account_devices(
    desk: &KubeDesk,
    account: &kd_sdk::account::AccountClient,
    devices: &[kd_sdk::account::AccountDevice],
) {
    let user = account.current_user();
    let owned = devices
        .iter()
        .filter(|device| {
            user.as_ref().is_some_and(|user| {
                device
                    .owner
                    .as_ref()
                    .is_some_and(|owner| owner.id == user.id)
            })
        })
        .map(|device| device.id.clone())
        .collect();
    desk.core_node().set_cast_account_devices(owned);
}

async fn targets(desk: &KubeDesk, account: Option<kd_sdk::account::AccountClient>) -> Vec<Target> {
    let node = desk.core_node();
    let address_books = async {
        let Some(account) = account
            .as_ref()
            .filter(|account| account.current_user().is_some())
        else {
            return Vec::new();
        };
        let (devices, books) = tokio::join!(account.devices(), account.address_books());
        let devices = devices.unwrap_or_default();
        remember_account_devices(desk, account, &devices);
        let user = account.current_user();
        let mut out = BTreeMap::new();
        for book in books.unwrap_or_default() {
            for entry in account.entries(&book.id).await.unwrap_or_default() {
                let device = devices.iter().find(|device| device.id == entry.device_id);
                let trusted = device
                    .and_then(|device| device.owner.as_ref())
                    .is_some_and(|owner| user.as_ref().is_some_and(|user| user.id == owner.id))
                    || desk
                        .core_node()
                        .cast_previously_allowed(&entry.device_id, None);
                out.entry(entry.device_id.clone())
                    .or_insert_with(|| Target {
                        name: if entry.alias.is_empty() {
                            entry.device_name.unwrap_or_else(|| entry.device_id.clone())
                        } else {
                            entry.alias
                        },
                        id: entry.device_id,
                        platform: entry.platform.unwrap_or_default(),
                        reach: "server".into(),
                        accepts_casts: false,
                        trusted,
                        online: entry.online,
                        addresses: Vec::new(),
                        fingerprint: None,
                    });
            }
        }
        for device in &devices {
            if device
                .owner
                .as_ref()
                .is_some_and(|owner| user.as_ref().is_some_and(|user| owner.id == user.id))
            {
                out.entry(device.id.clone()).or_insert_with(|| Target {
                    id: device.id.clone(),
                    name: device.alias.clone().unwrap_or_else(|| device.name.clone()),
                    platform: device.platform.clone(),
                    reach: "server".into(),
                    accepts_casts: false,
                    trusted: true,
                    online: Some(device.online),
                    addresses: Vec::new(),
                    fingerprint: None,
                });
            }
        }
        out.into_values().collect::<Vec<_>>()
    };
    let (book, found) = tokio::join!(
        address_books,
        node.discover_lan_with_status(Duration::from_secs(2))
    );
    merge_targets(node, book, found.unwrap_or_default())
}

fn merge_targets(
    node: &kd_core::Node,
    book: Vec<Target>,
    found: Vec<kd_core::LanStatus>,
) -> Vec<Target> {
    let mut targets: BTreeMap<_, _> = book
        .into_iter()
        .filter(|entry| !node.is_own_near_id(&entry.id))
        .map(|entry| (entry.id.clone(), entry))
        .collect();
    let own_fingerprint = node.fingerprint();
    for entry in found {
        let device = entry.device;
        if node.is_own_near_id(&device.id)
            || device.fingerprint == own_fingerprint
            || device.addresses.is_empty()
        {
            continue;
        }
        if let Some(existing) = targets.get_mut(&device.id) {
            existing.reach = "lan".into();
            existing.addresses = device.addresses;
            existing.fingerprint = Some(device.fingerprint);
            existing.accepts_casts = entry.accepts_casts;
        } else if entry.accepts_casts {
            let trusted = node.cast_previously_allowed(&device.id, Some(&device.fingerprint));
            targets.insert(
                device.id.clone(),
                Target {
                    id: device.id,
                    name: device.name,
                    platform: entry.platform,
                    reach: "lan".into(),
                    accepts_casts: true,
                    trusted,
                    online: None,
                    addresses: device.addresses,
                    fingerprint: Some(device.fingerprint),
                },
            );
        }
    }
    targets.into_values().collect()
}

#[cfg(test)]
#[tokio::test]
async fn cast_targets_exclude_both_local_ids_and_merge_discovered_peers() {
    let directory = tempfile::tempdir().unwrap();
    let desk = KubeDesk::builder()
        .data_dir(directory.path())
        .server("")
        .listen("127.0.0.1:0".parse().unwrap())
        .build()
        .unwrap();
    let node = desk.core_node();
    let app_id = node.near_service_identity().id;
    node.set_near_service_device_id(Some("service-device".into()));
    assert!(node.near_desktop_identity().is_none());
    let ids = [app_id.as_str(), "service-device", "other-device"];
    let book = ids
        .iter()
        .map(|&id| Target {
            id: id.into(),
            name: "Saved device".into(),
            platform: "windows".into(),
            reach: "server".into(),
            accepts_casts: false,
            trusted: true,
            online: Some(true),
            addresses: Vec::new(),
            fingerprint: None,
        })
        .collect();
    let lan = ids
        .iter()
        .map(|&id| kd_core::LanStatus {
            device: kd_core::LanDevice {
                id: id.into(),
                name: "Nearby device".into(),
                fingerprint: "example-fingerprint".into(),
                addresses: vec!["192.0.2.9:5000".parse().unwrap()],
            },
            platform: "windows".into(),
            accepts_casts: true,
        })
        .collect();
    let targets = merge_targets(node, book, lan);
    assert_eq!(targets.len(), 1);
    let target = &targets[0];
    assert_eq!(target.id, "other-device");
    assert_eq!(target.name, "Saved device");
    assert_eq!(target.reach, "lan");
    assert!(target.accepts_casts && target.trusted);
}

impl Target {
    pub(super) fn route(self, with_code: bool) -> Route {
        match self.reach.as_str() {
            "lan" if self.online == Some(true) => Route::Auto {
                id: self.id,
                addresses: self.addresses,
                fingerprint: self.fingerprint,
                prefer_server: self.trusted && !with_code,
            },
            "lan" => Route::Lan {
                id: self.id,
                addresses: self.addresses,
                fingerprint: self.fingerprint,
            },
            _ => Route::Server(self.id),
        }
    }
}

type Destination = (Route, Option<zeroize::Zeroizing<String>>, Vec<u8>);

fn parse_destination(request: &mut Start) -> kd_core::Result<Destination> {
    if let Some(qr) = request.qr.take().map(zeroize::Zeroizing::new) {
        Invite::parse(&qr).map(|invite| {
            let route = if let Some(address) = invite.address {
                Route::Auto {
                    id: invite.id,
                    addresses: vec![address],
                    fingerprint: invite.fingerprint,
                    prefer_server: false,
                }
            } else {
                Route::Server(invite.id)
            };
            (route, Some(invite.code), invite.generation)
        })
    } else if let Some(target) = request.target.take() {
        let route = target.route(request.code.is_some());
        Ok((
            route,
            request.code.take().map(zeroize::Zeroizing::new),
            Vec::new(),
        ))
    } else {
        Err(kd_core::Error::Closed)
    }
}

#[cfg(not(target_os = "ios"))]
async fn start(
    sender: Sender,
    mut request: Start,
    mut stopped: watch::Receiver<bool>,
    sending: Outgoing,
    reply: Reply<String>,
) {
    let parsed = parse_destination(&mut request);
    let id = request.id;
    let options = Options {
        source: request.source,
        with_audio: request.with_audio,
        allow_control: request.allow_control,
    };
    let result = match parsed {
        Ok((route, code, generation)) => tokio::select! {
            biased;
            _ = stopped.wait_for(|stop| *stop) => Err(BridgeError::new("cancelled", "Cast cancelled")),
            result = tokio::time::timeout(Duration::from_secs(110), sender.start(route, options, code.as_ref().map(|value| value.as_str()), generation, |sas| {
                send_state(&id, "waitingApproval", None, Some(sas));
            })) => result.map_err(|_| error(Status::Unreachable)).and_then(|result| result.map_err(start_cause)),
        },
        Err(cause) => Err(start_cause(cause)),
    };
    let reason = match result {
        Ok(outgoing) => {
            let screen = outgoing.screen;
            let _ = reply.send(Ok(json!({
                "session_id": outgoing.id,
                "screen": {
                    "pixel_width": screen.pixel_width, "pixel_height": screen.pixel_height,
                    "scale": screen.scale, "refresh_hz": screen.refresh_hz,
                    "platform": core::platform_name(screen.platform()), "touch": screen.touch,
                },
            })
            .to_string()));
            send_state(&id, "live", None, None);
            tokio::select! {
                biased;
                reason = outgoing.wait_closed() => reason,
                _ = stopped.wait_for(|stop| *stop) => { outgoing.stop().await; "local".into() },
            }
        }
        Err(error) => {
            let reason = if *stopped.borrow() {
                "local".into()
            } else {
                error.code.clone()
            };
            let _ = reply.send(Err(error));
            reason
        }
    };
    sending.borrow_mut().remove(&id);
    send_state(&id, "ended", Some(&reason), None);
}

#[cfg(not(target_os = "ios"))]
fn send_state(id: &str, phase: &str, reason: Option<&str>, sas: Option<&str>) {
    emit(NativeEvent {
        kind: "cast_sending".into(),
        operation_id: id.into(),
        text: json!({ "phase": phase, "reason": reason, "sas": sas }).to_string(),
        ..Default::default()
    });
}

pub(super) fn error(status: Status) -> BridgeError {
    let (code, message) = match status {
        Status::CodeWrong => ("castCodeWrong", "The cast code is incorrect"),
        Status::CodeExpired => ("castCodeExpired", "The cast code has expired"),
        Status::Rejected => ("castRejected", "The cast request was declined"),
        Status::Replaced => ("replaced", "Another cast replaced this one"),
        Status::Busy => ("castBusy", "The device is unavailable to receive a cast"),
        Status::ReceiveDisabled => (
            "castReceiveDisabled",
            "The other device has not enabled receiving casts",
        ),
        Status::Unsupported => ("castUnsupported", "Casting this source is unsupported"),
        Status::PolicyDenied => ("castPolicyDenied", "The current policy blocks casting"),
        Status::AppClosed => ("nearAppClosed", "KubeDesk is not open on the other device"),
        _ => ("castUnreachable", "The cast device could not be reached"),
    };
    BridgeError::new(code, message)
}

pub(super) fn start_cause(cause: kd_core::Error) -> BridgeError {
    use kd_core::{Error, FeatureError};
    match &cause {
        Error::Session(
            FeatureError::Closed
            | FeatureError::Disconnected
            | FeatureError::EmptyChannel
            | FeatureError::Transport(_)
            | FeatureError::Io(_),
        ) => BridgeError::new("network", "The network connection was lost"),
        Error::Session(FeatureError::Authentication(_)) => {
            BridgeError::new("auth_failed", "Cast authentication failed")
        }
        _ => error(core::status(&cause)),
    }
}

pub(super) async fn register(incoming: Incoming, sessions: Sessions) -> Result<(), BridgeError> {
    register_receiver(incoming.session, sessions, &incoming.request.source_name).await
}

pub(super) async fn register_receiver(
    mut session: kd_core::RemoteSession,
    sessions: Sessions,
    source: &str,
) -> Result<(), BridgeError> {
    let inventory = displays(session.displays().await.map_err(kd_sdk::Error::from)?);
    let dedicated = session.second_screen();
    let diagnostics = session
        .take_diagnostics()
        .ok_or_else(|| error(Status::Unreachable))?;
    let mut presentation = diagnostics
        .video_presentation
        .ok_or_else(|| error(Status::Unreachable))?;
    let pen = diagnostics.second_screen_pen;
    let texture_id = texture::register_video().await?;
    presentation.set_decode_target(texture::target(texture_id));
    #[cfg(any(target_os = "android", target_os = "ios"))]
    if let Some(factory) = texture::mobile::decoder_factory(texture_id) {
        presentation.set_surface_decoder(factory);
    }
    let id = session.session_id().to_owned();
    let mut display = inventory.first().map(|display| display.id).unwrap_or(1);
    let stats = session.statistics();
    let permissions = assistance::permission_names(&session.permissions());
    let input_allowed = session.permissions().contains(&kd_sdk::Permission::Input);
    let info = SessionInfo {
        session_id: id.clone(),
        peer_id: session.peer().id.clone(),
        peer_name: session.peer().name.clone(),
        peer_platform: Some(core::platform_name(session.peer_platform()).into()),
        sas: session.peer().sas.clone(),
        texture_id,
        displays: inventory,
        input_allowed,
        password_saved: false,
        cursor_follow: false,
        app_managed_clipboard: Some(false),
        mac_shortcut_mapping: session.mac_shortcut_mapping(),
        remote_input_method: false,
        permissions,
        path: stats.path.as_str().into(),
        direct_route: stats.path.direct_route().map(|route| route.as_str().into()),
        bytes_sent: Some(stats.bytes_sent),
        bytes_received: Some(stats.bytes_received),
        workspace_capabilities: Vec::new(),
        supports_multiple_displays: Some(false),
        can_add_virtual_display: Some(false),
        video_codecs: None,
        game_mode: (dedicated.is_some() || session.game_mode().supported)
            .then(|| session.game_mode().into()),
        native_input_handle: None,
    };
    let (commands, mut inputs) = mpsc::channel::<ViewerCommand>(128);
    let (closes, mut close) = mpsc::unbounded_channel::<Reply<()>>();
    let (display_commands, mut display_requests) =
        mpsc::channel::<(display_controls::Request, Reply<String>)>(8);
    sessions.borrow_mut().insert(
        id.clone(),
        ViewerActor {
            commands,
            display_commands,
            closes,
            switch: None,
            match_gate: Rc::new(MatchGate::default()),
        },
    );
    let (kind, metadata) = if let Some(screen) = &dedicated {
        let mut metadata = super::second_screen::session_json(screen);
        metadata["supports_pen"] = json!(pen.is_some());
        ("second_screen_incoming", metadata)
    } else {
        (
            "cast_incoming",
            json!({ "source_name": source, "control_allowed": input_allowed }),
        )
    };
    emit(NativeEvent {
        kind: kind.into(),
        session_id: id.clone(),
        text: metadata.to_string(),
        session: Some(info),
        ..Default::default()
    });
    tokio::task::spawn_local(async move {
        let output =
            display_controls::Output::new(texture_id, &id, None, watch::channel(0).0, None);
        let mut events = session.events();
        if dedicated.is_some() {
            let snapshot = session.cursor_snapshot();
            if let Some(shape) = snapshot.shape {
                emit_cursor(&id, kd_sdk::SessionEvent::CursorShape(shape), false);
            }
            if let Some(position) = snapshot.position {
                emit_cursor(&id, kd_sdk::SessionEvent::CursorPosition(position), false);
            }
        }
        let mut keys = BTreeSet::new();
        let mut buttons = BTreeSet::new();
        if cfg!(any(target_os = "android", target_os = "ios"))
            && dedicated.is_none()
            && session.game_mode().supported
        {
            let _ = session.set_game_mode(true, 60).await;
        }
        let reply = loop {
            tokio::select! {
                queued = close.recv() => break queued,
                frame = presentation.recv() => match frame {
                    Some(frame) => output.present(frame),
                    None => break None,
                },
                event = events.recv() => match event {
                    Ok(kd_sdk::SessionEvent::Displays(list)) => {
                        if let Some(first) = list.displays.first() { display = first.id; }
                        emit(NativeEvent {
                            kind: "displays".into(), session_id: id.clone(), displays: Some(displays(list)), ..Default::default()
                        });
                    }
                    Ok(event @ (kd_sdk::SessionEvent::CursorShape(_) | kd_sdk::SessionEvent::CursorPosition(_) | kd_sdk::SessionEvent::CursorHidden)) => {
                        emit_cursor(&id, event, false);
                    },
                    Ok(kd_sdk::SessionEvent::Ended(_)) | Err(tokio::sync::broadcast::error::RecvError::Closed) => break None,
                    _ => {},
                },
                Some((_, reply)) = display_requests.recv() => { let _ = reply.send(Err(BridgeError::unsupported("cast display operation"))); },
                Some((command, reply, _)) = inputs.recv() => {
                    let result = if command.kind == "view_only" {
                        session.set_view_only(command.down).await.map_err(kd_sdk::Error::from).map_err(Into::into)
                    } else if command.kind == "game_mode" && cfg!(any(target_os = "android", target_os = "ios")) {
                        let result = session.set_game_mode(command.down, command.code).await
                            .map_err(kd_sdk::Error::from).map_err(Into::into);
                        if result.is_ok() {
                            emit(NativeEvent { kind: "game_mode".into(), session_id: id.clone(), game_mode: Some(session.game_mode().into()), ..Default::default() });
                        }
                        result
                    } else if command.kind == "pen" {
                        send_pen(pen.as_ref(), display, &command).await
                    } else if command.kind == "release" {
                        if let Some(pen) = &pen { let _ = pen.release().await; }
                        let keys = std::mem::take(&mut keys);
                        let buttons = std::mem::take(&mut buttons);
                        for code in keys { let _ = session.send_input(kd_sdk::InputEvent::Key { code, down: false }).await; }
                        for code in buttons {
                            if let Ok(button) = button(code) {
                                let _ = session.send_input(kd_sdk::InputEvent::MouseButton { button, down: false }).await;
                            }
                        }
                        Ok(())
                    } else if command.kind == "assistance" {
                        cast_audio(&session, &command.text).await
                    } else if command.kind == "display" && command.text.parse() == Ok(display) {
                        Ok(())
                    } else {
                        match controller_input(&command, display, &mut keys, &mut buttons) {
                            Ok(Some(input)) => session.send_input(input).await.map_err(kd_sdk::Error::from).map_err(Into::into),
                            Err(error) => Err(error),
                            Ok(None) => Err(BridgeError::unsupported("cast viewer operation")),
                        }
                    };
                    let _ = reply.send(result);
                }
            }
        };
        let local = reply.is_some();
        let reason = if local {
            "local"
        } else {
            session.close_reason().unwrap_or("remote")
        };
        let _ = session.close().await;
        output.close().await;
        sessions.borrow_mut().remove(&id);
        emit(NativeEvent {
            kind: "closed".into(),
            session_id: id,
            text: reason.into(),
            ..Default::default()
        });
        if let Some(reply) = reply {
            let _ = reply.send(Ok(()));
        }
    });
    Ok(())
}

async fn send_pen(
    pen: Option<&kd_sdk::unstable_internal::internal::kd_session::runtime::SecondScreenPen>,
    display_id: u64,
    command: &SessionCommand,
) -> Result<(), BridgeError> {
    use kd_core::internal::kd_proto::v1::{PenEvent, PenPhase};
    let pen = pen.ok_or_else(|| BridgeError::unsupported("second screen pen"))?;
    let invalid = || BridgeError::new("invalid_argument", "Invalid pen sample");
    let (pressure, tilt_x, tilt_y) = serde_json::from_str(&command.text).map_err(|_| invalid())?;
    let phase = PenPhase::try_from(command.code as i32)
        .ok()
        .filter(|phase| *phase != PenPhase::Unspecified)
        .ok_or_else(invalid)?;
    pen.send(PenEvent {
        display_id,
        x: command.x as f32,
        y: command.y as f32,
        phase: phase as i32,
        pressure,
        tilt_x,
        tilt_y,
    })
    .await
    .map_err(|error| kd_sdk::Error::from(kd_core::Error::from(error)).into())
}

async fn cast_audio(session: &kd_core::RemoteSession, payload: &str) -> Result<(), BridgeError> {
    let request = assistance::request(payload)?;
    if request.kind != "audio" {
        return Err(BridgeError::unsupported("cast assistance operation"));
    }
    let features = session.features();
    if let Some(volume) = request.volume {
        features
            .set_audio_volume(volume as f32)
            .map_err(kd_sdk::Error::from)?;
    }
    features
        .set_audio_enabled(request.enabled)
        .await
        .map_err(kd_sdk::Error::from)?;
    Ok(())
}
