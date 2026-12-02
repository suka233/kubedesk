use super::Connection;
use anyhow::{Context, Result, bail};
use clap::{Args, Subcommand, ValueEnum};
use futures::StreamExt;
use kd_sdk::{ConflictPolicy, Permission, RemoteSession, TerminalEvent, TransferEvent};
use std::{
    io::{self, IsTerminal, Write},
    path::PathBuf,
    time::Duration,
};
use tokio::io::{AsyncBufReadExt, AsyncReadExt, BufReader};

#[derive(Args)]
pub struct Files {
    #[command(subcommand)]
    command: FileCommand,
}
#[derive(Subcommand)]
enum FileCommand {
    /// List a remote directory (empty path lists its roots).
    Ls {
        #[command(flatten)]
        connection: Connection,
        #[arg(default_value = "")]
        directory: String,
    },
    /// Download a remote file or directory into an existing local directory.
    Get {
        #[command(flatten)]
        connection: Connection,
        source: String,
        destination: PathBuf,
        #[arg(long, value_enum, default_value = "ask")]
        policy: Conflict,
    },
    /// Upload a local file or directory into an existing remote directory.
    Put {
        #[command(flatten)]
        connection: Connection,
        source: PathBuf,
        #[arg(default_value = "")]
        destination: String,
        #[arg(long, value_enum, default_value = "ask")]
        policy: Conflict,
    },
}
#[derive(Clone, Copy, ValueEnum)]
enum Conflict {
    Ask,
    Overwrite,
    Skip,
    Rename,
}
impl From<Conflict> for ConflictPolicy {
    fn from(policy: Conflict) -> Self {
        match policy {
            Conflict::Ask => Self::Ask,
            Conflict::Overwrite => Self::Overwrite,
            Conflict::Skip => Self::Skip,
            Conflict::Rename => Self::Rename,
        }
    }
}
#[derive(Args)]
pub struct Term {
    #[command(flatten)]
    connection: Connection,
    #[arg(long, default_value = "")]
    shell: String,
    /// Run one command and exit; otherwise use interactive or piped input.
    #[arg(long)]
    command: Option<String>,
}
#[derive(Args)]
pub struct Forward {
    #[command(flatten)]
    connection: Connection,
    #[arg(short = 'L', required = true)]
    mapping: String,
    #[arg(long)]
    duration: Option<u64>,
}
#[derive(Args)]
pub struct Chat {
    #[command(flatten)]
    connection: Connection,
    /// Send one line and wait for a reply.
    #[arg(long)]
    message: Option<String>,
}
#[derive(Args)]
pub struct Clip {
    #[command(flatten)]
    connection: Connection,
    #[arg(long)]
    duration: Option<u64>,
}
pub fn permissions(input: &str) -> Result<Vec<Permission>> {
    let mut result = Vec::new();
    for item in input.split(',').filter(|item| !item.is_empty()) {
        let values: &[Permission] = match item {
            "view" => &[Permission::View],
            "input" => &[Permission::Input],
            "clipboard" => &[Permission::ClipboardRead, Permission::ClipboardWrite],
            "file" => &[Permission::FileRead, Permission::FileWrite],
            "terminal" => &[Permission::Terminal],
            "tunnel" => &[Permission::Tunnel],
            "chat" => &[Permission::Chat],
            "audio" => &[Permission::Audio],
            "voice" => &[Permission::Voice],
            "camera" => &[Permission::Camera],
            "restart" => &[Permission::Restart],
            "privacy" => &[Permission::Privacy],
            "annotation" => &[Permission::Annotation],
            "clipboard-read" => &[Permission::ClipboardRead],
            "clipboard-write" => &[Permission::ClipboardWrite],
            "file-read" => &[Permission::FileRead],
            "file-write" => &[Permission::FileWrite],
            _ => bail!("unknown permission {item}"),
        };
        for value in values {
            if !result.contains(value) {
                result.push(*value);
            }
        }
    }
    Ok(result)
}
async fn connect(
    config: crate::ClientConfig,
    mut connection: Connection,
    permissions: Vec<Permission>,
) -> Result<RemoteSession> {
    let server = connection.server.clone();
    let desk = super::builder(config, connection.server.take()).build()?;
    if let Some(token) = connection.agent_token.take() {
        let server = server.context("agent connections require --server or KD_SERVER")?;
        return Ok(kd_sdk::AgentClient::new(desk, &server, token)?
            .connect(&connection.id, connection.password.take())
            .await?);
    }
    let mut options = super::options(&mut connection);
    options.permissions = permissions;
    super::connect_session(&desk, &connection, options).await
}
pub async fn files(config: crate::ClientConfig, files: Files) -> Result<()> {
    let (connection, local_root, operation) = match files.command {
        FileCommand::Ls {
            connection,
            directory,
        } => (
            connection,
            std::env::current_dir()?,
            FileOperation::List(directory),
        ),
        FileCommand::Get {
            connection,
            source,
            destination,
            policy,
        } => (
            connection,
            destination
                .canonicalize()
                .context("open local destination directory")?,
            FileOperation::Get(source, policy.into()),
        ),
        FileCommand::Put {
            connection,
            source,
            destination,
            policy,
        } => {
            let source = source.canonicalize().context("open local source")?;
            let parent = source
                .parent()
                .context("source requires a parent directory")?
                .to_path_buf();
            let name = source
                .file_name()
                .context("source requires a file name")?
                .to_str()
                .context("source name must be UTF-8")?
                .to_owned();
            (
                connection,
                parent,
                FileOperation::Put(name, destination, policy.into()),
            )
        }
    };
    let mut session = connect(
        config,
        connection,
        vec![Permission::FileRead, Permission::FileWrite],
    )
    .await?;
    let outcome = async {
        let transfer = session.files(local_root).await?;
        let mut events = transfer.subscribe();
        let job = match operation {
            FileOperation::List(path) => {
                let entries = transfer.list_remote(&path).await?;
                for entry in &entries { println!("{}\t{}\t{}", if entry.kind == kd_sdk::FileKind::Directory as i32 { "dir" } else { "file" }, entry.size, entry.relative_path); }
                println!("{} entries", entries.len()); return Ok(());
            }
            FileOperation::Get(source, policy) => transfer.download(vec![source], String::new(), policy)?,
            FileOperation::Put(source, destination, policy) => transfer.upload(vec![source], destination, policy)?,
        };
        loop {
            tokio::select! {
                _ = tokio::signal::ctrl_c() => { transfer.cancel(job.id)?; bail!("transfer cancelled; partial files retained"); }
                event = events.recv() => match event? {
                    TransferEvent::Progress(progress) if progress.task_id == job.id => eprintln!("{} / {} bytes ({:.0} B/s)", progress.completed_bytes, progress.total_bytes, progress.bytes_per_second),
                    TransferEvent::Conflict { task_id, path, .. } if task_id == job.id => {
                        if !io::stdin().is_terminal() { bail!("conflict at {path}; use --policy overwrite, skip or rename"); }
                        eprint!("Conflict at {path}: [o]verwrite, [s]kip, [r]ename? "); io::stderr().flush()?;
                        let policy = tokio::task::spawn_blocking(|| { let mut line = String::new(); io::stdin().read_line(&mut line)?; Ok::<_, io::Error>(match line.trim() { "o" => ConflictPolicy::Overwrite, "s" => ConflictPolicy::Skip, _ => ConflictPolicy::Rename }) }).await??;
                        transfer.resolve_conflict(job.id, policy, false)?;
                    }
                    TransferEvent::Completed { task_id, files, skipped } if task_id == job.id => { println!("Transfer complete: files={files} skipped={skipped}"); return Ok(()); }
                    TransferEvent::Failed { task_id, message, .. } if task_id == job.id => bail!("transfer failed: {message}"),
                    TransferEvent::Disconnected => bail!("file channel disconnected; partial files retained"),
                    _ => {},
                }
            }
        }
    }.await;
    let closed = session.close().await;
    outcome?;
    closed?;
    Ok(())
}
enum FileOperation {
    List(String),
    Get(String, ConflictPolicy),
    Put(String, String, ConflictPolicy),
}

struct RawMode(bool);
impl Drop for RawMode {
    fn drop(&mut self) {
        if self.0 {
            let _ = crossterm::terminal::disable_raw_mode();
        }
    }
}
pub async fn term(config: crate::ClientConfig, term: Term) -> Result<i32> {
    let mut session = connect(config, term.connection, vec![Permission::Terminal]).await?;
    let outcome = async {
        let interactive = io::stdin().is_terminal() && term.command.is_none();
        let (columns, rows) = crossterm::terminal::size().unwrap_or((80, 24));
        let mut terminal = session.open_terminal(&term.shell, rows.into(), columns.into()).await?;
        if interactive { crossterm::terminal::enable_raw_mode()?; }
        let _raw = RawMode(interactive);
        let mut input = tokio::io::stdin(); let mut bytes = [0; 8192];
        let mut keys = interactive.then(crossterm::event::EventStream::new);
        let mut input_open = term.command.is_none();
        if let Some(command) = term.command { terminal.write(format!("{command}\rexit\r").as_bytes()).await?; }
        let code = loop {
            tokio::select! {
                output = terminal.read() => match output? {
                    TerminalEvent::Data(bytes) => { io::stdout().write_all(&bytes)?; io::stdout().flush()?; }
                    TerminalEvent::Exit(code) => { eprintln!("Terminal exited: {code}"); break code; }
                },
                event = async { keys.as_mut().expect("interactive input").next().await }, if interactive => {
                    match event.transpose()? {
                        Some(crossterm::event::Event::Resize(columns, rows)) => terminal.resize(rows.into(), columns.into()).await?,
                        Some(crossterm::event::Event::Paste(text)) => terminal.write(text.as_bytes()).await?,
                        Some(crossterm::event::Event::Key(key)) if key.kind != crossterm::event::KeyEventKind::Release => {
                            let bytes = key_bytes(key);
                            if bytes == [0x1d] { terminal.close().await?; break 0; }
                            terminal.write(&bytes).await?;
                        }
                        _ => {},
                    }
                }
                count = input.read(&mut bytes), if !interactive && input_open => {
                    let count = count?; if count == 0 { input_open = false; terminal.write(b"\x04").await?; } else { terminal.write(&bytes[..count]).await?; }
                }
                _ = tokio::signal::ctrl_c(), if !interactive => { terminal.close().await?; break 0; }
            }
        };
        Ok::<_, anyhow::Error>(code)
    }.await;
    let closed = session.close().await;
    let code = outcome?;
    closed?;
    Ok(code)
}
fn key_bytes(key: crossterm::event::KeyEvent) -> Vec<u8> {
    use crossterm::event::{KeyCode as K, KeyModifiers as M};
    let mut bytes = match key.code {
        K::Char(ch @ '4'..='7') if cfg!(unix) && key.modifiers.contains(M::CONTROL) => {
            vec![0x1c + ch as u8 - b'4']
        }
        K::Char(ch) if key.modifiers.contains(M::CONTROL) && ch.is_ascii() => {
            vec![(ch as u8) & 0x1f]
        }
        K::Char(ch) => ch.to_string().into_bytes(),
        K::Enter => b"\r".to_vec(),
        K::Backspace => vec![127],
        K::Tab => b"\t".to_vec(),
        K::BackTab => b"\x1b[Z".to_vec(),
        K::Esc => vec![27],
        K::Up => b"\x1b[A".to_vec(),
        K::Down => b"\x1b[B".to_vec(),
        K::Right => b"\x1b[C".to_vec(),
        K::Left => b"\x1b[D".to_vec(),
        K::Home => b"\x1b[H".to_vec(),
        K::End => b"\x1b[F".to_vec(),
        K::Delete => b"\x1b[3~".to_vec(),
        K::Insert => b"\x1b[2~".to_vec(),
        K::PageUp => b"\x1b[5~".to_vec(),
        K::PageDown => b"\x1b[6~".to_vec(),
        K::F(n @ 1..=4) => vec![27, b'O', b'P' + n - 1],
        K::F(n @ 5..=12) => {
            format!("\x1b[{}~", [15, 17, 18, 19, 20, 21, 23, 24][n as usize - 5]).into_bytes()
        }
        _ => Vec::new(),
    };
    if key.modifiers.contains(M::ALT) {
        bytes.insert(0, 27);
    }
    bytes
}
pub async fn forward(config: crate::ClientConfig, forward: Forward) -> Result<()> {
    let (local, destination) = forward
        .mapping
        .split_once(':')
        .context("use -L local_port:host:remote_port")?;
    let (host, remote) = destination
        .rsplit_once(':')
        .context("use -L local_port:host:remote_port")?;
    let host = host.trim_start_matches('[').trim_end_matches(']');
    let mut session = connect(config, forward.connection, vec![Permission::Tunnel]).await?;
    let outcome = async {
        let listener = session.open_port_forward(local.parse()?, host, remote.parse()?).await?;
        println!("Forwarding {} -> {host}:{remote}", listener.local_addr());
        let mut events = session.features().subscribe();
        let deadline = tokio::time::sleep(Duration::from_secs(forward.duration.unwrap_or(86400 * 365))); tokio::pin!(deadline);
        loop { tokio::select! {
            _ = &mut deadline => break, _ = tokio::signal::ctrl_c() => break,
            _ = session.wait_closed() => break,
            event = events.recv() => if let Ok(kd_sdk::FeatureEvent::Error(error)) = event { eprintln!("Forward: {error}"); },
        }}
        listener.close(); Ok::<_, anyhow::Error>(())
    }.await;
    let closed = session.close().await;
    outcome?;
    closed?;
    Ok(())
}
pub async fn chat(config: crate::ClientConfig, chat: Chat) -> Result<()> {
    let mut session = connect(config, chat.connection, vec![Permission::Chat]).await?;
    let outcome = async {
        if let Some(message) = chat.message {
            session.send_chat(message).await?;
            println!("{}", tokio::time::timeout(Duration::from_secs(30), session.recv_chat()).await??);
        } else {
            let mut lines = BufReader::new(tokio::io::stdin()).lines(); let mut input_open = true; let mut pending = 0usize;
            loop {
                if !input_open && pending == 0 { break; }
                tokio::select! {
                    line = lines.next_line(), if input_open => match line? { Some(line) => { session.send_chat(line).await?; pending += 1; }, None => input_open = false },
                    received = session.recv_chat() => { println!("{}", received?); pending = pending.saturating_sub(1); }
                    _ = tokio::signal::ctrl_c() => break,
                }
            }
        }
        Ok::<_, anyhow::Error>(())
    }.await;
    let closed = session.close().await;
    outcome?;
    closed?;
    Ok(())
}
pub async fn clip(config: crate::ClientConfig, clip: Clip) -> Result<()> {
    let mut session = connect(
        config,
        clip.connection,
        vec![Permission::ClipboardRead, Permission::ClipboardWrite],
    )
    .await?;
    let outcome = async {
        let mut events = session.features().subscribe(); session.set_clipboard_enabled(true).await?;
        println!("Clipboard synchronization enabled");
        let deadline = tokio::time::sleep(Duration::from_secs(clip.duration.unwrap_or(86400 * 365))); tokio::pin!(deadline);
        loop { tokio::select! {
            _ = &mut deadline => break, _ = tokio::signal::ctrl_c() => break,
            _ = session.wait_closed() => break,
            event = events.recv() => match event? { kd_sdk::FeatureEvent::Clipboard { format, received, .. } => println!("Clipboard {format:?} {}", if received { "received" } else { "offered" }), kd_sdk::FeatureEvent::Error(error) => bail!("clipboard: {error}"), _ => {} },
        }}
        session.set_clipboard_enabled(false).await?; Ok::<_, anyhow::Error>(())
    }.await;
    let closed = session.close().await;
    outcome?;
    closed?;
    Ok(())
}
