use super::*;
use kd_sdk::{Permission, PowerAction};

#[derive(Args)]
pub struct Audio {
    #[command(flatten)]
    pub connection: Connection,
    #[arg(long, default_value_t = 1.0)]
    pub volume: f32,
    #[arg(long, default_value_t = 10)]
    pub duration: u64,
}
#[derive(Args)]
pub struct Privacy {
    #[command(flatten)]
    pub connection: Connection,
    #[arg(long)]
    pub block_input: bool,
    #[arg(long, default_value_t = 10)]
    pub duration: u64,
}
#[derive(Args)]
pub struct Annotate {
    #[command(flatten)]
    pub connection: Connection,
    /// Wire display ID. Defaults to the primary display.
    #[arg(long)]
    pub display: Option<u64>,
    /// Delay before fading, in milliseconds. Zero keeps the ink visible.
    #[arg(long, default_value_t = 0)]
    pub fade_after_ms: u32,
    /// How long to leave the session open for visual verification.
    #[arg(long, default_value_t = 15)]
    pub duration: u64,
}
#[derive(Args)]
pub struct Record {
    #[command(flatten)]
    pub connection: Connection,
    /// Recording path. The negotiated codec selects the extension.
    pub output: PathBuf,
    /// Include authorized remote audio in the recording.
    #[arg(long)]
    pub audio: bool,
    #[arg(long, default_value_t = 10)]
    pub duration: u64,
}
#[derive(Args)]
pub struct Restart {
    #[command(flatten)]
    pub connection: Connection,
    #[arg(long, default_value_t = 180)]
    pub timeout: u64,
    #[arg(long)]
    pub no_reconnect: bool,
}
#[derive(Args)]
pub struct Elevate {
    #[command(flatten)]
    pub connection: Connection,
    #[arg(long, default_value_t = 120)]
    pub timeout: u64,
    /// Hold the reconnected session open for this many seconds.
    #[arg(long, default_value_t = 0)]
    pub duration: u64,
}
#[derive(Args)]
pub struct Guest {
    pub id: String,
    #[arg(long)]
    pub server: String,
    #[arg(long, env = "KD_API_TOKEN", hide_env_values = true)]
    pub token: String,
    #[arg(long, value_delimiter = ',', default_value = "view,chat")]
    pub scopes: Vec<String>,
    #[arg(long, default_value_t = 300)]
    pub ttl: u64,
}
async fn open(
    config: crate::ClientConfig,
    connection: &mut Connection,
    permissions: Vec<Permission>,
) -> Result<(KubeDesk, kd_sdk::RemoteSession, ConnectOptions)> {
    let desk = builder(config, connection.server.take()).build()?;
    let mut options = options(connection);
    options.permissions = permissions;
    let session = super::connect_session(&desk, connection, options.clone()).await?;
    Ok((desk, session, options))
}
async fn wait(seconds: u64) {
    tokio::select! { _ = tokio::time::sleep(Duration::from_secs(seconds)) => {}, _ = tokio::signal::ctrl_c() => {} }
}
pub async fn audio(config: crate::ClientConfig, mut args: Audio) -> Result<()> {
    let (_, mut session, _) = open(config, &mut args.connection, vec![Permission::Audio]).await?;
    session.set_audio_volume(args.volume)?;
    session.set_audio_enabled(true).await?;
    println!("Audio enabled, volume={}", args.volume);
    wait(args.duration).await;
    session.set_audio_enabled(false).await?;
    session.close().await?;
    Ok(())
}
pub async fn privacy(config: crate::ClientConfig, mut args: Privacy) -> Result<()> {
    let (_, mut session, _) = open(config, &mut args.connection, vec![Permission::Privacy]).await?;
    session.set_privacy(true, args.block_input).await?;
    println!("Privacy mode enabled until this session closes");
    wait(args.duration).await;
    session.set_privacy(false, false).await?;
    session.close().await?;
    Ok(())
}
pub async fn annotate(config: crate::ClientConfig, mut args: Annotate) -> Result<()> {
    use kd_sdk::{AnnotationPoint, AnnotationStyle, AnnotationTool};

    let (_, mut session, _) = open(
        config,
        &mut args.connection,
        vec![Permission::View, Permission::Annotation],
    )
    .await?;
    let sender = session
        .annotation()
        .context("Host did not negotiate annotations")?;
    let mut status = sender.status();
    let ready = tokio::time::timeout(
        Duration::from_secs(5),
        status.wait_for(|state| state.revision != 0),
    )
    .await??;
    anyhow::ensure!(ready.available, "Annotation permission was not granted");
    drop(ready);
    let list = tokio::time::timeout(Duration::from_secs(5), session.displays()).await??;
    let display = if let Some(id) = args.display {
        list.displays.iter().find(|display| display.id == id)
    } else {
        list.displays
            .iter()
            .find(|display| display.primary)
            .or_else(|| list.displays.first())
    }
    .context("Requested display is unavailable")?;
    sender
        .start(
            display.id,
            AnnotationStyle {
                tool: AnnotationTool::Pen,
                rgba: 0xff3155ff,
                width_px: 12.0,
                fade_after_ms: args.fade_after_ms,
            },
            AnnotationPoint { x: 0.1, y: 0.1 },
        )
        .await?;
    sender
        .points(
            (1..=32)
                .map(|step| {
                    let fraction = 0.1 + 0.8 * step as f32 / 32.0;
                    AnnotationPoint {
                        x: fraction,
                        y: fraction,
                    }
                })
                .collect(),
        )
        .await?;
    sender.end().await?;
    println!("Annotation sent display_id={}", display.id);
    wait(args.duration).await;
    session.close().await?;
    Ok(())
}

pub async fn power(
    config: crate::ClientConfig,
    mut connection: Connection,
    action: PowerAction,
) -> Result<()> {
    let (_, mut session, _) = open(config, &mut connection, vec![Permission::Restart]).await?;
    session.power(action).await?;
    println!("System operation accepted");
    let _ = session.close().await;
    Ok(())
}
pub async fn restart(config: crate::ClientConfig, mut args: Restart) -> Result<()> {
    let (desk, mut session, options) = open(
        config,
        &mut args.connection,
        vec![Permission::Restart, Permission::Chat],
    )
    .await?;
    if args.no_reconnect {
        session.power(PowerAction::Restart).await?;
        println!("Restart accepted");
    } else {
        println!("等待对方重启 / Waiting for the device to restart");
        let target = reconnect_target(&args.connection);
        let mut next = desk
            .restart_and_reconnect_to(
                &mut session,
                &target,
                options,
                Duration::from_secs(args.timeout),
            )
            .await?;
        println!("Reconnected session={}", next.session_id());
        next.close().await?;
    }
    Ok(())
}

fn reconnect_target(connection: &Connection) -> kd_sdk::ReconnectTarget {
    if let Some(address) = connection.direct {
        kd_sdk::ReconnectTarget::Direct(address)
    } else if connection.lan {
        kd_sdk::ReconnectTarget::Lan(connection.id.clone())
    } else {
        kd_sdk::ReconnectTarget::DeviceId(connection.id.clone())
    }
}

pub async fn elevate(config: crate::ClientConfig, mut args: Elevate) -> Result<()> {
    use kd_sdk::ElevationProgress;
    let (desk, mut session, options) = open(
        config,
        &mut args.connection,
        vec![Permission::View, Permission::Input],
    )
    .await?;
    let mut outcome = ElevationProgress::Unavailable;
    let next = desk
        .elevate_and_reconnect_to(
            &mut session,
            &reconnect_target(&args.connection),
            options,
            Duration::from_secs(args.timeout),
            |progress| {
                if let ElevationProgress::Failed { reason } = &progress {
                    println!("elevation={} reason={reason}", progress.phase());
                } else {
                    println!("elevation={}", progress.phase());
                }
                outcome = progress;
            },
        )
        .await;
    let next = match next {
        Ok(next) => next,
        Err(error) => {
            let _ = session.close().await;
            return Err(error.into());
        }
    };
    if let Some(mut next) = next {
        println!("Reconnected session={}", next.session_id());
        wait(args.duration).await;
        next.close().await?;
    } else {
        session.close().await?;
        match outcome {
            ElevationProgress::Administrator => {}
            ElevationProgress::Failed { reason } => anyhow::bail!("Elevating failed: {reason}"),
            status => anyhow::bail!("Elevation {}", status.phase()),
        }
    }
    Ok(())
}
pub async fn record(config: crate::ClientConfig, mut args: Record) -> Result<()> {
    let desk = builder(config, args.connection.server.take()).build()?;
    let mut options = options(&mut args.connection);
    options.permissions = vec![Permission::View];
    if args.audio {
        options.permissions.push(Permission::Audio);
    }
    options.recording = Some(args.output);
    let mut session = super::connect_session(&desk, &args.connection, options).await?;
    if args.audio {
        session.enable_recording_audio().await?;
    }
    wait(args.duration).await;
    let closed = session.close().await;
    let paths = session.recorded_paths();
    for path in &paths {
        println!("Saved recording {}", path.display());
    }
    closed?;
    anyhow::ensure!(!paths.is_empty(), "no video was recorded");
    Ok(())
}

pub(crate) async fn close_recorded(session: &mut kd_sdk::RemoteSession) -> Result<()> {
    let recording = session.is_recording();
    let closed = session.close().await;
    let paths = session.recorded_paths();
    for path in &paths {
        eprintln!("Saved recording {}", path.display());
    }
    closed?;
    anyhow::ensure!(!recording || !paths.is_empty(), "no video was recorded");
    Ok(())
}
pub async fn guest(config: crate::ClientConfig, args: Guest) -> Result<()> {
    let desk = builder(config, Some(args.server)).build()?;
    let link = desk
        .create_guest_link(&args.id, &args.token, args.scopes, args.ttl)
        .await?;
    println!("{}", serde_json::to_string(&link)?);
    Ok(())
}
