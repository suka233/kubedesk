use std::{
    fs::OpenOptions,
    io,
    net::SocketAddr,
    path::PathBuf,
    rc::Rc,
    time::{Duration, Instant},
};

use anyhow::{Context, Result, bail, ensure};
use base64::{Engine, prelude::BASE64_STANDARD};
use clap::{Args, Parser, Subcommand, ValueEnum};
use kd_sdk::{
    Approval, ConnectDelegate, ConnectOptions, ConnectionPath, GuestLinkTarget, HostEvent,
    HostOptions, KubeDesk, PeerInfo,
};
use tracing_subscriber::EnvFilter;

mod agent;
mod assistance;
mod camera;
mod channels;
mod collaboration;
mod control_switch;
mod display_check;
mod isolated;
mod measure;
mod record_input;
mod recording_pattern;
mod validation;
mod view;
#[cfg(windows)]
mod virtual_display;
mod voice;
mod windows_sessions;
mod workspace;

#[derive(Parser)]
#[command(
    name = "kubedesk",
    version,
    about = "Encrypted desktop connections",
    disable_help_subcommand = true
)]
struct Cli {
    #[arg(long, global = true, env = "KD_DATA_DIR")]
    data_dir: Option<PathBuf>,
    /// Route server traffic through a socks5:// or http:// proxy URL.
    #[arg(long, global = true, value_name = "URL")]
    proxy: Option<String>,
    #[arg(long, global = true)]
    log_file: Option<PathBuf>,
    #[arg(long)]
    print_build_config: bool,
    #[command(subcommand)]
    command: Option<Command>,
}

#[derive(Subcommand)]
enum Command {
    /// List devices visible to an agent token.
    Devices(agent::Access),
    /// Run an exact command argument vector on a remote device.
    Exec(agent::Exec),
    /// Save a full remote screenshot with coordinate metadata.
    Screenshot(agent::Screenshot),
    /// List remote application windows.
    Windows(agent::Target),
    /// Read a bounded remote accessibility tree.
    UiTree(agent::Tree),
    /// Invoke exactly one control by accessible name and optional role.
    UiClick(agent::Click),
    /// Type committed text while respecting human handoff.
    Type(agent::TypeText),
    /// Serve MCP JSON-RPC on standard input and output.
    Mcp(agent::Access),
    /// Display local identity, data directory and server pin without connecting.
    Info {
        #[arg(long)]
        server: Option<String>,
    },
    /// Host a desktop, or a synthetic display for headless use.
    Serve(Serve),
    /// Measure video pipeline timings for one display.
    Measure(measure::Args),
    /// Exercise a role switch between two local pattern desktops.
    SwitchTest(control_switch::SwitchTest),
    /// Connect to a device ID, optionally opening a display window.
    Connect(Box<Connect>),
    /// List Windows console and RDP sessions after authentication.
    WindowsSessions(Box<windows_sessions::List>),
    /// Inspect or verify the local Windows virtual display driver.
    #[cfg(windows)]
    #[command(subcommand)]
    VirtualDisplay(virtual_display::Command),
    /// Browse and transfer files over an authenticated session.
    Files(channels::Files),
    /// Open an interactive remote terminal (Ctrl-] disconnects locally).
    Term(channels::Term),
    /// Forward a loopback TCP port over the encrypted session.
    Forward(channels::Forward),
    /// Exchange lines of chat text.
    Chat(channels::Chat),
    /// Keep a session open and synchronize both system clipboards.
    Clip(channels::Clip),
    /// Play authorized remote system audio.
    Audio(assistance::Audio),
    /// Place or answer a voice test call using files and synthetic audio.
    #[command(subcommand)]
    Voice(voice::Command),
    /// List or snapshot cameras on an authenticated host.
    #[command(subcommand)]
    Camera(camera::Command),
    /// Keep a Windows capture-excluded privacy overlay active for this session.
    Privacy(assistance::Privacy),
    /// Draw a diagnostic diagonal on the remote display.
    Annotate(assistance::Annotate),
    /// Lock the remote interactive session.
    Lock {
        #[command(flatten)]
        connection: Connection,
    },
    /// Log out the remote interactive user.
    Logout {
        #[command(flatten)]
        connection: Connection,
    },
    /// Reboot and automatically reconnect using the pinned identity.
    Restart(assistance::Restart),
    /// Request administrator mode on a Windows portable host.
    Elevate(assistance::Elevate),
    /// Save a playable WebM or MP4 recording.
    Record(assistance::Record),
    /// List unverified LAN devices.
    Discover {
        #[arg(long, default_value_t = 3)]
        seconds: u64,
    },
    /// Send a local WOL magic packet to recorded hardware addresses.
    Wake {
        id: String,
        #[arg(long)]
        mac: Option<String>,
        #[arg(long, default_value = "255.255.255.255:9")]
        destination: SocketAddr,
    },
    /// Issue a scoped one-use guest link with an owner/admin API token.
    Guest(assistance::Guest),
    /// Open a one-use guest link and connect with host confirmation.
    Join {
        link: String,
        #[arg(long)]
        password: Option<String>,
        #[arg(long, default_value_t = 10)]
        duration: u64,
    },
    /// Verify 100 encrypted Chat round trips.
    Echo {
        #[command(flatten)]
        connection: Connection,
    },
}

#[derive(Args)]
struct Serve {
    /// Host in a supervised private Xvfb display on Linux.
    #[arg(long)]
    isolated: bool,
    #[arg(long)]
    allow_agent: bool,
    #[arg(
        long,
        default_value = "exec,terminal,upload,mkdir,port_forward_open,ui_action"
    )]
    agent_confirm: String,
    #[arg(long)]
    agent_retain_output: bool,
    #[arg(long)]
    server: Option<String>,
    #[arg(long)]
    id: Option<String>,
    #[arg(long, conflicts_with = "one_time")]
    password: Option<String>,
    #[arg(long, hide = true, conflicts_with_all = ["password", "one_time"], value_parser = password_file)]
    password_file: Option<String>,
    #[arg(long)]
    one_time: bool,
    #[arg(long, value_enum, default_value = "prompt")]
    approve: Approve,
    #[arg(long)]
    listen: Option<SocketAddr>,
    #[arg(long)]
    pattern: bool,
    /// Upload synthetic frames to D3D11 for native hardware encoding.
    #[cfg(windows)]
    #[arg(long, requires = "pattern")]
    pattern_gpu: bool,
    /// Set the synthetic display size in pixels (WIDTHxHEIGHT).
    #[arg(long, requires = "pattern", conflicts_with_all = ["pattern_two_displays", "record_input", "pattern_burst", "pattern_resize_after"])]
    pattern_size: Option<measure::Resolution>,
    /// Generate the synthetic display in IOSurface-backed NV12 buffers on macOS.
    #[cfg(target_os = "macos")]
    #[arg(long, requires = "pattern", conflicts_with_all = ["pattern_two_displays", "record_input", "pattern_burst", "pattern_resize_after"])]
    pattern_native: bool,
    /// Add a second synthetic display.
    #[arg(long, requires = "pattern", conflicts_with = "record_input")]
    pattern_two_displays: bool,
    #[arg(long, hide = true, requires = "pattern")]
    record_input: Option<PathBuf>,
    #[arg(long, hide = true, requires = "pattern", value_enum)]
    pattern_codec: Option<recording_pattern::VideoCodec>,
    #[arg(long, hide = true, requires = "pattern", value_parser = clap::value_parser!(u64).range(1..))]
    pattern_resize_after: Option<u64>,
    #[arg(long, hide = true, requires = "pattern", conflicts_with_all = ["pattern_two_displays", "record_input", "pattern_resize_after"])]
    pattern_burst: bool,
    #[arg(long, hide = true, requires = "pattern")]
    pattern_audio: bool,
    /// Send mono signed 16-bit PCM at 48 kHz during diagnostic voice calls.
    #[arg(long, requires = "voice_output", conflicts_with = "voice_tone")]
    voice_input: Option<PathBuf>,
    /// Send a synthetic voice test tone, in Hz.
    #[arg(long, requires = "voice_output")]
    voice_tone: Option<f64>,
    /// Write voice playback to a new WAV file, using no microphone or speakers.
    #[arg(long)]
    voice_output: Option<PathBuf>,
    /// Supply two synthetic cameras for local diagnostics.
    #[arg(long)]
    synthetic_camera: bool,
    #[arg(long)]
    file_root: Option<PathBuf>,
    #[arg(
        long,
        default_value = "view,input,clipboard,file,terminal,tunnel,chat,audio,voice,camera,restart,privacy,annotation"
    )]
    permissions: String,
    #[arg(long)]
    tunnel_anywhere: bool,
    #[arg(long)]
    no_chat_echo: bool,
    #[arg(long)]
    discover: bool,
    #[arg(long)]
    recording_required: bool,
    /// Enable the experimental virtual-display workspace for this Mac.
    #[cfg(target_os = "macos")]
    #[arg(long)]
    workspace_virtual_display: bool,
    /// Opt in to controller-created virtual displays in this host's settings.
    #[cfg(target_os = "macos")]
    #[arg(long, conflicts_with = "pattern")]
    allow_remote_virtual_displays: bool,
}

#[derive(Clone, Copy, ValueEnum)]
enum Approve {
    Auto,
    Deny,
    Prompt,
}
#[derive(Clone, Copy, ValueEnum)]
enum Path {
    Auto,
    Direct,
    Relay,
}

#[derive(Args)]
struct Connection {
    #[arg(long, env = "KD_AGENT_TOKEN", hide_env_values = true)]
    agent_token: Option<String>,
    id: String,
    #[arg(long)]
    direct: Option<SocketAddr>,
    #[arg(long, conflicts_with = "direct")]
    lan: bool,
    #[arg(long)]
    code: Option<String>,
    #[arg(long, env = "KD_SERVER")]
    server: Option<String>,
    #[arg(long)]
    password: Option<String>,
    #[arg(long, hide = true, conflicts_with = "password", value_parser = password_file)]
    password_file: Option<String>,
    #[arg(long, value_enum, default_value = "auto")]
    path: Path,
    #[arg(long)]
    accept_new_key: bool,
    /// Select a Windows console, session number, or username.
    #[arg(
        long,
        value_name = "CONSOLE|SESSION_ID|USERNAME",
        conflicts_with = "agent_token"
    )]
    windows_session: Option<kd_sdk::WindowsSessionSelector>,
}

#[derive(Args)]
struct Connect {
    #[command(flatten)]
    connection: Connection,
    #[command(flatten)]
    headless: HeadlessOptions,
    #[arg(long)]
    view: bool,
    #[arg(long, hide = true, requires = "snapshot")]
    test_direct: bool,
    #[arg(long)]
    view_only: bool,
    /// Execute collaboration commands from a JSON-lines file or standard input (-).
    #[arg(long, conflicts_with_all = ["view", "snapshot", "record"])]
    collab_script: Option<PathBuf>,
    /// Connect without negotiating the presence channel.
    #[arg(long, requires = "collab_script")]
    legacy_presence: bool,
    /// Local device label to advertise to collaborative peers.
    #[arg(long, requires = "collab_script")]
    device_name: Option<String>,
    /// Use a synthetic microphone tone for the collaboration script.
    #[arg(long, requires = "voice_output")]
    voice_tone: Option<f64>,
    /// Write collaboration voice playback to a WAV file.
    #[arg(long, requires = "collab_script")]
    voice_output: Option<PathBuf>,
    /// Save a WebM or MP4 recording. The negotiated codec selects the extension.
    #[arg(long)]
    record: Option<PathBuf>,
    /// Include authorized remote audio in the recording.
    #[arg(long, requires = "record")]
    audio: bool,
}

#[derive(Args, Default)]
struct HeadlessOptions {
    #[command(flatten)]
    workspace: workspace::Options,
    #[arg(long, value_parser = clap::value_parser!(u64).range(1..=86400))]
    duration: Option<u64>,
    #[arg(long)]
    json: bool,
    #[command(flatten)]
    display_check: display_check::DisplayOptions,
    #[arg(long, hide = true, conflicts_with = "view")]
    snapshot: Option<PathBuf>,
    #[arg(long, hide = true, num_args = 2, requires = "snapshot", value_names = ["X", "Y"])]
    test_tap: Vec<i32>,
    #[arg(long, hide = true, num_args = 4, requires = "snapshot", value_names = ["X1", "Y1", "X2", "Y2"])]
    test_swipe: Vec<i32>,
    #[arg(long, hide = true, requires = "snapshot")]
    test_text: Option<String>,
    #[arg(long, hide = true, requires = "snapshot")]
    test_clipboard: bool,
}

struct IdentityUi {
    accept_new_key: bool,
}
impl ConnectDelegate for IdentityUi {
    fn show_sas(&self, peer: &PeerInfo) {
        eprintln!(
            "SAS={} peer={} fingerprint={}{}",
            peer.sas,
            peer.id,
            peer.fingerprint,
            if peer.first_use {
                " FIRST CONNECTION: compare SAS on both devices"
            } else {
                ""
            }
        );
    }
    fn waiting_restart(&self) {
        eprintln!("等待对方重启 / Waiting for the device to restart");
    }
    fn confirm_peer_key_changed(&self, cached: &str, peer: &PeerInfo) -> bool {
        eprintln!(
            "\n*** PEER KEY CHANGED *** cached={cached} presented={}\n{}",
            peer.fingerprint,
            if self.accept_new_key {
                "Explicit --accept-new-key supplied; replacing this peer's cached key."
            } else {
                "Connection refused. Verify the device identity; --accept-new-key is required to replace the cached key."
            }
        );
        self.accept_new_key
    }
}

fn password_file(path: &str) -> Result<String> {
    let value = std::fs::read_to_string(path).context("read password file")?;
    let password = value.trim_end_matches(['\r', '\n']);
    ensure!(!password.is_empty(), "password file is empty");
    Ok(password.to_owned())
}

fn options(connection: &mut Connection) -> ConnectOptions {
    ConnectOptions {
        command_line: true,
        password: connection
            .password
            .take()
            .or(connection.password_file.take()),
        path: match connection.path {
            Path::Auto => ConnectionPath::Auto,
            Path::Direct => ConnectionPath::DirectOnly,
            Path::Relay => ConnectionPath::RelayOnly,
        },
        accept_new_key: false,
        connect_code: connection.code.take().unwrap_or_default(),
        windows_session: connection.windows_session.clone(),
        delegate: Some(Rc::new(IdentityUi {
            accept_new_key: connection.accept_new_key,
        })),
        ..Default::default()
    }
}

struct ClientConfig {
    data_dir: Option<PathBuf>,
    proxy: Option<kd_sdk::ProxyConfig>,
}

fn builder(config: ClientConfig, server: Option<String>) -> kd_sdk::Builder {
    let mut builder = KubeDesk::builder().on_server_trust(|notice| {
        eprintln!("FIRST SERVER CONNECTION: {}\nServer fingerprint: {}\nVerify this fingerprint through a trusted channel. Intercepted discovery can substitute a server key; the accepted key will be pinned locally.", notice.address, notice.fingerprint);
        if notice.self_signed_tls {
            eprintln!("The server uses a self-signed TLS certificate backed by its identity fingerprint.");
        }
    });
    if let Some(directory) = config.data_dir {
        builder = builder.data_dir(directory);
    }
    if let Some(server) = server {
        builder = builder.server(server);
    }
    if let Some(proxy) = config.proxy {
        builder = builder.proxy(proxy);
    }
    builder
}

fn run_cli<F: std::future::Future>(future: F) -> kd_sdk::Result<F::Output> {
    kd_sdk::run(async {
        let result = future.await;
        kd_sdk::unstable_internal::internal::kd_rendezvous::shutdown_control_connections(
            &tokio::runtime::Handle::current(),
        );
        result
    })
}

fn main() -> Result<()> {
    let mut arguments = std::env::args_os().collect::<Vec<_>>();
    if arguments.first().is_some_and(|a| {
        std::path::Path::new(a)
            .file_stem()
            .is_some_and(|s| s == "kubedesk-mcp")
    }) {
        arguments.insert(1, "mcp".into());
    }
    let cli = Cli::parse_from(arguments);
    let filter = EnvFilter::try_from_default_env()
        .unwrap_or_else(|_| EnvFilter::new("info,rustls_platform_verifier=off"));
    if let Some(path) = &cli.log_file {
        let file = OpenOptions::new()
            .create(true)
            .append(true)
            .open(path)
            .context("open log file")?;
        tracing_subscriber::fmt()
            .with_env_filter(filter)
            .with_ansi(false)
            .with_writer(std::sync::Mutex::new(file))
            .init();
    } else {
        tracing_subscriber::fmt()
            .with_env_filter(filter)
            .with_writer(io::stderr)
            .init();
    }
    if cli.print_build_config {
        println!("{}", serde_json::to_string_pretty(kd_sdk::build_config())?);
        return Ok(());
    }
    let config = ClientConfig {
        data_dir: cli.data_dir,
        proxy: cli
            .proxy
            .as_deref()
            .map(str::parse)
            .transpose()
            .context("invalid --proxy")?,
    };
    let command = cli
        .command
        .context("choose info, serve, connect or echo (see --help)")?;
    if matches!(&command,Command::Serve(serve) if serve.isolated) {
        return run_cli(isolated::run())?;
    }
    if matches!(&command,Command::Connect(args) if args.connection.agent_token.is_some())
        || matches!(&command,Command::Echo {connection} if connection.agent_token.is_some())
    {
        bail!(
            "agent tokens use exec, screenshot, windows, ui-tree, ui-click, type, files, term, forward or mcp"
        );
    }
    if let Command::Connect(connect) = command {
        if connect.view {
            return view::run(config, connect);
        }
        return run_cli(connect_headless(config, *connect))?;
    }
    if let Command::Measure(args) = command {
        if args.view {
            return view::run_measurement(config, args);
        }
        return run_cli(measure::run(config, args, None))?;
    }
    if let Command::Term(term) = command {
        let code = run_cli(channels::term(config, term))??;
        // The session and local executor have finished before returning the shell's status.
        if code != 0 {
            std::process::exit(code);
        }
        return Ok(());
    }
    #[cfg(target_os = "macos")]
    let command = match command {
        Command::Serve(serve) if !serve.pattern => {
            return kd_sdk::unstable_internal::internal::kd_capture::run_macos_accessory(
                move || run_cli(serve_host(config, serve))?,
            )?;
        }
        command => command,
    };
    run_cli(async move {
        match command {
            Command::Info { server } => {
                let desk = builder(config, server).build()?;
                println!(
                    "Device ID: {}\nFingerprint: {}\nData directory: {}\nServer public key: {}",
                    desk.device_id().as_deref().unwrap_or("unregistered"),
                    desk.fingerprint(),
                    desk.data_dir().display(),
                    desk.server_public_key()?
                        .map(|key| BASE64_STANDARD.encode(key))
                        .as_deref()
                        .unwrap_or("not pinned")
                );
                Ok(())
            }
            Command::Join {
                link,
                password,
                duration,
            } => join_guest(config, &link, password, duration).await,
            Command::WindowsSessions(args) => windows_sessions::list(config, *args).await,
            #[cfg(windows)]
            Command::VirtualDisplay(command) => virtual_display::run(command).await,
            Command::Audio(args) => assistance::audio(config, args).await,
            Command::Voice(args) => voice::run(config, args).await,
            Command::Camera(args) => camera::run(config, args).await,
            Command::Privacy(args) => assistance::privacy(config, args).await,
            Command::Annotate(args) => assistance::annotate(config, args).await,
            Command::Lock { connection } => {
                assistance::power(config, connection, kd_sdk::PowerAction::Lock).await
            }
            Command::Logout { connection } => {
                assistance::power(config, connection, kd_sdk::PowerAction::Logout).await
            }
            Command::Restart(args) => assistance::restart(config, args).await,
            Command::Elevate(args) => assistance::elevate(config, args).await,
            Command::Record(args) => assistance::record(config, args).await,
            Command::Guest(args) => assistance::guest(config, args).await,
            Command::Discover { seconds } => {
                let desk = builder(config, None).build()?;
                println!(
                    "{}",
                    serde_json::to_string_pretty(
                        &desk
                            .discover_lan(Duration::from_secs(seconds.min(60)))
                            .await?
                    )?
                );
                Ok(())
            }
            Command::Wake {
                id,
                mac,
                destination,
            } => {
                let desk = builder(config, None).build()?;
                if let Some(mac) = mac {
                    desk.remember_macs(&id, vec![kd_sdk::parse_mac(&mac)?])?;
                }
                desk.wake(&id, destination).await?;
                println!("Magic packet sent");
                Ok(())
            }
            Command::Serve(serve) => serve_host(config, serve).await,
            Command::SwitchTest(test) => control_switch::run(config.data_dir, test).await,
            Command::Devices(access) => agent::devices(config, access).await,
            Command::Exec(args) => agent::exec(config, args).await,
            Command::Screenshot(args) => agent::screenshot(config, args).await,
            Command::Windows(args) => agent::windows(config, args).await,
            Command::UiTree(args) => agent::tree(config, args).await,
            Command::UiClick(args) => agent::click(config, args).await,
            Command::Type(args) => agent::type_text(config, args).await,
            Command::Mcp(access) => agent::mcp(config, access).await,
            Command::Echo { connection } => echo(config, connection).await,
            Command::Files(files) => channels::files(config, files).await,
            Command::Forward(forward) => channels::forward(config, forward).await,
            Command::Chat(chat) => channels::chat(config, chat).await,
            Command::Clip(clip) => channels::clip(config, clip).await,
            Command::Connect(_) | Command::Measure(_) | Command::Term(_) => {
                unreachable!("handled before local executor")
            }
        }
    })?
}

async fn serve_host(config: ClientConfig, serve: Serve) -> Result<()> {
    #[cfg(target_os = "macos")]
    if !serve.pattern {
        let permissions = kd_sdk::permissions::check();
        tracing::info!(
            pid = std::process::id(),
            accessibility = permissions.accessibility,
            screen_recording = permissions.screen_recording,
            "host permissions"
        );
    }
    let mut builder = builder(config, serve.server);
    if let Some(listen) = serve.listen {
        builder = builder.listen(listen);
    }
    let desk = builder.build()?;
    let mut options = HostOptions {
        agent: kd_sdk::AgentPolicy {
            enabled: serve.allow_agent,
            confirm: serve
                .agent_confirm
                .split(',')
                .filter(|m| !m.is_empty())
                .map(String::from)
                .collect(),
            retain_output: serve.agent_retain_output,
            ..Default::default()
        },
        id: serve.id,
        password: serve.password.or(serve.password_file),
        one_time: serve.one_time,
        pattern: serve.pattern,
        policy: kd_sdk::HostPolicy {
            permissions: channels::permissions(&serve.permissions)?,
            file_root: serve.file_root,
            tunnel_localhost_only: !serve.tunnel_anywhere,
            echo_chat: !serve.no_chat_echo,
            recording_required: serve.recording_required,
            idle_disconnect_minutes: 0,
        },
        approval: match serve.approve {
            Approve::Auto => Approval::Auto,
            Approve::Deny => Approval::Deny,
            Approve::Prompt => Approval::Prompt,
        },
        ..Default::default()
    };
    if serve.pattern_audio {
        options.assistance.audio = std::sync::Arc::new(recording_pattern::Tone);
    }
    if let Some(output) = serve.voice_output {
        options.assistance.voice =
            Some(voice::backend(serve.voice_input, serve.voice_tone, output)?);
    }
    if serve.synthetic_camera {
        options.assistance.camera = Some(std::sync::Arc::new(kd_sdk::SyntheticCamera));
    }
    #[cfg(windows)]
    let pattern_gpu = serve.pattern_gpu;
    #[cfg(not(windows))]
    let pattern_gpu = false;
    #[cfg(target_os = "macos")]
    let native_pattern = serve
        .pattern_native
        .then(|| recording_pattern::native(serve.pattern_size))
        .transpose()?;
    #[cfg(not(target_os = "macos"))]
    let native_pattern = None;
    let mut host = if pattern_gpu
        || native_pattern.is_some()
        || serve.pattern_two_displays
        || serve.record_input.is_some()
        || serve.pattern_codec.is_some()
        || serve.pattern_resize_after.is_some()
        || serve.pattern_burst
        || serve.pattern_size.is_some()
    {
        let resources = if native_pattern.is_some() {
            native_pattern
        } else if serve.pattern_two_displays {
            Some(recording_pattern::two_displays())
        } else if let Some(size) = serve.pattern_size {
            Some(recording_pattern::sized(size.width, size.height)?)
        } else {
            serve
                .record_input
                .as_deref()
                .map(record_input::resources)
                .transpose()?
        };
        let resources = recording_pattern::resources(
            resources,
            serve.pattern_codec,
            serve.pattern_resize_after,
            serve.pattern_burst,
            pattern_gpu,
        )?;
        desk.host_with_resources(options, resources).await?
    } else {
        desk.host(options).await?
    };
    #[cfg(target_os = "macos")]
    if serve.workspace_virtual_display || serve.allow_remote_virtual_displays {
        let mut settings = host.host_security();
        settings.workspace_virtual_display |= serve.workspace_virtual_display;
        settings.allow_remote_virtual_displays |= serve.allow_remote_virtual_displays;
        host.set_host_security(settings)?;
    }
    host.set_lan_discovery(serve.discover)?;
    // Listen for Ctrl+C before telling callers that the host is ready.
    #[cfg(unix)]
    let mut interrupt = tokio::signal::unix::signal(tokio::signal::unix::SignalKind::interrupt())?;
    #[cfg(windows)]
    let mut interrupt = tokio::signal::windows::ctrl_c()?;
    println!(
        "Hosting ID={} fingerprint={} listen={}",
        host.id().unwrap_or("offline"),
        desk.fingerprint(),
        if desk.proxy().is_some() {
            "relay-only".to_owned()
        } else {
            desk.local_addr()?.to_string()
        }
    );
    let (commands, mut received) = tokio::sync::mpsc::channel::<String>(16);
    std::thread::spawn(move || {
        use std::io::BufRead;
        for line in io::stdin().lock().lines() {
            let Ok(line) = line else {
                break;
            };
            if commands.blocking_send(line).is_err() {
                break;
            }
        }
    });
    let mut agent_events = host.agent_events();
    let mut group_chat = host.group_chat().messages();
    loop {
        tokio::select! {
            _ = interrupt.recv() => break,
            Some(command) = received.recv() => { if let Err(error) = host_command(&host, &command).await { eprintln!("{error:#}"); } }
            event = agent_events.recv() => match event {
                Ok(kd_sdk::AgentEvent::Started { session_id }) => eprintln!("AGENT IS OPERATING session={session_id}; Ctrl-C stops hosting"),
                Ok(kd_sdk::AgentEvent::Stopped { session_id }) => eprintln!("Agent stopped session={session_id}"),
                Ok(kd_sdk::AgentEvent::Paused { session_id }) => eprintln!("Agent paused for local human input session={session_id}"),
                Ok(kd_sdk::AgentEvent::Resumed { session_id }) => eprintln!("Agent resumed session={session_id}"),
                Ok(kd_sdk::AgentEvent::Confirmation { approval_id, session_id, method, params, .. }) => {
                    eprintln!("Agent confirmation session={session_id} method={method} arguments={params}");
                    if !io::IsTerminal::is_terminal(&io::stdin()) { host.confirm_agent_action(approval_id, false); continue; }
                    eprintln!("Approve with: agent-approve {approval_id} yes (or no)");
                }
                Ok(kd_sdk::AgentEvent::ConfirmationClosed { approval_id }) => eprintln!("Agent confirmation closed id={approval_id}"),
                Ok(kd_sdk::AgentEvent::Activity { session_id, method, status, .. }) => eprintln!("Agent activity session={session_id} method={method} status={status:?}"),
                Err(error) => { tracing::error!(%error, "agent status consumer lost events; stopping host"); break; }
            },
            message = group_chat.recv() => {
                if let Ok(message) = message {
                    collaboration::emit("host_group_chat",
                        kd_sdk::unstable_internal::collaboration::host_chat_message(&message));
                }
            },
            event = host.next_event() => match event {
                Ok(HostEvent::OneTimePassword(password)) => { println!("One-time password: {password}"); }
                Ok(HostEvent::ConnectionRequest(request)) => {
                    eprintln!("Connection from {} ({}) fingerprint={} SAS={}", request.peer.name, request.peer.id, request.peer.fingerprint, request.peer.sas);
                    if !io::IsTerminal::is_terminal(&io::stdin()) {
                        eprintln!("Approval refused: prompt requires an interactive terminal.");
                        host.approve(request.request_id, false);
                        continue;
                    }
                    eprintln!("Approve with: approve {} yes (or no)", request.request_id);
                }
                Ok(HostEvent::SessionStarted { session_id, peer, path, bytes_sent, bytes_received, .. }) => println!("Session started id={} peer={} {} SAS={}", session_id, peer.id, path_and_traffic(path, bytes_sent, bytes_received), peer.sas),
                Ok(HostEvent::SessionTraffic { session_id, path, bytes_sent, bytes_received }) => println!("Session traffic id={session_id} {}", path_and_traffic(path, bytes_sent, bytes_received)),
                Ok(HostEvent::SessionEnded { peer_id, reason, .. }) => println!("Session ended peer={peer_id} {reason}"),
                Ok(HostEvent::Activity { .. } | HostEvent::SecurityChanged(_) | HostEvent::Rejected(_) | HostEvent::WorkspaceAdjusted { .. } | HostEvent::ControlSwitch(_) | HostEvent::ConnectionRequestClosed { .. } | HostEvent::Chat { .. }) => {},
                Ok(HostEvent::Annotation { session_id, status }) => tracing::debug!(%session_id, ?status, "annotation state"),
                Ok(HostEvent::VirtualDisplay { session_id, display }) => println!("Virtual display session={session_id} {display:?}"),
                Ok(HostEvent::MatchWindow { session_id, display }) => println!("Window match session={session_id} {display:?}"),
                Ok(HostEvent::AppView { session_id, display }) => println!("App view session={session_id} {display:?}"),
                Ok(HostEvent::Voice { session_id, state }) => voice::print_state(&session_id, state),
                Ok(HostEvent::Camera { session_id, state }) => camera::print_state(&session_id, state),
                Ok(HostEvent::Error(error)) => tracing::warn!(%error, "host connection failed"),
                Ok(HostEvent::Offline) => tracing::warn!("server offline; reconnecting"),
                Ok(HostEvent::Online) => tracing::info!("server registration restored"),
                Err(kd_sdk::Error::EventsLagged(count)) => tracing::warn!(count, "host event consumer lagged"),
                Err(kd_sdk::Error::Closed) => break,
                Err(error) => return Err(error.into()),
            },
        }
    }
    host.stop().await?;
    Ok(())
}

async fn join_guest(
    config: ClientConfig,
    link: &str,
    password: Option<String>,
    duration: u64,
) -> Result<()> {
    let mut options = ConnectOptions {
        password,
        delegate: Some(Rc::new(IdentityUi {
            accept_new_key: false,
        })),
        ..Default::default()
    };
    let session = match GuestLinkTarget::parse(link)? {
        GuestLinkTarget::Legacy(target) => {
            let desk = builder(config, Some(target.server)).build()?;
            options.connect_code = target.connect_code;
            desk.connect(&target.device_id, options).await?
        }
        GuestLinkTarget::Short { server, .. } => {
            let desk = builder(config, Some(server)).build()?;
            desk.connect_guest(link, options).await?
        }
    };
    run_headless(
        session,
        HeadlessOptions {
            duration: Some(duration),
            ..Default::default()
        },
    )
    .await
}

async fn connect_headless(config: ClientConfig, mut connect: Connect) -> Result<()> {
    let mut builder = builder(config, connect.connection.server.take());
    if let Some(name) = connect.device_name {
        builder = builder.device_name(name);
    }
    let desk = builder.build()?;
    let mut options = options(&mut connect.connection);
    options.legacy_presence = connect.legacy_presence;
    options.view_only = connect.view_only;
    options.defer_display_selection = connect.headless.display_check.app_view.is_some();
    if let Some(output) = connect.voice_output {
        if !options.permissions.contains(&kd_sdk::Permission::Voice) {
            options.permissions.push(kd_sdk::Permission::Voice);
        }
        options.voice = Some(voice::backend(None, connect.voice_tone, output)?);
    }
    if connect.view_only && connect.collab_script.is_some() {
        options.permissions.retain(|permission| {
            !matches!(
                permission,
                kd_sdk::Permission::Input | kd_sdk::Permission::Annotation
            )
        });
    }
    options.recording = connect.record;
    let session = if connect.test_direct {
        let address = connect
            .connection
            .id
            .parse::<SocketAddr>()
            .context("test direct address must be numeric")?;
        desk.connect_direct(address, None, options).await?
    } else {
        connect_session(&desk, &connect.connection, options).await?
    };
    if connect.audio {
        session.enable_recording_audio().await?;
    }
    if let Some(script) = connect.collab_script {
        return collaboration::run(session, &script).await;
    }
    run_headless(session, connect.headless).await
}

async fn run_headless(mut session: kd_sdk::RemoteSession, connect: HeadlessOptions) -> Result<()> {
    print_start(&session, connect.json)?;
    if connect.display_check.enabled() {
        let result = display_check::run(
            &session,
            connect.display_check,
            Duration::from_secs(connect.duration.unwrap_or(10)),
        )
        .await;
        let closed = assistance::close_recorded(&mut session).await;
        return result.and(closed);
    }
    match workspace::prepare(&mut session, &connect.workspace).await {
        Ok(false) => {}
        Ok(true) => return assistance::close_recorded(&mut session).await,
        Err(error) => {
            let _ = session.close().await;
            return Err(error);
        }
    }
    if connect.test_clipboard {
        session.set_clipboard_enabled(true).await?;
        println!("Clipboard synchronization enabled");
    }
    let started = tokio::time::Instant::now();
    let deadline = started + Duration::from_secs(connect.duration.unwrap_or(10));
    let leave_at = connect
        .workspace
        .workspace_leave_after
        .map(|seconds| started + Duration::from_secs(seconds))
        .filter(|when| *when < deadline);
    let workspace = session.workspace();
    let leave = async move {
        let Some(when) = leave_at else {
            return std::future::pending().await;
        };
        tokio::time::sleep_until(when).await;
        workspace::leave(workspace).await
    };
    tokio::pin!(leave);
    let mut leave_result = None;
    let mut tick =
        tokio::time::interval_at(started + Duration::from_secs(1), Duration::from_secs(1));
    let mut delivered = 0_u64;
    let mut latest = None;
    let mut windows = session.windows_sessions();
    if let Some(windows) = &mut windows {
        windows_sessions::print_status(&windows.borrow_and_update(), connect.json);
    }
    loop {
        tokio::select! {
            _ = tokio::time::sleep_until(deadline) => break,
            _ = tokio::signal::ctrl_c() => break,
            result = &mut leave, if leave_result.is_none() => leave_result = Some(result),
            _ = tick.tick() => print_stats(&session, connect.json, false, delivered)?,
            state = windows_sessions::next(&mut windows) => windows_sessions::print_status(&state, connect.json),
            frame = session.next_frame() => {
                let frame = match frame {
                    Some(frame) => frame,
                    None if session.close_reason() == Some("windows_session_ended") => bail!("windows_session_ended"),
                    None => bail!("video stream ended before the requested duration"),
                };
                if delivered == 0 {
                    validation::input(&session, &frame, &connect.test_tap, &connect.test_swipe, connect.test_text.as_deref()).await?;
                }
                if connect.snapshot.is_some() { latest = Some(frame); }
                delivered += 1;
            }
        }
    }
    print_stats(&session, connect.json, true, delivered)?;
    if let Some(path) = connect.snapshot {
        let frame = latest.context("no decoded frame available for snapshot")?;
        validation::snapshot(&path, &frame)?;
    }
    if let Err(error) = workspace::finish(&session, &connect.workspace).await {
        let _ = session.close().await;
        return Err(error);
    }
    assistance::close_recorded(&mut session).await?;
    leave_result.unwrap_or(Ok(()))
}

fn path_and_traffic(path: kd_sdk::SessionPath, bytes_sent: u64, bytes_received: u64) -> String {
    let route = path.direct_route().map_or("-", kd_sdk::DirectRoute::as_str);
    format!(
        "path={} direct_route={route} bytes_sent={bytes_sent} bytes_received={bytes_received}",
        path.as_str()
    )
}

fn print_start(session: &kd_sdk::RemoteSession, json: bool) -> Result<()> {
    let stats = session.statistics();
    if json {
        // Keep stdout's sampled statistics stream consistent for existing consumers.
        let mut value = serde_json::to_value(&stats)?;
        value["type"] = "started".into();
        eprintln!("{value}");
    } else {
        println!(
            "Session started {} SAS={}",
            path_and_traffic(stats.path, stats.bytes_sent, stats.bytes_received),
            stats.sas
        );
    }
    Ok(())
}

fn print_stats(
    session: &kd_sdk::RemoteSession,
    json: bool,
    summary: bool,
    delivered: u64,
) -> Result<()> {
    let stats = session.statistics();
    if json {
        let mut value = serde_json::to_value(&stats)?;
        value["type"] = if summary { "summary" } else { "sample" }.into();
        value["received_frames"] = delivered.into();
        println!("{}", serde_json::to_string(&value)?);
    } else {
        println!(
            "{}{} RTT={:.2}ms frames={} received={} fps={:.2} bitrate={}bit/s SAS={}",
            if summary { "summary " } else { "" },
            path_and_traffic(stats.path, stats.bytes_sent, stats.bytes_received),
            stats.rtt_ms,
            stats.decoded_frames,
            delivered,
            stats.fps,
            stats.bitrate_bps,
            stats.sas
        );
    }
    Ok(())
}

async fn echo(config: ClientConfig, mut connection: Connection) -> Result<()> {
    let desk = builder(config, connection.server.take()).build()?;
    let mut options = options(&mut connection);
    options.permissions = vec![kd_sdk::Permission::Chat];
    let mut session = connect_session(&desk, &connection, options).await?;
    let mut elapsed = Vec::with_capacity(100);
    for index in 0..100 {
        let mut random = [0; 128];
        getrandom::getrandom(&mut random)
            .map_err(|error| anyhow::anyhow!("random source: {error}"))?;
        let message = format!("{index}:{}", BASE64_STANDARD.encode(random));
        let started = loop {
            let started = Instant::now();
            match session.send_chat(message.clone()).await {
                Ok(()) => break started,
                Err(kd_sdk::Error::RateLimited) => tokio::time::sleep(Duration::from_secs(1)).await,
                Err(error) => return Err(error.into()),
            }
        };
        let reply = tokio::time::timeout(Duration::from_secs(10), session.recv_chat()).await??;
        ensure!(reply == message, "echo payload mismatch at message {index}");
        elapsed.push(started.elapsed().as_secs_f64() * 1000.0);
    }
    elapsed.sort_by(f64::total_cmp);
    let stats = session.statistics();
    println!(
        "echo verified=100 {} min={:.3}ms mean={:.3}ms p50={:.3}ms p95={:.3}ms max={:.3}ms SAS={}",
        path_and_traffic(stats.path, stats.bytes_sent, stats.bytes_received),
        elapsed[0],
        elapsed.iter().sum::<f64>() / 100.0,
        elapsed[49],
        elapsed[94],
        elapsed[99],
        session.peer().sas
    );
    session.close().await?;
    Ok(())
}

async fn connect_session(
    desk: &KubeDesk,
    connection: &Connection,
    options: ConnectOptions,
) -> Result<kd_sdk::RemoteSession> {
    let mut session = open_remote(desk, connection, options).await?;
    if let Some(windows) = session.windows_sessions()
        && windows.borrow().status.phase() != kd_sdk::WindowsSessionPhase::Active
    {
        let _ = session.close().await;
        bail!(
            "Windows desktop selection required; use windows-sessions to list candidates and --windows-session to choose one"
        );
    }
    Ok(session)
}

async fn open_remote(
    desk: &KubeDesk,
    connection: &Connection,
    options: ConnectOptions,
) -> Result<kd_sdk::RemoteSession> {
    if let Some(address) = connection.direct {
        return Ok(desk.connect_direct(address, None, options).await?);
    }
    if connection.lan {
        let devices = desk.discover_lan(Duration::from_secs(3)).await?;
        let device = devices
            .iter()
            .find(|device| device.id == connection.id)
            .context("device was not found on the LAN")?;
        return Ok(desk.connect_lan(device, options).await?);
    }
    Ok(desk.connect(&connection.id, options).await?)
}
async fn host_command(host: &kd_sdk::HostHandle, command: &str) -> Result<()> {
    if let Some(text) = command.strip_prefix("group-chat ") {
        host.group_chat().send(0, text)?;
        return Ok(());
    }
    let mut parts = command.splitn(3, ' ');
    let operation = parts.next().unwrap_or_default();
    let id = parts.next().context("expected a session or request ID")?;
    let value = parts.next().unwrap_or_default();
    match operation {
        "approve" => {
            ensure!(
                host.approve(id.parse()?, matches!(value, "yes" | "y")),
                "approval expired"
            );
        }
        "agent-approve" => {
            ensure!(
                io::IsTerminal::is_terminal(&io::stdin()),
                "agent confirmation requires an interactive terminal"
            );
            ensure!(
                host.confirm_agent_action(id.parse()?, matches!(value, "yes" | "y")),
                "agent approval expired"
            );
        }
        "permissions" => host.set_session_permissions(id, channels::permissions(value)?)?,
        "chat" => host.send_chat(id, value).await?,
        "voice-call" | "voice-answer" | "voice-reject" | "voice-hang-up" | "voice-mute" => {
            voice::host_command(host, operation, id, value).await?
        }
        "voice-mute-participant" => {
            host.collaboration()
                .control(id.parse()?, kd_sdk::HostControl::MuteVoice(value.parse()?))
                .await?
        }
        "voice-join-local" => host.collaboration().join_local_voice(id.parse()?).await?,
        "voice-leave-local" => {
            host.collaboration()
                .control(id.parse()?, kd_sdk::HostControl::LeaveLocalVoice)
                .await?
        }
        "camera-allow" | "camera-deny" | "camera-stop" => {
            camera::host_command(host, operation, id, value).await?
        }
        _ => bail!(
            "use approve <request> yes|no, agent-approve <request> yes|no, permissions <session> <comma-separated grants>, chat <session> <text>, or group-chat <text>"
        ),
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn pattern_gpu_requires_windows_and_synthetic_capture() {
        assert!(Cli::try_parse_from(["kubedesk", "serve", "--pattern-gpu"]).is_err());
        let parsed = Cli::try_parse_from(["kubedesk", "serve", "--pattern", "--pattern-gpu"]);
        assert_eq!(parsed.is_ok(), cfg!(windows));
    }

    #[test]
    fn reads_the_same_password_file_for_host_and_direct_connection() {
        let file = tempfile::NamedTempFile::new().unwrap();
        std::fs::write(file.path(), "synthetic test password\n").unwrap();
        let path = file.path().to_str().unwrap();
        let cli = Cli::try_parse_from(["kubedesk", "serve", "--password-file", path]).unwrap();
        let Some(Command::Serve(serve)) = cli.command else {
            panic!("expected serve");
        };
        let cli = Cli::try_parse_from([
            "kubedesk",
            "connect",
            "test",
            "--direct",
            "127.0.0.1:9000",
            "--password-file",
            path,
        ])
        .unwrap();
        let Some(Command::Connect(mut connect)) = cli.command else {
            panic!("expected connect");
        };
        assert_eq!(
            serve.password_file.as_deref(),
            Some("synthetic test password")
        );
        assert_eq!(
            options(&mut connect.connection).password,
            serve.password_file
        );
        assert!(
            Cli::try_parse_from(["kubedesk", "serve", "--password-file", path, "--one-time"])
                .is_err()
        );
    }
}
