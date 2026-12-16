//! Linux system service and per-login desktop helper.

mod broker;
mod consent;
mod desktop;
mod panel;
mod session;

use anyhow::{Result, ensure};
use clap::{Parser, Subcommand};
use kd_capture::{Capturer, DrmCapturer};
use kd_core::{
    HostConfig, HostPolicy, Node, NodeConfig, Permission, ServiceDesktop, ServiceDesktopAccess,
    internal::kd_session::runtime::{DisplayMap, HostResources, RegistryEncoderFactory},
};
use kd_input::{InputInjector, UinputInjector};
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

use crate::{config::Settings, control::Panel};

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
        #[arg(long)]
        drm: bool,
        #[arg(long)]
        clipboard_fd: Option<RawFd>,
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
                .block_on(LocalSet::new().run_until(async {
                    let result = run().await;
                    kd_core::internal::kd_rendezvous::shutdown_control_connections(
                        &tokio::runtime::Handle::current(),
                    );
                    result
                }))
        }
        Entry::Helper {
            fd,
            drm,
            clipboard_fd,
        } => tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()?
            .block_on(broker::run_helper(fd, drm, clipboard_fd)),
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
    drm_enabled: bool,
) -> (u64, ServiceDesktopAccess) {
    let Some(helper) = helper.filter(|helper| helper.current(seat, drm_enabled)) else {
        return (
            0,
            ServiceDesktopAccess::Unavailable(seat.unavailable_reason(drm_enabled)),
        );
    };
    let access = if seat.interactive() {
        ServiceDesktopAccess::Interactive
    } else {
        ServiceDesktopAccess::Locked
    };
    (helper.epoch, access)
}

fn drm_resources() -> kd_core::Result<HostResources> {
    let capturer = match DrmCapturer::new() {
        Ok(capturer) => capturer,
        Err(first) => {
            // A locked or idle desktop can switch its outputs off. A key press
            // wakes them; wait for the mode to come back and look again.
            if let Err(error) = wake_outputs() {
                tracing::warn!(%error, "could not wake the displays");
                return Err(kd_core::FeatureError::from(first).into());
            }
            let mut result = Err(first);
            for _ in 0..6 {
                std::thread::sleep(std::time::Duration::from_millis(500));
                result = DrmCapturer::new();
                if result.is_ok() {
                    break;
                }
            }
            result.map_err(kd_core::FeatureError::from)?
        }
    };
    let displays = DisplayMap::new(capturer.displays().map_err(kd_core::FeatureError::from)?)?;
    let rebuild_input = Box::new(|displays| -> kd_input::Result<Box<dyn InputInjector>> {
        Ok(Box::new(UinputInjector::new(displays)?))
    });
    Ok(HostResources {
        cursor: capturer.cursor_source(),
        capturer: Box::new(capturer),
        input: rebuild_input(displays.input_geometries()).map_err(kd_core::FeatureError::from)?,
        encoders: Box::new(RegistryEncoderFactory),
        rebuild_input,
    })
}

/// Presses Shift on a short-lived virtual keyboard, which wakes switched-off outputs.
fn wake_outputs() -> kd_input::Result<()> {
    let mut device = UinputInjector::new(vec![kd_input::DisplayGeometry {
        id: 0,
        pixel_width: 1,
        pixel_height: 1,
        scale_factor: 1.0,
        origin_x: 0.0,
        origin_y: 0.0,
    }])?;
    // The compositor needs a moment to open a new input device.
    std::thread::sleep(std::time::Duration::from_millis(400));
    let shift = kd_input::HidUsage::keyboard(0xe1);
    device.key(shift, true)?;
    device.key(shift, false)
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
    let (drm_capture, mut drm_enabled) = watch::channel(settings.drm_capture);
    let mut tasks = JoinSet::new();
    tasks.spawn(session::watch(seat));
    {
        let executable = executable.clone();
        let seats = seats.clone();
        let drm_enabled = drm_enabled.clone();
        tasks
            .spawn(async move { broker::supervise(&executable, seats, drm_enabled, helper).await });
    }
    let desktop = ServiceDesktop {
        state: Rc::new({
            let seats = seats.clone();
            let attached = attached.clone();
            let drm_enabled = drm_enabled.clone();
            move || {
                availability(
                    &seats.borrow(),
                    attached.borrow().as_ref(),
                    *drm_enabled.borrow(),
                )
            }
        }),
        open: Rc::new({
            let seats = seats.clone();
            let attached = attached.clone();
            let drm_enabled = drm_enabled.clone();
            let slot = Cell::new(0);
            move |epoch| {
                let helper = attached
                    .borrow()
                    .as_ref()
                    .filter(|helper| {
                        helper.epoch == epoch
                            && helper.current(&seats.borrow(), *drm_enabled.borrow())
                    })
                    .cloned();
                let slot = slot.replace(slot.get() + 1);
                Box::pin(async move {
                    let helper =
                        helper.ok_or_else(|| io::Error::from(io::ErrorKind::NotConnected))?;
                    helper.open(slot).await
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
            permissions: vec![
                Permission::View,
                Permission::Input,
                Permission::ClipboardRead,
                Permission::ClipboardWrite,
                Permission::Audio,
            ],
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
    panel.configure_drm_capture(data, drm_capture);
    let listener = panel::serve(socket, panel.clone(), seats.clone());
    tokio::pin!(listener);
    let mut last = None;
    let mut status = host.server_status();
    let mut host_events = host.subscribe();
    let result = loop {
        let (epoch, access) = availability(
            &seats.borrow_and_update(),
            attached.borrow_and_update().as_ref(),
            *drm_enabled.borrow_and_update(),
        );
        let next = (epoch, access);
        if last.replace(next).is_some_and(|previous| previous != next) {
            use kd_core::internal::kd_proto::v1::CloseReason;
            panel.clear_approvals();
            host.disconnect_all_with_reason(CloseReason::HostShutdown);
        }
        let seat = seats.borrow();
        let reason = match (access, &seat.desktop) {
            (ServiceDesktopAccess::Unavailable(_), Err(reason))
                if !(*drm_enabled.borrow() && seat.needs_drm()) =>
            {
                Some(*reason)
            }
            (ServiceDesktopAccess::Unavailable(_), _) => Some("Waiting for the desktop helper"),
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
            _ = drm_enabled.changed() => {}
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
