//! Linux system service and per-login desktop helper.

mod broker;
mod consent;
mod desktop;
mod panel;
mod session;

use anyhow::{Result, ensure};
use clap::{Parser, Subcommand};
use kd_core::{
    HostConfig, HostPolicy, Node, NodeConfig, Permission, ServiceDesktop, ServiceDesktopAccess,
};
use std::{
    cell::Cell,
    io,
    os::fd::RawFd,
    os::unix::fs::{DirBuilderExt, MetadataExt, PermissionsExt},
    path::Path,
    rc::Rc,
};
use tokio::{
    signal::unix::{SignalKind, signal},
    sync::watch,
    task::{JoinSet, LocalSet},
};
use tracing_subscriber::EnvFilter;

use crate::{config::Settings, control::Panel, proxy};

const DATA: &str = "/var/lib/kubedesk";
pub(crate) const PANEL_SOCKET: &str = "/run/kubedesk/panel.sock";
pub(crate) const UNIT: &str = "/usr/lib/systemd/system/kubedesk-agent.service";

#[derive(Parser)]
#[command(name = "kubedesk-agent", version)]
struct Args {
    #[arg(long, exclusive = true)]
    print_build_config: bool,
    #[command(subcommand)]
    command: Option<Entry>,
}

#[derive(Subcommand)]
enum Entry {
    /// Runs the foreground system service as root.
    Service,
    /// Serves one desktop over the inherited private socket.
    #[command(hide = true)]
    Helper {
        #[arg(long)]
        fd: RawFd,
    },
}

/// Dispatches the Linux service and its unprivileged desktop helper.
pub fn main() -> Result<()> {
    let args = Args::parse();
    if args.print_build_config {
        println!("{}", serde_json::to_string_pretty(kd_core::build_config())?);
        return Ok(());
    }
    let command = args
        .command
        .ok_or_else(|| anyhow::anyhow!("expected a service command"))?;
    tracing_subscriber::fmt()
        .with_env_filter(
            EnvFilter::try_from_default_env().unwrap_or_else(|_| EnvFilter::new("info")),
        )
        .with_writer(io::stderr)
        .with_ansi(false)
        .init();
    match command {
        Entry::Service => {
            ensure!(
                nix::unistd::geteuid().is_root(),
                "the system service requires root"
            );
            tokio::runtime::Builder::new_multi_thread()
                .enable_all()
                .build()?
                .block_on(LocalSet::new().run_until(run()))
        }
        Entry::Helper { fd } => tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()?
            .block_on(broker::run_helper(fd)),
    }
}

fn root_directory(path: &Path, mode: u32) -> Result<()> {
    match std::fs::DirBuilder::new().mode(mode).create(path) {
        Ok(()) => {}
        Err(error) if error.kind() == io::ErrorKind::AlreadyExists => {}
        Err(error) => return Err(error.into()),
    }
    let metadata = std::fs::symlink_metadata(path)?;
    ensure!(
        metadata.is_dir() && metadata.uid() == 0 && metadata.mode() & 0o022 == 0,
        "unsafe service directory: {}",
        path.display()
    );
    std::fs::set_permissions(path, std::fs::Permissions::from_mode(mode))?;
    Ok(())
}

fn availability(
    seat: &session::Seat,
    helper: Option<&broker::Attachment>,
) -> (u64, ServiceDesktopAccess) {
    let Some(helper) = helper.filter(|helper| helper.generation == seat.generation) else {
        return (0, ServiceDesktopAccess::Unavailable);
    };
    let access = if seat.interactive() {
        ServiceDesktopAccess::Interactive
    } else {
        ServiceDesktopAccess::Locked
    };
    (helper.epoch, access)
}

async fn run() -> Result<()> {
    let mut terminate = signal(SignalKind::terminate())?;
    let mut interrupt = signal(SignalKind::interrupt())?;
    let data = Path::new(DATA);
    let socket = Path::new(PANEL_SOCKET);
    root_directory(data, 0o700)?;
    root_directory(socket.parent().expect("panel socket directory"), 0o755)?;
    let settings = Settings::load(data)?;
    let node = Node::new(NodeConfig {
        service: true,
        data_dir: Some(data.into()),
        server: settings.server,
        proxy: settings.proxy,
        ..Default::default()
    })?;

    let executable = std::env::current_exe()?;
    let (seat, mut seats) = watch::channel(session::Seat::unavailable(
        "Waiting for the Linux login manager",
    ));
    let (helper, mut attached) = watch::channel(None);
    let mut tasks = JoinSet::new();
    tasks.spawn(session::watch(seat));
    {
        let executable = executable.clone();
        let seats = seats.clone();
        tasks.spawn(async move { broker::supervise(&executable, seats, helper).await });
    }
    let desktop = ServiceDesktop {
        state: Rc::new({
            let seats = seats.clone();
            let attached = attached.clone();
            move || availability(&seats.borrow(), attached.borrow().as_ref())
        }),
        open: Rc::new({
            let seats = seats.clone();
            let attached = attached.clone();
            let slot = Cell::new(0);
            move |epoch| {
                let generation = seats.borrow().generation;
                let helper = attached
                    .borrow()
                    .as_ref()
                    .filter(|helper| helper.epoch == epoch && helper.generation == generation)
                    .cloned();
                let slot = slot.replace(slot.get() + 1);
                Box::pin(async move {
                    let helper =
                        helper.ok_or_else(|| io::Error::from(io::ErrorKind::NotConnected))?;
                    proxy::resources_async(helper.rpc, slot).await
                })
            }
        }),
    };
    let config = HostConfig {
        id: settings.id,
        one_time: true,
        approval: kd_core::Approval::Mode(
            settings
                .unattended
                .unwrap_or_else(|| node.approval_mode(Default::default())),
        ),
        approval_mode_managed: settings.unattended.is_some(),
        security_overrides: settings.host_security,
        policy: HostPolicy {
            permissions: vec![Permission::View, Permission::Input],
            echo_chat: false,
            ..Default::default()
        },
        ..Default::default()
    };
    let host = tokio::select! {
        result = node.start_service_host(config, desktop, 12) => Rc::new(result?),
        _ = terminate.recv() => return Ok(()),
        _ = interrupt.recv() => return Ok(()),
    };
    tracing::info!(id = host.id(), fingerprint = node.fingerprint(), udp = ?node.local_addr().ok(), "host ready");
    let consent = consent::Consent::new(
        executable.with_file_name("kubedesk-approval"),
        seats.clone(),
    );
    let panel = Panel::start(&node, host.clone(), false, false, Rc::new(consent))?;
    let listener = panel::serve(socket, panel.clone(), seats.clone());
    tokio::pin!(listener);
    let mut last = None;
    let mut status = host.server_status();
    let mut host_events = host.subscribe();
    let result = loop {
        let (epoch, access) = availability(
            &seats.borrow_and_update(),
            attached.borrow_and_update().as_ref(),
        );
        let next = (epoch, access);
        if last.replace(next).is_some_and(|previous| previous != next) {
            use kd_core::internal::kd_proto::v1::CloseReason;
            panel.clear_approvals();
            host.disconnect_all_with_reason(CloseReason::HostShutdown);
        }
        let seat = seats.borrow();
        let reason = match (access, &seat.desktop) {
            (ServiceDesktopAccess::Unavailable, Ok(_)) => Some("Waiting for the desktop helper"),
            (ServiceDesktopAccess::Unavailable, Err(reason)) => Some(*reason),
            _ => None,
        };
        panel.service_desktop(reason);
        drop(seat);

        tokio::select! {
            result = &mut listener => break result,
            _ = terminate.recv() => break Ok(()),
            _ = interrupt.recv() => break Ok(()),
            _ = seats.changed() => {}
            _ = attached.changed() => {}
            Ok(()) = status.changed() => {
                tracing::info!(status = ?*status.borrow_and_update(), device = node.registered_id(), "server status changed");
            }
            event = host_events.recv() => match event {
                Ok(kd_core::HostEvent::SessionStarted { session_id, approval, .. }) =>
                    tracing::info!(%session_id, ?approval, "session started"),
                Ok(kd_core::HostEvent::SessionEnded { session_id, reason, .. }) =>
                    tracing::info!(%session_id, %reason, "session ended"),
                Ok(kd_core::HostEvent::Error(error)) => tracing::warn!(%error, "host operation failed"),
                _ => {}
            },
            _ = tasks.join_next() => break Err(io::Error::other("Linux desktop supervisor stopped")),
        }
    };
    host.shutdown().await?;
    tasks.shutdown().await;
    result?;
    Ok(())
}
