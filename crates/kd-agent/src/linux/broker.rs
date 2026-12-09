//! Routes desktop RPC to one helper for the lifetime of its foreground login.

use anyhow::{Result, ensure};
use std::{
    io,
    os::fd::{AsRawFd, FromRawFd, RawFd},
    os::unix::net::UnixStream as StdUnixStream,
    path::Path,
    process::Stdio,
    sync::{Arc, mpsc},
    time::{Duration, Instant},
};
use tokio::{
    net::UnixStream,
    process::{Child, Command},
    runtime::Handle,
    sync::{mpsc as queue, watch},
    time,
};

use crate::{
    helper,
    protocol::{self, Command as Operation, Packet, Request, Response},
    proxy::Rpc,
};

use super::{desktop::Desktop, session::Seat};

struct Call {
    packet: Packet<Request>,
    reply: Option<(Instant, mpsc::SyncSender<io::Result<Packet<Response>>>)>,
}

pub(super) struct Broker {
    sender: queue::Sender<Call>,
    runtime: Handle,
}

fn timeout(command: &Operation) -> Duration {
    if matches!(command, Operation::Open | Operation::OpenWithCapabilities) {
        // The desktop portal can require local confirmation during initialization.
        Duration::from_secs(55)
    } else {
        Duration::from_secs(5)
    }
}

impl Rpc for Broker {
    fn call(&self, packet: Packet<Request>) -> io::Result<Packet<Response>> {
        let wait = timeout(&packet.message.command) + Duration::from_secs(1);
        let (reply, response) = mpsc::sync_channel(1);
        self.sender
            .try_send(Call {
                packet,
                reply: Some((Instant::now() + wait, reply)),
            })
            .map_err(|error| {
                io::Error::new(
                    if matches!(error, queue::error::TrySendError::Closed(_)) {
                        io::ErrorKind::NotConnected
                    } else {
                        io::ErrorKind::WouldBlock
                    },
                    "desktop helper is unavailable",
                )
            })?;
        response.recv_timeout(wait).map_err(|error| match error {
            mpsc::RecvTimeoutError::Timeout => {
                io::Error::new(io::ErrorKind::TimedOut, "desktop helper did not answer")
            }
            mpsc::RecvTimeoutError::Disconnected => {
                io::Error::new(io::ErrorKind::NotConnected, "desktop helper was retired")
            }
        })?
    }

    fn notify(&self, packet: Packet<Request>) {
        // Cleanup must reach a live helper even when the regular bounded queue is full.
        if let Err(queue::error::TrySendError::Full(call)) = self.sender.try_send(Call {
            packet,
            reply: None,
        }) {
            let sender = self.sender.clone();
            self.runtime.spawn(async move {
                let _ = sender.send(call).await;
            });
        }
    }

    fn secure_attention(&self) -> io::Result<()> {
        Err(io::ErrorKind::Unsupported.into())
    }
}

#[derive(Clone)]
pub(super) struct Attachment {
    pub generation: u64,
    pub epoch: u64,
    pub rpc: Arc<Broker>,
}

fn launch(executable: &Path, desktop: &Desktop) -> io::Result<(Child, UnixStream)> {
    let (service, helper) = StdUnixStream::pair()?;
    service.set_nonblocking(true)?;
    let service = UnixStream::from_std(service)?;
    let fd = helper.as_raw_fd();
    let mut command = Command::from(desktop.command(executable, Some(fd)));
    let child = command
        .arg("helper")
        .arg("--fd")
        .arg(fd.to_string())
        .stdin(Stdio::null())
        .kill_on_drop(true)
        .spawn()?;
    drop(helper);
    Ok((child, service))
}

async fn relay(stream: &mut UnixStream, mut calls: queue::Receiver<Call>) -> io::Result<()> {
    while let Some(call) = calls.recv().await {
        let wait = timeout(&call.packet.message.command);
        let wait = if let Some((deadline, _)) = &call.reply {
            let Some(remaining) = deadline.checked_duration_since(Instant::now()) else {
                continue;
            };
            wait.min(remaining)
        } else {
            wait
        };
        let response = protocol::exchange_helper(stream, &call.packet, wait, |message| {
            tracing::debug!(line = %message.trim_end(), "desktop helper diagnostic");
        })
        .await;
        let failed = response.is_err()
            || matches!(call.packet.message.command, Operation::Frame)
                && matches!(&response, Ok(packet) if matches!(packet.message, Response::Error(_)));
        if let Some((_, reply)) = call.reply {
            let _ = reply.send(response);
        }
        if failed {
            return Err(io::Error::other("desktop helper RPC failed"));
        }
    }
    Ok(())
}

pub(super) async fn supervise(
    executable: &Path,
    mut seats: watch::Receiver<Seat>,
    attached: watch::Sender<Option<Attachment>>,
) {
    let mut epoch = 0;
    loop {
        if seats.has_changed().is_err() {
            break;
        }
        let seat = seats.borrow_and_update().clone();
        if let Ok(desktop) = &seat.desktop {
            match launch(executable, desktop) {
                Ok((mut child, mut stream)) => {
                    let (sender, receiver) = queue::channel(64);
                    epoch += 1;
                    attached.send_replace(Some(Attachment {
                        generation: seat.generation,
                        epoch,
                        rpc: Arc::new(Broker {
                            sender,
                            runtime: Handle::current(),
                        }),
                    }));
                    tracing::info!(
                        uid = desktop.uid(),
                        pid = child.id(),
                        "desktop helper started"
                    );
                    let same_seat = tokio::select! {
                        biased;
                        _ = attached.closed() => break,
                        _ = seats.changed() => false,
                        status = child.wait() => {
                            tracing::warn!(?status, "desktop helper exited");
                            true
                        }
                        result = relay(&mut stream, receiver) => {
                            tracing::debug!(?result, "desktop helper connection closed");
                            true
                        }
                    };
                    attached.send_replace(None);
                    // An EOF lets the helper release held keys and stop capture before it exits.
                    drop(stream);
                    if time::timeout(Duration::from_millis(500), child.wait())
                        .await
                        .is_err()
                    {
                        let _ = child.kill().await;
                    }
                    if !same_seat {
                        continue;
                    }
                }
                Err(error) => tracing::warn!(%error, "could not start desktop helper"),
            }
        }
        tokio::select! {
            _ = attached.closed() => break,
            result = seats.changed() => if result.is_err() { break; },
            _ = time::sleep(Duration::from_secs(1)) => {}
        }
    }
}

pub(super) async fn run_helper(fd: RawFd) -> Result<()> {
    ensure!(fd >= 3, "invalid helper descriptor");
    // SAFETY: the service hands this child the exclusive ownership of a valid
    // inherited socket descriptor. Check manually invoked arguments first.
    let inherited = unsafe { libc::fcntl(fd, libc::F_GETFD) };
    ensure!(inherited != -1, "missing helper socket");
    // SAFETY: fcntl does not transfer descriptor ownership.
    ensure!(
        unsafe { libc::fcntl(fd, libc::F_SETFD, inherited | libc::FD_CLOEXEC) } != -1,
        "could not secure helper socket"
    );
    // SAFETY: fd is open and has not been wrapped by any other owner.
    let socket = unsafe { StdUnixStream::from_raw_fd(fd) };
    socket.set_nonblocking(true)?;
    let mut stream = UnixStream::from_std(socket)?;
    let peer = stream.peer_cred()?;
    // SAFETY: getppid has no arguments or memory effects.
    ensure!(
        peer.uid() == 0 && peer.pid() == Some(unsafe { libc::getppid() }),
        "invalid helper parent"
    );
    helper::serve(&mut stream, kd_core::native_resources).await
}
