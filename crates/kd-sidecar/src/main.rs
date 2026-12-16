use std::{
    io::{BufRead, Read},
    path::PathBuf,
};

use anyhow::{Context, Result};
use clap::Parser;
use futures::StreamExt;
use serde_json::{Value, json};
use tokio::{
    io::{AsyncRead, AsyncWrite, AsyncWriteExt},
    sync::{mpsc, oneshot},
};
use tokio_util::codec::{FramedRead, LinesCodec};

const MAX_LINE: usize = 1024 * 1024;

#[derive(Parser)]
#[command(version, about = "Headless JSON-RPC device service")]
struct Args {
    /// Use one local socket connection instead of stdin/stdout.
    #[arg(long)]
    socket: Option<PathBuf>,
    /// Use synthetic capture and no-op input for local tests.
    #[arg(long)]
    pattern: bool,
}

fn main() -> Result<()> {
    let args = Args::parse();
    tracing_subscriber::fmt()
        .with_writer(std::io::stderr)
        .with_env_filter(tracing_subscriber::EnvFilter::from_default_env())
        .init();
    kd_sdk::run(async move {
        let result = match args.socket {
            Some(path) => socket(path, args.pattern).await,
            None => stdio(args.pattern).await,
        };
        kd_sdk::unstable_internal::internal::kd_rendezvous::shutdown_control_connections(
            &tokio::runtime::Handle::current(),
        );
        result
    })?
}

fn parse_error(message: &str) -> Value {
    json!({"jsonrpc":"2.0", "id":null, "error":{"code":-32700, "message":message}})
}

async fn writer<W: AsyncWrite + Unpin>(
    mut stream: W,
    mut output: mpsc::Receiver<Value>,
    mut finish: oneshot::Receiver<()>,
) -> Result<()> {
    loop {
        let value = tokio::select! {
            biased;
            _ = &mut finish => { output.close(); None }
            value = output.recv() => value,
        };
        match value {
            Some(value) => write_value(&mut stream, &value).await?,
            None => break,
        }
    }
    while let Some(value) = output.recv().await {
        write_value(&mut stream, &value).await?;
    }
    stream.flush().await?;
    Ok(())
}
async fn write_value<W: AsyncWrite + Unpin>(stream: &mut W, value: &Value) -> Result<()> {
    let mut bytes = serde_json::to_vec(value)?;
    bytes.push(b'\n');
    stream.write_all(&bytes).await?;
    stream.flush().await?;
    Ok(())
}

async fn run<W: AsyncWrite + Unpin + 'static>(
    requests: mpsc::Receiver<Value>,
    output: mpsc::Sender<Value>,
    receiver: mpsc::Receiver<Value>,
    stream: W,
    pattern: bool,
) -> Result<()> {
    let (finish, finished) = oneshot::channel();
    let writing = tokio::task::spawn_local(writer(stream, receiver, finished));
    kd_sdk::embedding::serve(requests, output, pattern).await;
    let _ = finish.send(());
    writing.await.context("output task failed")?
}

async fn stdio(pattern: bool) -> Result<()> {
    let (send, requests) = mpsc::channel(32);
    let (output, receiver) = mpsc::channel(128);
    let errors = output.clone();
    // A detached stdin reader lets the runtime exit after explicit shutdown
    // even when stdin remains open.
    std::thread::Builder::new()
        .name("rpc-stdin".into())
        .spawn(move || {
            let stdin = std::io::stdin();
            let mut input = stdin.lock();
            loop {
                let mut bytes = Vec::new();
                let length = match input
                    .by_ref()
                    .take((MAX_LINE + 2) as u64)
                    .read_until(b'\n', &mut bytes)
                {
                    Ok(0) | Err(_) => break,
                    Ok(length) => length,
                };
                if length > MAX_LINE + 1 || (length == MAX_LINE + 1 && !bytes.ends_with(b"\n")) {
                    if !bytes.ends_with(b"\n") && input.skip_until(b'\n').is_err() {
                        break;
                    }
                    if errors
                        .blocking_send(parse_error("request exceeds 1 MiB"))
                        .is_err()
                    {
                        return;
                    }
                    continue;
                }
                match serde_json::from_slice(&bytes) {
                    Ok(value) => {
                        if send.blocking_send(value).is_err() {
                            return;
                        }
                    }
                    Err(_) => {
                        if errors.blocking_send(parse_error("invalid JSON")).is_err() {
                            return;
                        }
                    }
                }
            }
            let _ = send.blocking_send(json!({"jsonrpc":"2.0", "method":"shutdown"}));
        })?;
    run(requests, output, receiver, tokio::io::stdout(), pattern).await
}

async fn connection<R: AsyncRead + Unpin + 'static, W: AsyncWrite + Unpin + 'static>(
    read: R,
    write: W,
    pattern: bool,
) -> Result<()> {
    let (send, requests) = mpsc::channel(32);
    let (output, receiver) = mpsc::channel(128);
    let errors = output.clone();
    let reading = tokio::task::spawn_local(async move {
        let mut lines = FramedRead::new(read, LinesCodec::new_with_max_length(MAX_LINE));
        while let Some(line) = lines.next().await {
            let value = match line {
                Ok(line) => serde_json::from_str(&line).map_err(|_| "invalid JSON"),
                Err(_) => Err("request exceeds 1 MiB or transport read failed"),
            };
            match value {
                Ok(value) => {
                    if send.send(value).await.is_err() {
                        return;
                    }
                }
                Err(message) => {
                    if errors.send(parse_error(message)).await.is_err() {
                        return;
                    }
                }
            }
        }
        let _ = send
            .send(json!({"jsonrpc":"2.0", "method":"shutdown"}))
            .await;
    });
    let result = run(requests, output, receiver, write, pattern).await;
    reading.abort();
    let _ = reading.await;
    result
}

#[cfg(unix)]
async fn socket(path: PathBuf, pattern: bool) -> Result<()> {
    use std::os::unix::fs::PermissionsExt;
    let parent = path
        .parent()
        .filter(|path| !path.as_os_str().is_empty())
        .unwrap_or_else(|| std::path::Path::new("."));
    let metadata = std::fs::metadata(parent)?;
    anyhow::ensure!(
        metadata.is_dir() && metadata.permissions().mode() & 0o077 == 0,
        "socket parent must be a private directory (mode 0700)"
    );
    let socket = tokio::net::UnixSocket::new_stream().context("create local socket")?;
    socket.bind(&path).context("bind local socket")?;
    struct Cleanup(PathBuf);
    impl Drop for Cleanup {
        fn drop(&mut self) {
            let _ = std::fs::remove_file(&self.0);
        }
    }
    let _cleanup = Cleanup(path.clone());
    std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o600))
        .context("set local socket permissions")?;
    let listener = socket.listen(u32::MAX).context("listen on local socket")?;
    let (stream, _) = listener.accept().await?;
    let (read, write) = stream.into_split();
    connection(read, write, pattern).await
}

#[cfg(windows)]
async fn socket(path: PathBuf, pattern: bool) -> Result<()> {
    use tokio::net::windows::named_pipe::ServerOptions;
    use windows_sys::Win32::{
        Foundation::LocalFree,
        Security::{
            Authorization::{
                ConvertStringSecurityDescriptorToSecurityDescriptorW, SDDL_REVISION_1,
            },
            SECURITY_ATTRIBUTES,
        },
    };
    let name = path.to_str().context("pipe name must be UTF-8")?;
    let suffix = name
        .strip_prefix(r"\\.\pipe\")
        .context("pipe name must begin with the local pipe prefix")?;
    anyhow::ensure!(
        !suffix.is_empty() && !suffix.contains(['/', '\\']),
        "invalid pipe name"
    );
    let sddl: Vec<u16> = "D:P(A;;GA;;;SY)(A;;GA;;;OW)\0".encode_utf16().collect();
    let mut descriptor = std::ptr::null_mut();
    // SAFETY: SDDL is NUL-terminated. The descriptor and attributes remain valid
    // during synchronous pipe creation, and LocalFree releases the descriptor.
    let pipe = unsafe {
        if ConvertStringSecurityDescriptorToSecurityDescriptorW(
            sddl.as_ptr(),
            SDDL_REVISION_1,
            &mut descriptor,
            std::ptr::null_mut(),
        ) == 0
        {
            return Err(std::io::Error::last_os_error().into());
        }
        let mut attributes = SECURITY_ATTRIBUTES {
            nLength: std::mem::size_of::<SECURITY_ATTRIBUTES>() as u32,
            lpSecurityDescriptor: descriptor,
            bInheritHandle: 0,
        };
        let created = ServerOptions::new()
            .first_pipe_instance(true)
            .reject_remote_clients(true)
            .create_with_security_attributes_raw(path, std::ptr::from_mut(&mut attributes).cast());
        LocalFree(descriptor);
        created?
    };
    pipe.connect().await?;
    let (read, write) = tokio::io::split(pipe);
    connection(read, write, pattern).await
}

#[cfg(not(any(unix, windows)))]
async fn socket(_: PathBuf, _: bool) -> Result<()> {
    anyhow::bail!("local sockets are unavailable on this platform")
}
