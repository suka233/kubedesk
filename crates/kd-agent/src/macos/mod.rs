use std::{
    cell::{Cell, RefCell},
    fs, io,
    os::unix::fs::{MetadataExt, PermissionsExt},
    path::{Path, PathBuf},
    rc::{Rc, Weak},
    sync::Arc,
    time::{Duration, Instant},
};

use anyhow::{Context, bail};
use base64::{Engine, prelude::BASE64_STANDARD};
use kd_agent::control::{Fallback, LocalListener, Panel, listen_unix};
use kd_core::{
    Approval, HostConfig, HostEvent, HostHandle, HostPolicy, Node, NodeConfig, Permission,
};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use tokio::{
    io::{AsyncBufReadExt, AsyncReadExt, AsyncWriteExt, BufReader},
    net::{UnixListener, UnixStream},
};

use crate::native_text::{APPROVAL_DELAY_SECS, Language};

mod screen_recording;

#[derive(Clone, Default, Deserialize, Serialize)]
#[serde(default, deny_unknown_fields)]
struct Config {
    enabled: bool,
    server: String,
    server_key: String,
    proxy: Option<String>,
}

pub fn main() -> anyhow::Result<()> {
    let mut args = std::env::args_os().skip(1).peekable();
    if args
        .next_if(|arg| arg == screen_recording::PROBE_ARG)
        .is_some()
    {
        if args.next().is_some() {
            bail!("screen recording probe takes no additional arguments");
        }
        std::process::exit(i32::from(!kd_sdk::permissions::screen_recording_granted()));
    }
    let replacement = args
        .next_if(|arg| arg == screen_recording::HANDOFF_ARG)
        .is_some();
    tracing_subscriber::fmt()
        .with_env_filter(tracing_subscriber::EnvFilter::from_default_env())
        .with_writer(io::stderr)
        .init();
    let mut directory = kd_sdk::default_data_dir(false)?.join("agent");
    while let Some(arg) = args.next() {
        match arg.to_str() {
            Some("--data-dir") => {
                directory = args.next().context("--data-dir needs a path")?.into()
            }
            Some("--service" | "--permissions") => {}
            Some("--print-build-config") => {
                println!("{}", serde_json::to_string(kd_sdk::build_config())?);
                return Ok(());
            }
            _ => {
                bail!("Usage: kubedesk-agent [--service | --permissions] [--data-dir <directory>]")
            }
        }
    }
    fs::create_dir_all(&directory)?;
    fs::set_permissions(&directory, fs::Permissions::from_mode(0o700))?;
    let lock = fs::OpenOptions::new()
        .create(true)
        .truncate(false)
        .read(true)
        .write(true)
        .open(directory.join("process.lock"))?;
    if replacement {
        screen_recording::wait_for_handoff()?;
    }
    if lock.try_lock().is_err() {
        return Ok(());
    }
    let handoff = kd_core::internal::kd_capture::run_macos_accessory(move || {
        kd_core::internal::prioritize_runtime_thread();
        kd_sdk::run(async {
            let result = serve(directory).await;
            kd_core::internal::kd_rendezvous::shutdown_control_connections(
                &tokio::runtime::Handle::current(),
            );
            result
        })?
    })??;
    drop(lock);
    // EOF lets the replacement compete for the lock only after cleanup.
    drop(handoff);
    Ok(())
}

struct Running {
    desk: Arc<Node>,
    handle: Rc<HostHandle>,
    update_gate: Arc<kd_core::UpdateGate>,
    events: tokio::sync::broadcast::Receiver<HostEvent>,
    panel: LocalListener,
    _state: Rc<Panel>,
}

struct NativeConsent {
    host: Weak<HostHandle>,
    uid: u32,
    attached: Cell<bool>,
    sessions: Cell<(usize, usize)>,
    controllers: RefCell<Vec<(String, String)>>,
    indicator: RefCell<Option<tokio::task::AbortHandle>>,
}
impl NativeConsent {
    async fn console_user(&self) -> bool {
        is_console_user(self.uid).await
    }

    fn indicator(&self) {
        if let Some(task) = self.indicator.borrow_mut().take() {
            task.abort();
        }
        let (active, agents) = self.sessions.get();
        if self.attached.get() || active == 0 {
            return;
        }
        let host = self.host.clone();
        let language = Language::current();
        let text = language.active(active, agents, 0, &self.controllers.borrow());
        let uid = self.uid;
        let task = tokio::task::spawn_local(async move {
            use kd_core::internal::kd_proto::v1::CloseReason;
            if !is_console_user(uid).await {
                if let Some(host) = host.upgrade() {
                    host.disconnect_all_with_reason(CloseReason::HostShutdown);
                }
                return;
            }
            let mut command = tokio::process::Command::new("/usr/bin/osascript");
            command.args(["-e", "on run argv\ndisplay dialog (item 1 of argv) with title (item 2 of argv) buttons {item 3 of argv} default button (item 3 of argv)\nend run", "--", &text, kd_core::build_config().product_name, language.disconnect()]).kill_on_drop(true);
            let reason = tokio::select! {
                output = command.output() => if output.is_ok_and(|output| output.status.success()) { CloseReason::DisconnectedByHost } else { CloseReason::EndedByPolicy },
                _ = async {
                    while is_console_user(uid).await { tokio::time::sleep(Duration::from_millis(100)).await; }
                } => CloseReason::HostShutdown,
            };
            // Closing or failing to show the indicator cannot leave control hidden.
            if let Some(host) = host.upgrade() {
                host.disconnect_all_with_reason(reason);
            }
        });
        *self.indicator.borrow_mut() = Some(task.abort_handle());
    }
}

async fn is_console_user(uid: u32) -> bool {
    tokio::fs::metadata("/dev/console")
        .await
        .is_ok_and(|console| console.uid() == uid)
}

impl Drop for NativeConsent {
    fn drop(&mut self) {
        if let Some(task) = self.indicator.get_mut().take() {
            task.abort();
        }
    }
}
#[async_trait::async_trait(?Send)]
impl Fallback for NativeConsent {
    async fn approve(&self, request: kd_core::ApprovalRequest) -> bool {
        let language = Language::current();
        let permissions = request
            .requested_permissions
            .iter()
            .map(|permission| permission.as_str_name().to_owned())
            .collect::<Vec<_>>();
        let text = language.approval(
            (&request.peer.name, &request.peer.id),
            &request.peer.fingerprint,
            &request.peer.sas,
            &permissions,
            &request
                .online_participants
                .iter()
                .map(|participant| participant.display_name.clone())
                .collect::<Vec<_>>(),
            request.first_contact,
        );
        self.console_user().await
            && native_consent(text, language, request.first_contact).await
            && self.console_user().await
    }

    async fn agent(&self, _: u64, method: String, params: Value) -> bool {
        let language = Language::current();
        self.console_user().await
            && native_consent(language.agent(&method, &params), language, false).await
            && self.console_user().await
    }
    fn controllers(&self, controllers: Vec<(String, String)>) {
        if *self.controllers.borrow() != controllers {
            *self.controllers.borrow_mut() = controllers;
            self.indicator();
        }
    }
    fn attached(&self, attached: bool) {
        self.attached.set(attached);
        self.indicator();
    }
    fn sessions(&self, active: usize, agents: usize) {
        if self.sessions.replace((active, agents)) != (active, agents) {
            self.indicator();
        }
    }
}
async fn native_consent(message: String, language: Language, first_contact: bool) -> bool {
    // Arguments are data passed to a fixed script, never interpolated into script source.
    let mut command = tokio::process::Command::new("/usr/bin/osascript");
    let title = kd_core::build_config().product_name;
    if first_contact {
        let buttons: Vec<_> = (0..=APPROVAL_DELAY_SECS)
            .map(|elapsed| language.approval_button(elapsed))
            .collect();
        command.args([
            "-l",
            "JavaScript",
            "-e",
            include_str!("first_contact.js"),
            "--",
            &message,
            title,
            language.deny(),
            &json!(buttons).to_string(),
        ]);
    } else {
        command.args(["-e", "on run argv\nset answer to display dialog (item 1 of argv) with title (item 2 of argv) buttons {item 3 of argv, item 4 of argv} default button (item 3 of argv) cancel button (item 3 of argv) giving up after 40\nif gave up of answer then return \"deny\"\nif button returned of answer is (item 4 of argv) then return \"allow\"\nreturn \"deny\"\nend run", "--", &message, title, language.deny(), language.allow()]);
    }
    let result =
        tokio::time::timeout(Duration::from_secs(45), command.kill_on_drop(true).output()).await;
    matches!(result, Ok(Ok(output)) if output.status.success() && output.stdout == b"allow\n")
}

async fn host(directory: &Path, config: &Config, online: bool) -> anyhow::Result<Running> {
    let app_data = directory
        .parent()
        .context("helper requires an application data directory")?;
    let server_key = if config.server_key.is_empty() {
        None
    } else {
        Some(
            BASE64_STANDARD
                .decode(&config.server_key)?
                .try_into()
                .map_err(|_| anyhow::anyhow!("server key must be 32 bytes"))?,
        )
    };
    if online && (config.server.is_empty() || server_key.is_none()) {
        bail!("configure a trusted server before enabling the service");
    }
    let node_config = NodeConfig {
        data_dir: Some(app_data.join("core")),
        server: Some(if online {
            config.server.clone()
        } else {
            String::new()
        }),
        server_key: if online { server_key } else { None },
        proxy: config.proxy.as_deref().map(str::parse).transpose()?,
        ..Default::default()
    };
    let desk = tokio::task::spawn_blocking(move || Node::new(node_config)).await??;
    let update_gate = Arc::new(kd_core::UpdateGate::default());
    desk.set_update_gate(update_gate.clone());
    let prefs = tokio::fs::read(app_data.join("desktop.json"))
        .await
        .ok()
        .and_then(|data| serde_json::from_slice::<Value>(&data).ok())
        .unwrap_or_default();
    let settings = &prefs["settings"];
    let approval = desk.approval_mode(kd_core::ApprovalMode::from_desktop_settings(settings));
    let allows = |name| {
        settings["permissions"]
            .as_array()
            .is_none_or(|permissions| permissions.iter().any(|permission| permission == name))
    };
    let permissions = [
        ("view", Permission::View),
        ("view", Permission::Chat),
        ("input", Permission::Input),
        ("input", Permission::Annotation),
        ("input", Permission::Privacy),
        ("voice", Permission::Voice),
    ]
    .into_iter()
    .filter_map(|(name, permission)| allows(name).then_some(permission))
    .chain([Permission::Camera])
    .collect();
    let handle = Rc::new(
        desk.host(HostConfig {
            one_time: true,
            approval: Approval::Mode(approval),
            agent_control: true,
            policy: HostPolicy {
                echo_chat: false,
                permissions,
                ..Default::default()
            },
            ..Default::default()
        })
        .await?,
    );
    if let Some(length) = settings["otpLength"]
        .as_u64()
        .filter(|length| (6..=32).contains(length))
    {
        handle.set_one_time_password_length(length as usize)?;
    }
    let events = handle.subscribe();
    let uid = tokio::fs::metadata(directory).await?.uid();
    let state = Panel::start(
        &desk,
        handle.clone(),
        false,
        false,
        Rc::new(NativeConsent {
            host: Rc::downgrade(&handle),
            uid,
            attached: Cell::new(false),
            sessions: Cell::new((0, 0)),
            controllers: RefCell::new(Vec::new()),
            indicator: RefCell::new(None),
        }),
    )?;
    state.use_shared_host_state();
    let panel = listen_unix(&directory.join("panel.sock"), state.clone(), move || {
        fs::metadata("/dev/console").is_ok_and(|console| console.uid() == uid)
    })?;
    Ok(Running {
        desk,
        handle,
        update_gate,
        events,
        panel,
        _state: state,
    })
}

async fn serve(directory: PathBuf) -> anyhow::Result<Option<UnixStream>> {
    let socket = directory.join("control.sock");
    if tokio::fs::try_exists(&socket).await? {
        tokio::fs::remove_file(&socket).await?;
    }
    let listener = UnixListener::bind(&socket)?;
    tokio::fs::set_permissions(&socket, fs::Permissions::from_mode(0o600)).await?;
    let config_path = directory.join("agent.json");
    let mut config: Config = match tokio::fs::read(&config_path).await {
        Ok(data) => serde_json::from_slice(&data)?,
        Err(e) if e.kind() == io::ErrorKind::NotFound => Config::default(),
        Err(e) => return Err(e.into()),
    };
    let mut running = None;
    let mut network_error = String::new();
    if config.enabled {
        network_error = start_running(&mut running, &directory, &config, None).await?;
    }
    let mut retry = tokio::time::interval(Duration::from_secs(10));
    retry.tick().await;
    let mut last_request = Instant::now();
    let mut sessions = std::collections::HashSet::new();
    let mut paused = false;
    let mut permission_probe = screen_recording::Probe::default();
    let mut terminated = tokio::signal::unix::signal(tokio::signal::unix::SignalKind::terminate())?;
    let replacement = loop {
        tokio::select! {
            accepted = listener.accept() => {
                last_request = Instant::now();
                let (stream, _) = accepted?;
                let uid = tokio::fs::metadata(&directory).await?.uid();
                if !stream.peer_cred().is_ok_and(|peer| peer.uid() == uid) {
                    continue;
                }
                let mut reader = BufReader::new(stream);
                let mut line = String::new();
                let mut stop_requested = false;
                let mut replacement = None;
                let request = tokio::time::timeout(Duration::from_secs(3), (&mut reader).take(65537).read_line(&mut line)).await;
                let result: anyhow::Result<Value> = async {
                    request.context("agent request timed out")??;
                    if line.len() > 65536 { bail!("agent request is too large"); }
                    let request: Value = serde_json::from_str(&line)?;
                    let method = request["method"].as_str().context("missing method")?;
                    match method {
                        "status" => {},
                        "updateActivity" => {
                            let (active, idle) = running.as_ref()
                                .map(|host| host.update_gate.activity())
                                .unwrap_or((0, Duration::from_secs(24 * 60 * 60)));
                            return Ok(json!({"active":active,"idleMillis":idle.as_millis()}));
                        },
                        "screenRecording" | "accessibility" => {
                            let permission = if method == "screenRecording" {
                                kd_sdk::permissions::SystemPermission::ScreenRecording
                            } else {
                                kd_sdk::permissions::SystemPermission::Accessibility
                            };
                            tokio::task::spawn_blocking(move || kd_sdk::permissions::request(permission)).await??;
                        },
                        "configure" => {
                            if config.enabled { bail!("stop the service before changing its server"); }
                            let server = request["server"].as_str().context("missing server")?;
                            let server_key = request["serverKey"].as_str().context("missing server pin")?;
                            let key = BASE64_STANDARD.decode(server_key)?.try_into().map_err(|_| anyhow::anyhow!("a verified server pin is required"))?;
                            kd_sdk::server_fingerprint(key)?;
                            let next = Config {
                                server: server.into(),
                                server_key: server_key.into(),
                                proxy: request_proxy(&request)?,
                                ..config.clone()
                            };
                            save(&config_path, &next).await?;
                            config = next;
                        },
                        "setProxy" => {
                            let proxy = request_proxy(&request)?;
                            if config.proxy != proxy {
                                let next = Config { proxy, ..config.clone() };
                                if config.enabled {
                                    running.as_ref().context("helper stopped")?.desk.require_settings_unlocked()?;
                                    let authorization = stop_running(&mut running).await?;
                                    if let Err(error) = save(&config_path, &next).await {
                                        network_error = start_running(&mut running, &directory, &config, authorization).await?;
                                        return Err(error);
                                    }
                                    config = next;
                                    network_error = start_running(&mut running, &directory, &config, authorization).await?;
                                } else {
                                    save(&config_path, &next).await?;
                                    config = next;
                                }
                            }
                        },
                        "enable" if !config.enabled => {
                            if config.server.is_empty() || config.server_key.is_empty() { bail!("configure a trusted server first"); }
                            let next = Config { enabled: true, ..config.clone() };
                            network_error = start_running(&mut running, &directory, &next, None).await?;
                            if let Err(error) = save(&config_path, &next).await {
                                stop_running(&mut running).await?;
                                return Err(error);
                            }
                            config = next;
                        },
                        "disable" if config.enabled => {
                            running.as_ref().context("helper stopped")?.desk.require_settings_unlocked()?;
                            let authorization = stop_running(&mut running).await?;
                            let next = Config { enabled: false, ..config.clone() };
                            if let Err(error) = save(&config_path, &next).await {
                                network_error = start_running(&mut running, &directory, &config, authorization).await?;
                                return Err(error);
                            }
                            config = next;
                            network_error.clear();
                        },
                        "enable" | "disable" => {},
                        "prepareUpdate" => {
                            stop_running(&mut running).await?;
                            paused = true;
                        },
                        "prepareBundleUpdate" => {
                            if let Some(host) = running.as_ref() {
                                let force = request["force"].as_bool().unwrap_or(false);
                                let quiet = if request["requireQuiet"].as_bool() == Some(true) {
                                    Duration::from_secs(3)
                                } else {
                                    Duration::ZERO
                                };
                                if !host.update_gate.lock_for_update(force, quiet) {
                                    return Ok(json!({"busy":true}));
                                }
                                if let Err(error) = host.handle.shutdown().await {
                                    host.update_gate.unlock();
                                    return Err(error.into());
                                }
                                if let Some(host) = running.take() {
                                    host.panel.shutdown().await;
                                }
                            }
                            stop_requested = true;
                            return Ok(json!({}));
                        },
                        "shutdownForUpdate" => {
                            if !paused { bail!("prepare the host for updating first"); }
                            stop_requested = true;
                        },
                        "stop" => {
                            if config.enabled { bail!("unregister and disable the service before stopping it"); }
                            stop_requested = true;
                        },
                        _ => bail!("unknown agent command"),
                    }
                    let permissions = tokio::task::spawn_blocking(kd_sdk::permissions::check).await?;
                    if method == "status" && !paused && permission_probe.needs_restart(
                        permissions.screen_recording, Instant::now(), screen_recording::probe(),
                    ).await {
                        match screen_recording::prepare_replacement().await {
                            Ok(handoff) => replacement = Some(handoff),
                            Err(error) => tracing::warn!(%error, "could not restart agent for screen recording"),
                        }
                    }
                    let instance = running.as_ref();
                    Ok(json!({"permissions": permissions, "enabled": config.enabled, "sharedHostState": true, "hasPassword": instance.is_some_and(|host| host.handle.has_fixed_password()), "deviceId": instance.and_then(|host| host.desk.registered_id()), "sessions": sessions.len(), "paused": paused, "error": network_error}))
                }.await;
                let response = match result { Ok(state) => json!({"ok":true,"state":state}), Err(error) => json!({"ok":false,"error":error.to_string()}) };
                let mut bytes = serde_json::to_vec(&response)?; bytes.push(b'\n');
                let _ = tokio::time::timeout(Duration::from_secs(3), reader.get_mut().write_all(&bytes)).await;
                if stop_requested || replacement.is_some() { break replacement; }
            },
            _ = retry.tick() => {
                if !config.enabled && last_request.elapsed() > Duration::from_secs(30) { break None; }
                if config.enabled && !network_error.is_empty() && !paused && sessions.is_empty()
                    && let Ok(authorization) = stop_running(&mut running).await
                {
                    network_error = start_running(&mut running, &directory, &config, authorization).await?;
                    if !network_error.is_empty() {
                        tracing::warn!(error = %network_error, "host registration will retry");
                    }
                }
            },
            event = async { running.as_mut().expect("running helper").events.recv().await }, if running.is_some() => {
                match event {
                    Ok(HostEvent::SessionStarted { session_id, .. }) => { sessions.insert(session_id); },
                    Ok(HostEvent::SessionEnded { session_id, .. }) => { sessions.remove(&session_id); },
                    Ok(_) => {},
                    Err(error) => { tracing::warn!(%error, "host event failed"); tokio::time::sleep(Duration::from_millis(100)).await; },
                }
            },
            _ = terminated.recv() => break None,
            _ = tokio::signal::ctrl_c() => break None,
        }
    };
    drop(listener);
    let shutdown: anyhow::Result<()> = async {
        let unlink = tokio::fs::remove_file(socket).await;
        if let Some(instance) = running {
            let stopped = instance.handle.shutdown().await;
            instance.panel.shutdown().await;
            stopped?;
        }
        unlink?;
        Ok(())
    }
    .await;
    match shutdown {
        Err(error) if replacement.is_some() => {
            tracing::warn!(%error, "cleanup failed while restarting agent");
        }
        result => result?,
    }
    Ok(replacement)
}

async fn stop_running(
    running: &mut Option<Running>,
) -> anyhow::Result<Option<kd_core::SettingsAuthorization>> {
    let Some(previous) = running.as_ref() else {
        return Ok(None);
    };
    let authorization = previous.desk.settings_authorization()?;
    previous.handle.shutdown_if_idle().await?;
    if let Some(previous) = running.take() {
        previous.panel.shutdown().await;
    }
    Ok(authorization)
}

async fn start_running(
    running: &mut Option<Running>,
    directory: &Path,
    config: &Config,
    authorization: Option<kd_core::SettingsAuthorization>,
) -> anyhow::Result<String> {
    let (next, error) = match host(directory, config, true).await {
        Ok(host) => (host, String::new()),
        Err(error) => (host(directory, config, false).await?, error.to_string()),
    };
    if let Some(authorization) = authorization {
        next.desk.resume_settings_authorization(authorization)?;
    }
    *running = Some(next);
    Ok(error)
}

fn request_proxy(request: &Value) -> anyhow::Result<Option<String>> {
    let url = match &request["proxy"] {
        Value::Null => return Ok(None),
        Value::String(url) => url,
        _ => bail!("expected a proxy URL"),
    };
    url.parse::<kd_core::ProxyConfig>()?;
    Ok(Some(url.clone()))
}

async fn save(path: &Path, config: &Config) -> anyhow::Result<()> {
    let path = path.to_owned();
    let config = config.clone();
    tokio::task::spawn_blocking(move || {
        let temp = path.with_extension("tmp");
        use std::io::Write;
        use std::os::unix::fs::OpenOptionsExt;
        let mut file = fs::OpenOptions::new()
            .create(true)
            .truncate(true)
            .write(true)
            .mode(0o600)
            .open(&temp)?;
        file.write_all(&serde_json::to_vec(&config)?)?;
        file.sync_all()?;
        fs::rename(temp, path)?;
        Ok(())
    })
    .await?
}
