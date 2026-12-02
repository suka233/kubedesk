use std::{
    path::{Path, PathBuf},
    sync::Arc,
    time::Duration,
};

use anyhow::{Context, Result, ensure};
use clap::{Args, Subcommand};
use kd_sdk::{
    Approval, CameraDevice, CameraError, CameraFrame, CameraHandle, CameraPhase, CameraState,
    ConnectOptions, HostEvent, HostHandle, HostOptions, HostPolicy, KubeDesk, Permission,
    SyntheticCamera,
};

use super::{ClientConfig, Connection};

#[derive(Subcommand)]
pub(super) enum Command {
    /// List cameras and reported resolutions.
    List(Connection),
    /// Request consent, save a PNG from one camera, and close it.
    Snapshot(Snapshot),
    /// Open, switch and close two synthetic cameras over a local connection.
    Loopback(Loopback),
}

#[derive(Args)]
pub(super) struct Snapshot {
    #[command(flatten)]
    connection: Connection,
    /// Device number returned by camera list.
    #[arg(long)]
    device: u32,
    /// New PNG output file.
    #[arg(long)]
    output: PathBuf,
}

#[derive(Args)]
pub(super) struct Loopback {
    /// Select the synthetic camera backend.
    #[arg(long, required = true)]
    synthetic: bool,
    /// New PNG files for the two cameras.
    #[arg(long, num_args = 2, required = true, value_names = ["FIRST", "SECOND"])]
    output: Vec<PathBuf>,
}

pub(super) async fn run(config: ClientConfig, command: Command) -> Result<()> {
    let (mut connection, snapshot) = match command {
        Command::Loopback(args) => return loopback(args).await,
        Command::List(connection) => (connection, None),
        Command::Snapshot(args) => (args.connection, Some((args.device, args.output))),
    };
    ensure!(
        connection.agent_token.is_none(),
        "camera access requires a desktop session"
    );
    let desk = super::builder(config, connection.server.take()).build()?;
    let mut options = super::options(&mut connection);
    options.permissions = vec![Permission::Camera];
    let mut session = super::connect_session(&desk, &connection, options).await?;
    let camera = session
        .camera()
        .context("peer does not support camera viewing")?;
    let result = if let Some((device, path)) = snapshot {
        camera.open(device).await.map_err(error)?;
        let result = async {
            let frame = wait_frame(&camera, device).await?;
            save(&path, &frame)
        }
        .await;
        let close = camera.close().await.map_err(error);
        result.and(close)
    } else {
        camera.list().await.map_err(error).map(print_devices)
    };
    let closed = session.close().await;
    result?;
    closed?;
    Ok(())
}

async fn loopback(args: Loopback) -> Result<()> {
    ensure!(args.synthetic, "select the synthetic camera source");
    let [first, second] = args.output.as_slice() else {
        anyhow::bail!("two output files are required");
    };
    ensure!(
        first != second && !first.exists() && !second.exists(),
        "use two new output files"
    );
    let root = tempfile::tempdir()?;
    let node = |name| {
        KubeDesk::builder()
            .data_dir(root.path().join(name))
            .listen("127.0.0.1:0".parse().expect("literal address"))
            .server("")
            .build()
    };
    let (provider, receiver) = (node("host")?, node("controller")?);
    let mut host = provider
        .host(HostOptions {
            approval: Approval::Auto,
            pattern: true,
            policy: HostPolicy {
                permissions: vec![Permission::Camera],
                ..Default::default()
            },
            assistance: kd_sdk::AssistanceOptions {
                camera: Some(Arc::new(SyntheticCamera)),
                ..Default::default()
            },
            ..Default::default()
        })
        .await?;
    let mut session = receiver
        .connect_direct(
            provider.local_addr()?,
            Some(provider.public_key()),
            ConnectOptions {
                permissions: vec![Permission::Camera],
                ..Default::default()
            },
        )
        .await?;
    let host_id = tokio::time::timeout(Duration::from_secs(5), async {
        loop {
            if let HostEvent::SessionStarted { session_id, .. } = host.next_event().await? {
                return Ok::<_, kd_sdk::Error>(session_id);
            }
        }
    })
    .await??;
    let local = host.camera(&host_id).context("host camera")?;
    let remote = session.camera().context("controller camera")?;
    let cameras = remote.list().await.map_err(error)?;
    ensure!(cameras.len() == 2, "expected two synthetic cameras");
    print_devices(cameras);
    ensure!(
        !session.permissions().contains(&Permission::Camera),
        "camera was granted before consent"
    );

    remote.open(1).await.map_err(error)?;
    let first_request = consent(&local, 1).await?;
    let frame = wait_frame(&remote, 1).await?;
    ensure!((frame.pixels.width, frame.pixels.height) == (320, 240));
    save(first, &frame)?;

    remote.switch(2).await.map_err(error)?;
    let second_request = consent(&local, 2).await?;
    ensure!(
        second_request > first_request,
        "switch must obtain fresh consent"
    );
    let frame = wait_frame(&remote, 2).await?;
    ensure!((frame.pixels.width, frame.pixels.height) == (640, 360));
    save(second, &frame)?;
    remote.close().await.map_err(error)?;
    ensure!(local.state().phase == CameraPhase::Idle && remote.state().phase == CameraPhase::Idle);
    ensure!(
        remote.frames().borrow().is_none() && !session.permissions().contains(&Permission::Camera)
    );

    session.close().await?;
    host.stop().await?;
    println!("Synthetic camera loopback complete.");
    Ok(())
}

async fn consent(camera: &CameraHandle, device: u32) -> Result<u64> {
    let mut changes = camera.changes();
    let state = *tokio::time::timeout(
        Duration::from_secs(5),
        changes.wait_for(|state| {
            state.phase == CameraPhase::AwaitingConsent && state.device_id == device
        }),
    )
    .await??;
    camera.answer(state.id, true).map_err(error)?;
    Ok(state.id)
}

async fn wait_frame(camera: &CameraHandle, device: u32) -> Result<Arc<CameraFrame>> {
    let mut states = camera.changes();
    let mut frames = camera.frames();
    let request = camera.state().id;
    tokio::time::timeout(Duration::from_secs(77), async {
        tokio::select! {
            biased;
            terminal = states.wait_for(|state| state.id == request && state.phase == CameraPhase::Idle) => {
                let terminal = *terminal?;
                Err(error(terminal.error.unwrap_or(CameraError::Unavailable)))
            }
            frame = frames.wait_for(|frame| frame.as_ref().is_some_and(|frame| frame.display_id == u64::from(device))) => {
                frame?.clone().context("camera produced no snapshot")
            }
        }
    }).await?
}

fn save(path: &Path, frame: &CameraFrame) -> Result<()> {
    super::validation::bgra_snapshot(
        path,
        kd_sdk::camera_frame_bgra(frame)?,
        frame.pixels.width,
        frame.pixels.height,
    )
}

fn error(error: CameraError) -> anyhow::Error {
    anyhow::anyhow!("{}: {error}", error.code())
}

fn print_devices(devices: Vec<CameraDevice>) {
    for device in devices {
        let resolutions = device
            .resolutions
            .iter()
            .map(|size| format!("{}x{}", size.width, size.height))
            .collect::<Vec<_>>()
            .join(", ");
        println!("{}\t{}\t{}", device.id, device.name, resolutions);
    }
}

pub(super) fn print_state(session: &str, state: CameraState) {
    println!(
        "Camera session={session} request={} device={} phase={:?} error={}",
        state.id,
        state.device_id,
        state.phase,
        state.error.map_or("", CameraError::code)
    );
    if state.phase == CameraPhase::AwaitingConsent {
        println!(
            "Use camera-allow {session} {} or camera-deny {session} {}",
            state.id, state.id
        );
    }
}

pub(super) async fn host_command(
    host: &HostHandle,
    action: &str,
    session: &str,
    value: &str,
) -> Result<()> {
    let camera = host.camera(session).context("no camera-capable session")?;
    if action == "camera-stop" {
        camera.close().await.map_err(error)
    } else {
        camera
            .answer(value.parse()?, action == "camera-allow")
            .map_err(error)
    }
}
