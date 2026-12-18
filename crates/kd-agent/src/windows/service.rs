use super::{
    broker::Broker,
    process::{self, Token},
    sessions::{Catalog, Provider},
    tray::Ui,
};
use crate::{
    config::{Names, Settings},
    proxy,
};
use anyhow::Result;
use std::{
    collections::{BTreeSet, HashSet},
    ffi::OsString,
    path::PathBuf,
    rc::Rc,
    sync::{
        Arc, OnceLock,
        atomic::{AtomicBool, AtomicU64, Ordering},
    },
    time::Duration,
};
use tokio::sync::{mpsc, watch};
use windows_service::{
    define_windows_service,
    service::*,
    service_control_handler::{self, ServiceControlHandlerResult},
    service_dispatcher,
};

struct Launch {
    directory: PathBuf,
    temporary_parent: Option<(u32, u64)>,
}

#[derive(Default, Clone)]
struct SessionChanges {
    desktop_epoch: Arc<AtomicU64>,
    user_epoch: Arc<AtomicU64>,
    catalog: Arc<Catalog>,
}

static LAUNCH: OnceLock<Launch> = OnceLock::new();
define_windows_service!(ffi_main, service_main);

pub fn dispatch(directory: PathBuf) -> Result<()> {
    start(Launch {
        directory,
        temporary_parent: None,
    })
}

/// Runs the same service backend under the temporary service's SCM name.
pub fn dispatch_temporary(directory: PathBuf, parent: (u32, u64), log_id: &str) -> Result<()> {
    if let Err(error) = super::elevation::logging(log_id, "service") {
        logging(&directory)?;
        tracing::info!(%error, "could not open temporary service trace in Windows Temp");
    }
    tracing::info!("temporary service connecting to SCM");
    start(Launch {
        directory,
        temporary_parent: Some(parent),
    })
    .inspect_err(|error| tracing::info!(%error, "temporary service dispatcher failed"))
}

fn start(launch: Launch) -> Result<()> {
    let name = service_name(&launch);
    LAUNCH
        .set(launch)
        .map_err(|_| anyhow::anyhow!("service already initialized"))?;
    service_dispatcher::start(name, ffi_main)?;
    Ok(())
}

fn service_name(launch: &Launch) -> String {
    if launch.temporary_parent.is_some() {
        super::elevation::service_name()
    } else {
        Names::default().service
    }
}

fn status(state: ServiceState, failed: bool) -> ServiceStatus {
    ServiceStatus {
        service_type: ServiceType::OWN_PROCESS,
        current_state: state,
        controls_accepted: if state == ServiceState::Running {
            ServiceControlAccept::STOP
                | ServiceControlAccept::SHUTDOWN
                | ServiceControlAccept::SESSION_CHANGE
        } else {
            ServiceControlAccept::empty()
        },
        exit_code: ServiceExitCode::Win32(if failed { 1 } else { 0 }),
        checkpoint: 0,
        wait_hint: if matches!(
            state,
            ServiceState::StartPending | ServiceState::StopPending
        ) {
            Duration::from_secs(30)
        } else {
            Duration::ZERO
        },
        process_id: None,
    }
}

fn service_main(_: Vec<OsString>) {
    let Some(launch) = LAUNCH.get() else { return };
    let (sender, stopped) = watch::channel(false);
    let lifetime = sender.clone();
    let stop = Arc::new(AtomicBool::new(false));
    let sessions = SessionChanges::default();
    let changed = sessions.clone();
    let temporary = launch.temporary_parent.is_some();
    let handler = service_control_handler::register(service_name(launch), move |event| {
        match event {
            ServiceControl::Stop | ServiceControl::Shutdown => {
                // Keep desktop helpers alive until authenticated Close and input cleanup finish.
                sender.send_replace(true);
            }
            ServiceControl::SessionChange(event) => {
                if !matches!(
                    event.reason,
                    SessionChangeReason::SessionLock | SessionChangeReason::SessionUnlock
                ) {
                    let id = event.notification.session_id;
                    changed.catalog.changed(id, event.reason);
                    if temporary
                        || process::active_session() == Some(id)
                        || matches!(
                            event.reason,
                            SessionChangeReason::ConsoleConnect
                                | SessionChangeReason::ConsoleDisconnect
                        )
                    {
                        changed.user_epoch.fetch_add(1, Ordering::AcqRel);
                        changed.desktop_epoch.fetch_add(1, Ordering::AcqRel);
                    }
                }
            }
            ServiceControl::Interrogate => {}
            _ => return ServiceControlHandlerResult::NotImplemented,
        }
        ServiceControlHandlerResult::NoError
    });
    let handler = match handler {
        Ok(handler) => handler,
        Err(error) => {
            tracing::info!(%error, "could not register service control handler");
            return;
        }
    };
    let _ = handler.set_service_status(status(ServiceState::StartPending, false));
    let result = (|| -> Result<()> {
        let directory = launch.directory.clone();
        if temporary {
            kd_core::prepare_data_directory(&directory, true)?;
            tracing::info!("temporary service validating runtime privileges");
        } else {
            logging(&directory)?;
        }
        Token::current()?.enable_service_privileges()?;
        let runtime = tokio::runtime::Builder::new_multi_thread()
            .enable_all()
            .build()?;
        let local = tokio::task::LocalSet::new();
        kd_core::internal::prioritize_runtime_thread();
        kd_core::internal::start_runtime_watchdog(&local);
        local.block_on(&runtime, async {
            let temporary = if let Some(parent) = launch.temporary_parent {
                handler.set_service_status(status(ServiceState::Running, false))?;
                tracing::info!("temporary service running; waiting for portable host handoff");
                Some(super::elevation::await_activation(&directory, parent, lifetime).await?)
            } else {
                None
            };
            let result = run(
                directory,
                stopped,
                stop.clone(),
                sessions,
                temporary,
                || {
                    if launch.temporary_parent.is_none() {
                        handler.set_service_status(status(ServiceState::Running, false))?;
                    }
                    Ok(())
                },
            )
            .await;
            kd_core::internal::kd_rendezvous::shutdown_control_connections(
                &tokio::runtime::Handle::current(),
            );
            result
        })
    })();
    stop.store(true, Ordering::Release);
    if let Err(error) = &result {
        tracing::error!(error = %format_args!("{error:#}"), "service stopped with an error");
    } else if temporary {
        tracing::info!("temporary service stopped");
    }
    let _ = handler.set_service_status(status(ServiceState::StopPending, result.is_err()));
    let _ = handler.set_service_status(status(ServiceState::Stopped, result.is_err()));
}

pub fn foreground(directory: PathBuf) -> Result<()> {
    logging(&directory)?;
    Token::current()?.enable_service_privileges()?;
    let runtime = tokio::runtime::Builder::new_multi_thread()
        .enable_all()
        .build()?;
    let (sender, stopped) = watch::channel(false);
    let stop = Arc::new(AtomicBool::new(false));
    runtime.spawn(async move {
        let _ = tokio::signal::ctrl_c().await;
        sender.send_replace(true);
    });
    let local = tokio::task::LocalSet::new();
    kd_core::internal::prioritize_runtime_thread();
    kd_core::internal::start_runtime_watchdog(&local);
    let result = local.block_on(
        &runtime,
        run(
            directory,
            stopped,
            stop.clone(),
            SessionChanges::default(),
            None,
            || Ok(()),
        ),
    );
    kd_core::internal::kd_rendezvous::shutdown_control_connections(runtime.handle());
    stop.store(true, Ordering::Release);
    result
}

fn logging(directory: &std::path::Path) -> Result<()> {
    kd_core::prepare_data_directory(directory, true)?;
    crate::diagnostics::init_file(directory)
}

async fn run(
    directory: PathBuf,
    mut stopped: watch::Receiver<bool>,
    stop: Arc<AtomicBool>,
    sessions: SessionChanges,
    temporary: Option<super::elevation::HostOptions>,
    ready: impl FnOnce() -> Result<()>,
) -> Result<()> {
    let settings = Settings::load(&directory)?;
    let mut node_config = kd_core::NodeConfig {
        service: true,
        data_dir: Some(directory.clone()),
        server: settings.server.clone(),
        proxy: settings.proxy.clone(),
        ..Default::default()
    };
    if let Some(options) = &temporary {
        node_config.server = Some(options.server.clone());
        node_config.server_key = options.pin;
        node_config.proxy = options.proxy.as_deref().map(str::parse).transpose()?;
        if let Some(listen) = options.listen {
            node_config.listen = listen;
        }
        tracing::info!("temporary service starting with the portable identity and route");
    }
    let node = kd_core::Node::new(node_config)?;
    if temporary.is_none() {
        super::updates::cleanup_stages(&directory);
    }
    let update_gate = Arc::new(kd_core::UpdateGate::default());
    node.set_update_gate(update_gate.clone());
    tracing::info!("Windows service starting");
    let user_epoch = sessions.user_epoch;
    let rpc = Broker::start(
        stop.clone(),
        sessions.desktop_epoch.clone(),
        directory.clone(),
    )?;
    let (disconnect_tx, mut disconnect_rx) = mpsc::unbounded_channel();
    let ui = Ui::start(stop.clone(), sessions.desktop_epoch, disconnect_tx)?;
    let windows_sessions =
        temporary
            .is_none()
            .then(|| -> Rc<dyn kd_core::WindowsSessionProvider> {
                Rc::new(Provider::new(
                    sessions.catalog.clone(),
                    stop.clone(),
                    directory.clone(),
                    rpc.clone(),
                ))
            });
    let assistance = proxy::Assistance::new(rpc.clone());
    let next_slot = Arc::new(AtomicU64::new(1));
    let user = super::user::Resources::new(stop.clone(), user_epoch.clone(), &directory);
    let _user_supervisor = user.supervise();
    let kvm = if temporary.is_none() {
        let desktop = (rpc.clone(), user.clone());
        node.start_service_kvm(move || {
            Box::new(super::kvm::ServiceDesktop::new(desktop.0, desktop.1))
        })
        .inspect_err(|error| tracing::warn!(%error, "input sharing service unavailable"))
        .ok()
    } else {
        None
    };
    let agent_rpc = rpc.clone();
    let agent_slots = next_slot.clone();
    let allow_no_user = settings.agent.allow_no_user;
    let agent_backend: kd_core::AgentBackendFactory = Rc::new(move || {
        Ok(Box::new(super::agent::Backend::new(
            agent_rpc.clone(),
            agent_slots.fetch_add(1, Ordering::Relaxed),
            allow_no_user,
        )?))
    });
    let resources: kd_core::ResourceFactory =
        Rc::new(move || proxy::resources(rpc.clone(), next_slot.fetch_add(1, Ordering::Relaxed)));
    if *stopped.borrow() {
        return Ok(());
    }
    ready()?;
    let mut active = HashSet::new();
    use kd_core::internal::kd_session::runtime::{ElevationResume, HostElevation};
    let elevation = temporary.as_ref().map(|options| {
        let grants = options
            .controller_grants
            .iter()
            .filter_map(|grant| kd_core::Permission::try_from(*grant).ok())
            .collect();
        HostElevation::Administrator(Some(Arc::new(ElevationResume::new(
            options.controller_key,
            grants,
        ))))
    });
    loop {
        if *stopped.borrow() {
            return Ok(());
        }
        let config = kd_core::HostConfig {
            agent: settings.agent.clone(),
            agent_control: temporary.is_none(),
            one_time: temporary.is_none(),
            agent_backend: Some(agent_backend.clone()),
            id: settings.id.clone(),
            security_overrides: if temporary.is_some() {
                // The portable recording directory is user-configured.
                kd_core::HostSecurityOverrides {
                    recording_directory: Some(String::new()),
                    ..Default::default()
                }
            } else {
                settings.host_security.clone()
            },
            approval: kd_core::Approval::Mode(if temporary.is_some() {
                kd_core::ApprovalMode::AlwaysConfirm
            } else {
                settings
                    .unattended
                    .unwrap_or_else(|| node.approval_mode(Default::default()))
            }),
            approval_mode_managed: settings.unattended.is_some(),
            resources: Some(resources.clone()),
            windows_sessions: windows_sessions.clone(),
            workspace_provider: temporary.is_some().then(|| user.clone() as _),
            assistance: kd_core::internal::kd_session::runtime::FeatureOptions {
                availability: Some(user.clone()),
                annotation: kd_assist::annotation::supported().then(|| {
                    if windows_sessions.is_some() {
                        kd_core::AnnotationHost::for_windows_sessions()
                    } else {
                        kd_core::AnnotationHost::new(user.annotation())
                    }
                }),
                audio: assistance.clone(),
                voice: None,
                system: assistance.clone(),
                elevation: elevation.clone(),
                ..Default::default()
            },
            policy: kd_core::HostPolicy {
                echo_chat: false,
                permissions: if let Some(options) = &temporary {
                    options.permissions()
                } else {
                    let mut grants = vec![
                        kd_core::Permission::View,
                        kd_core::Permission::Input,
                        kd_core::Permission::Annotation,
                        kd_core::Permission::Chat,
                        kd_core::Permission::Audio,
                        kd_core::Permission::Restart,
                        kd_core::Permission::Privacy,
                        kd_core::Permission::FileRead,
                        kd_core::Permission::FileWrite,
                        kd_core::Permission::ClipboardRead,
                        kd_core::Permission::ClipboardWrite,
                        kd_core::Permission::Terminal,
                        kd_core::Permission::Tunnel,
                    ];
                    if settings.allow_voice.unwrap_or(true) {
                        grants.push(kd_core::Permission::Voice);
                    }
                    if settings.allow_camera.unwrap_or(true) {
                        grants.push(kd_core::Permission::Camera);
                    }
                    grants
                },
                file_root: settings.file_root.clone(),
                ..Default::default()
            },
            ..Default::default()
        };
        let hosting = tokio::select! {
            result = async {
                if temporary.is_some() {
                    node.host(config).await
                } else {
                    node.start_host_retrying(config, 12).await.map(|(host, _)| host)
                }
            } => result,
            _ = stopped.changed() => return Ok(()),
        };
        let host = match hosting {
            Ok(host) => host,
            Err(error) => {
                tracing::warn!(%error, "host registration unavailable; retrying");
                tokio::select! { _ = stopped.changed() => return Ok(()), _ = tokio::time::sleep(Duration::from_secs(3)) => continue }
            }
        };
        tracing::info!(id = host.id(), fingerprint = node.fingerprint(), udp = ?node.local_addr().ok(), "host ready");
        if let Some(options) = &temporary {
            host.set_lan_discovery_async(options.lan_discovery).await?;
            super::elevation::online(&directory)?;
            tracing::info!("temporary service signalled that the portable identity is online");
        }
        let host = Rc::new(host);
        let panel = if temporary.is_none() {
            Some(crate::control::Panel::start(
                &node,
                host.clone(),
                settings.agent.enabled,
                false,
                Rc::new(ui.clone()),
            )?)
        } else {
            None
        };
        let control_task = panel.as_ref().map(|panel| {
            tokio::task::spawn_local(super::control::serve(
                Rc::clone(panel),
                stop.clone(),
                user_epoch.clone(),
                sessions.catalog.clone(),
                Rc::new(super::updates::Installer::new(
                    directory.clone(),
                    host.clone(),
                    update_gate.clone(),
                )),
            ))
        });
        let mut host_events = host.subscribe();
        let mut server_status = host.server_status();
        log_server_status(&server_status.borrow_and_update(), host.id());
        let mut network_tick = tokio::time::interval(Duration::from_secs(1));
        let mut network_check = tokio::task::JoinSet::new();
        let mut addresses = None;
        let mut agent_events = host.agent_events();
        let mut agents = HashSet::new();
        let mut console_agent_sessions = HashSet::<String>::new();
        let mut paused_agents = HashSet::new();
        let mut console_epoch = user_epoch.load(Ordering::Acquire);
        let mut lifecycle = tokio::time::interval(Duration::from_millis(100));
        loop {
            tokio::select! {
                biased;
                _ = stopped.changed() => {
                    if let Some(kvm) = &kvm {
                        kvm.set_policy_allowed(false);
                    }
                    host.shutdown().await?;
                    return Ok(());
                }
                _ = network_tick.tick(), if node.server_address().is_some() => {
                    if network_check.is_empty() {
                        network_check.spawn_blocking(kd_core::internal::kd_overlay::interfaces);
                    }
                }
                Some(Ok(Ok(interfaces))) = network_check.join_next(), if !network_check.is_empty() => {
                    let current: BTreeSet<_> = interfaces.into_iter().map(|interface| interface.address).collect();
                    if addresses.replace(current.clone()).is_some_and(|previous| previous != current) {
                        node.network_changed();
                    }
                }
                Ok(()) = server_status.changed() => {
                    let status = server_status.borrow_and_update().clone();
                    log_server_status(&status, node.registered_id().as_deref());
                }
                _ = lifecycle.tick() => {
                    let current = user_epoch.load(Ordering::Acquire);
                    if current != console_epoch {
                        console_epoch = current;
                        if temporary.is_some() {
                            host.disconnect_all_with_reason(kd_core::internal::kd_proto::v1::CloseReason::HostShutdown);
                        } else {
                            for id in &console_agent_sessions { host.disconnect_session(id); }
                        }
                    }
                }
                Some(()) = disconnect_rx.recv() => host.disconnect_all(),
                event=agent_events.recv()=>match event {
                    Ok(kd_core::AgentEvent::Started {session_id})=>{agents.insert(session_id);ui.set_agents(agents.len(),paused_agents.len());}
                    Ok(kd_core::AgentEvent::Stopped {session_id})=>{agents.remove(&session_id);paused_agents.remove(&session_id);ui.set_agents(agents.len(),paused_agents.len());}
                    Ok(kd_core::AgentEvent::Paused {session_id})=>{paused_agents.insert(session_id);ui.set_agents(agents.len(),paused_agents.len());}
                    Ok(kd_core::AgentEvent::Resumed {session_id})=>{paused_agents.remove(&session_id);ui.set_agents(agents.len(),paused_agents.len());}
                    // The tray dialog times out to deny; a late answer is ignored by the core.
                    Ok(_)=>{}
                    Err(_)=>{host.disconnect_all();agents.clear();paused_agents.clear();ui.set_agents(0,0);}
                },
                event = host_events.recv() => match event {
                    Ok(kd_core::HostEvent::ConnectionRequest(request)) if temporary.is_some() => {
                        let host = host.clone();
                        let ui = ui.clone();
                        tokio::task::spawn_local(async move {
                            let id = request.request_id;
                            let lifetime = request.clone();
                            let allow = tokio::select! {
                                biased;
                                _ = lifetime.closed() => return,
                                allow = ui.approve(request) => allow,
                            };
                            host.approve(id, allow);
                        });
                    }
                    Ok(kd_core::HostEvent::SessionStarted { session_id, peer, path, permissions, .. }) => {
                        tracing::info!(%session_id, peer = %peer.id, ?path, "session started");
                        if permissions.contains(&kd_core::Permission::Agent) { console_agent_sessions.insert(session_id.clone()); }
                        active.insert(session_id); ui.set_active(active.len());
                    }
                    Ok(kd_core::HostEvent::SessionEnded { session_id, peer_id, reason, .. }) => {
                        tracing::info!(%session_id, peer = %peer_id, %reason, "session ended");
                        console_agent_sessions.remove(&session_id);
                        active.remove(&session_id); ui.set_active(active.len());
                    }
                    Ok(kd_core::HostEvent::Error(error)) => tracing::warn!(%error, "host operation failed"),
                    Ok(kd_core::HostEvent::Offline) => tracing::info!("server connection disconnected"),
                    Ok(kd_core::HostEvent::Online) => tracing::info!("server connection restored"),
                    Ok(_) => {},
                    Err(tokio::sync::broadcast::error::RecvError::Lagged(count)) => { tracing::warn!(count, "host events lost; disconnecting sessions"); host.disconnect_all(); active.clear(); console_agent_sessions.clear(); ui.set_active(0); }
                    Err(tokio::sync::broadcast::error::RecvError::Closed) => break,
                }
            }
        }
        if let Some(task) = control_task {
            task.abort();
        }
        drop(panel);
        host.shutdown().await?;
    }
}

fn log_server_status(status: &kd_core::HostServerStatus, id: Option<&str>) {
    use kd_core::HostServerStatus;
    match status {
        HostServerStatus::Offline => tracing::info!("server connection offline"),
        HostServerStatus::Online => tracing::info!(id, "server registration online"),
        HostServerStatus::Connecting { retry_at: None } => {
            tracing::info!("server reconnect attempt")
        }
        HostServerStatus::Connecting { retry_at: Some(_) } => {
            tracing::info!(
                retry_at_ms = status.retry_at_ms(),
                "server reconnect scheduled"
            );
        }
        HostServerStatus::Error { code, message } => {
            tracing::warn!(%code, %message, "server automatic reconnect stopped");
        }
    }
}
