use super::Context;
#[cfg(feature = "terminal")]
use crate::Role;
#[cfg(feature = "terminal")]
use crate::core::ChannelKind;
use crate::{
    Error, Result,
    runtime::{MessageReceiver, MessageSender, message},
};
use kd_proto::v1::{self as wire, Permission, session_message::Payload};
#[cfg(feature = "terminal")]
use portable_pty::{CommandBuilder, PtySize};
#[cfg(feature = "terminal")]
use std::io::{Read, Write};
use std::sync::Arc;
#[cfg(feature = "terminal")]
use tokio::sync::mpsc;

#[cfg(feature = "terminal")]
mod pty;

/// Output from one PTY stream.
#[derive(Clone, Debug)]
pub enum TerminalEvent {
    /// Raw bytes in the shell's encoding.
    Data(Vec<u8>),
    /// The shell exited, or -1 when access was refused/revoked.
    Exit(i32),
}

/// One interactive remote PTY. Dropping it ends that stream.
pub struct Terminal {
    context: Arc<Context>,
    sender: MessageSender,
    receiver: MessageReceiver,
}
impl Terminal {
    /// Writes raw input bytes to the remote PTY.
    pub async fn write(&self, bytes: &[u8]) -> Result<()> {
        self.context.require(Permission::Terminal)?;
        for data in bytes.chunks(65536) {
            self.sender
                .send(message(Payload::TermData(wire::TermData {
                    data: data.to_vec(),
                })))
                .await?;
        }
        Ok(())
    }
    /// Changes the PTY grid.
    pub async fn resize(&self, rows: u32, columns: u32) -> Result<()> {
        self.context.require(Permission::Terminal)?;
        if rows == 0 || columns == 0 || rows > u16::MAX as u32 || columns > u16::MAX as u32 {
            return Err(Error::Protocol("invalid terminal grid"));
        }
        self.sender
            .send(message(Payload::TermResize(wire::TermResize {
                rows,
                columns,
            })))
            .await
    }
    /// Reads the next output or exit event.
    pub async fn read(&mut self) -> Result<TerminalEvent> {
        match self.receiver.recv().await?.payload {
            Some(Payload::TermData(data)) if data.data.len() <= 65536 => {
                Ok(TerminalEvent::Data(data.data))
            }
            Some(Payload::TermExit(exit)) => {
                let _ = self.sender.finish().await;
                Ok(TerminalEvent::Exit(exit.exit_code))
            }
            _ => Err(Error::Protocol("unexpected terminal response")),
        }
    }
    /// Closes the input stream and releases the remote PTY.
    pub async fn close(&self) -> Result<()> {
        self.sender.finish().await
    }
}
#[cfg(feature = "terminal")]
fn size(rows: u32, columns: u32) -> Result<PtySize> {
    if rows == 0 || columns == 0 || rows > u16::MAX as u32 || columns > u16::MAX as u32 {
        return Err(Error::Protocol("invalid terminal grid"));
    }
    Ok(PtySize {
        rows: rows as u16,
        cols: columns as u16,
        pixel_width: 0,
        pixel_height: 0,
    })
}
#[cfg(feature = "terminal")]
pub(super) async fn open(
    ctx: Arc<Context>,
    shell: &str,
    rows: u32,
    columns: u32,
) -> Result<Terminal> {
    if ctx.session.info().role != Role::Controller {
        return Err(Error::PermissionDenied);
    }
    ctx.require(Permission::Terminal)?;
    ctx.negotiated(ChannelKind::Terminal)?;
    size(rows, columns)?;
    let (sender, receiver) = ctx.session.open_channel(ChannelKind::Terminal).await?;
    sender
        .send_wait(message(Payload::TermOpen(wire::TermOpen {
            shell: shell.into(),
            rows,
            columns,
        })))
        .await?;
    Ok(Terminal {
        context: ctx,
        sender,
        receiver,
    })
}
#[cfg(feature = "terminal")]
pub(super) async fn serve(
    ctx: Arc<Context>,
    sender: MessageSender,
    receiver: &mut MessageReceiver,
    backend: Option<Arc<dyn super::TerminalBackend>>,
) -> Result<()> {
    if ctx.session.info().role != Role::Device || ctx.require(Permission::Terminal).is_err() {
        sender
            .send_wait(message(Payload::TermExit(wire::TermExit { exit_code: -1 })))
            .await?;
        sender.finish().await?;
        let _ = tokio::time::timeout(std::time::Duration::from_secs(2), async {
            while receiver.recv().await.is_ok() {}
        })
        .await;
        return Ok(());
    }
    let result = tokio::select! { result = run(ctx.clone(), sender.clone(), receiver, backend) => result, _ = ctx.denied(Permission::Terminal) => Err(Error::PermissionDenied) };
    let result = result.map_err(|error| match error {
        Error::Io(error) if error.kind() == std::io::ErrorKind::NotConnected => Error::Unavailable,
        error => error,
    });
    if matches!(result, Err(Error::Unavailable)) {
        return result;
    }
    if result.is_err() {
        let _ = sender
            .send_wait(message(Payload::TermExit(wire::TermExit { exit_code: -1 })))
            .await;
    }
    let _ = sender.finish().await;
    let _ = tokio::time::timeout(std::time::Duration::from_secs(2), async {
        while receiver.recv().await.is_ok() {}
    })
    .await;
    result
}
#[cfg(feature = "terminal")]
async fn run(
    ctx: Arc<Context>,
    sender: MessageSender,
    receiver: &mut MessageReceiver,
    backend: Option<Arc<dyn super::TerminalBackend>>,
) -> Result<()> {
    let first = tokio::time::timeout(std::time::Duration::from_secs(10), receiver.recv())
        .await
        .map_err(|_| Error::Timeout)??;
    let Some(Payload::TermOpen(open)) = first.payload else {
        return Err(Error::Protocol("terminal requires open"));
    };
    let dimensions = size(open.rows, open.columns)?;
    if open.shell.len() > 4096 || open.shell.contains('\0') {
        return Err(Error::Protocol("invalid shell executable"));
    }
    ctx.require(Permission::Terminal)?;
    #[cfg(feature = "agent")]
    let audit = super::agent::authorize(
        &ctx,
        "terminal",
        serde_json::json!({"shell": open.shell, "rows": open.rows, "columns": open.columns}),
    )
    .await?;
    let result = drive(&ctx, sender, receiver, open.shell, dimensions, backend).await;
    #[cfg(feature = "agent")]
    super::agent::completed(&ctx, audit, "terminal", result.is_ok()).await?;
    result
}

#[cfg(feature = "terminal")]
async fn drive(
    ctx: &Context,
    sender: MessageSender,
    receiver: &mut MessageReceiver,
    shell: String,
    dimensions: PtySize,
    backend: Option<Arc<dyn super::TerminalBackend>>,
) -> Result<()> {
    let backend = backend.unwrap_or_else(|| Arc::new(super::NativeTerminal));
    let spawned = tokio::task::spawn_blocking(move || {
        backend.spawn(&shell, dimensions.rows, dimensions.cols)
    })
    .await
    .map_err(|_| Error::Closed)??;
    let mut process = Some(spawned.process);
    let (writer_tx, mut writer_rx) = tokio::sync::oneshot::channel();
    let mut writer = None;
    let mut starting = true;
    let (data_tx, mut data_rx) = mpsc::channel(4);
    tokio::task::spawn_blocking(move || {
        let mut reader = spawned.reader;
        let mut startup = Some((spawned.writer, writer_tx));
        let mut cursor = pty::StartupCursor::new();
        if cursor.ready() {
            let (writer, ready) = startup.take().expect("startup input");
            let _ = ready.send(Ok(writer));
        }
        let mut bytes = [0; 8192];
        let mut forward = true;
        loop {
            match reader.read(&mut bytes) {
                Ok(0) | Err(_) => break,
                Ok(n) => {
                    let (data, reply) = cursor.filter(&bytes[..n]);
                    if reply {
                        // Keep answering startup even if the session was cancelled.
                        // ClosePseudoConsole on Win10 can wait for this response.
                        let (mut writer, ready) = startup.take().expect("startup input");
                        let result = writer
                            .write_all(b"\x1b[1;1R")
                            .and_then(|_| writer.flush())
                            .map(|_| writer);
                        let failed = result.is_err();
                        let _ = ready.send(result);
                        if failed {
                            break;
                        }
                    }
                    if forward && !data.is_empty() && data_tx.blocking_send(data).is_err() {
                        // Cancellation still needs a reader while ConPTY closes.
                        forward = false;
                    }
                }
            }
        }
        let tail = cursor.finish();
        if forward && !tail.is_empty() {
            let _ = data_tx.blocking_send(tail);
        }
    });
    let mut poll = tokio::time::interval(std::time::Duration::from_millis(50));
    let mut output_done = false;
    let mut exit = None;
    let mut polling = None;
    let mut writing: Option<tokio::task::JoinHandle<std::io::Result<Box<dyn Write + Send>>>> = None;
    let mut resizing: Option<
        tokio::task::JoinHandle<std::io::Result<Box<dyn super::TerminalProcess>>>,
    > = None;
    loop {
        if output_done && let Some(code) = exit {
            sender
                .send_wait(message(Payload::TermExit(wire::TermExit {
                    exit_code: code,
                })))
                .await?;
            return Ok(());
        }
        tokio::select! {
            ready = &mut writer_rx, if starting => {
                writer = Some(ready.map_err(|_| Error::Closed)??);
                starting = false;
            }
            _ = poll.tick(), if exit.is_none() && process.is_some() => {
                let mut pty = process.take().expect("idle PTY");
                polling = Some(tokio::task::spawn_blocking(move || {
                    let exit = pty.poll_exit()?;
                    Ok::<_, std::io::Error>((pty, exit))
                }));
            }
            completed = async { polling.as_mut().expect("pending poll").await }, if polling.is_some() => {
                let (pty, status) = completed.map_err(|_| Error::Closed)??;
                process = Some(pty);
                exit = status;
                polling = None;
            }
            completed = async { writing.as_mut().expect("pending write").await }, if writing.is_some() => {
                writer = Some(completed.map_err(|_| Error::Closed)??);
                writing = None;
            }
            completed = async { resizing.as_mut().expect("pending resize").await }, if resizing.is_some() => {
                process = Some(completed.map_err(|_| Error::Closed)??);
                resizing = None;
            }
            data = data_rx.recv(), if !output_done => match data {
                Some(data) => {
                    ctx.require(Permission::Terminal)?;
                    sender.send(message(Payload::TermData(wire::TermData { data }))).await?;
                }
                None => output_done = true,
            },
            incoming = receiver.recv(), if writer.is_some() && process.is_some() => {
                ctx.require(Permission::Terminal)?;
                match incoming?.payload {
                    Some(Payload::TermData(data)) if data.data.len() <= 65536 => {
                        let mut input = writer.take().expect("idle input");
                        writing = Some(tokio::task::spawn_blocking(move || { input.write_all(&data.data)?; input.flush()?; Ok::<_, std::io::Error>(input) }));
                    }
                    Some(Payload::TermResize(resize)) => {
                        let dimensions = size(resize.rows, resize.columns)?;
                        let pty = process.take().expect("idle PTY");
                        resizing = Some(tokio::task::spawn_blocking(move || { pty.resize(dimensions.rows, dimensions.cols)?; Ok::<_, std::io::Error>(pty) }));
                    }
                    _ => return Err(Error::Protocol("unexpected terminal request")),
                }
            }
        }
    }
}

#[cfg(feature = "terminal")]
pub(super) fn spawn_native(
    shell: &str,
    rows: u16,
    columns: u16,
) -> std::io::Result<super::SpawnedTerminal> {
    let mut command = if shell.is_empty() {
        CommandBuilder::new_default_prog()
    } else {
        CommandBuilder::new(shell)
    };
    command.env("TERM", "xterm-256color");
    let spawned = pty::spawn(
        command,
        size(rows.into(), columns.into()).map_err(std::io::Error::other)?,
    )?;
    Ok(super::SpawnedTerminal {
        process: Box::new(spawned.process),
        reader: spawned.reader,
        writer: spawned.writer,
    })
}

#[cfg(feature = "terminal")]
impl super::TerminalProcess for pty::PtyProcess {
    fn poll_exit(&mut self) -> std::io::Result<Option<i32>> {
        self.poll_exit()
    }
    fn resize(&self, rows: u16, columns: u16) -> std::io::Result<()> {
        self.resize(PtySize {
            rows,
            cols: columns,
            pixel_width: 0,
            pixel_height: 0,
        })
    }
}

#[cfg(not(feature = "terminal"))]
pub(super) async fn open(_: Arc<Context>, _: &str, _: u32, _: u32) -> Result<Terminal> {
    Err(Error::Unsupported("terminal"))
}
#[cfg(not(feature = "terminal"))]
pub(super) async fn serve(
    _: Arc<Context>,
    _: MessageSender,
    _: &mut MessageReceiver,
    _: Option<Arc<dyn super::TerminalBackend>>,
) -> Result<()> {
    Err(Error::Unsupported("terminal"))
}
