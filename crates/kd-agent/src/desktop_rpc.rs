//! Ordered service requests on the desktop helper's two pipes.

use std::{
    io,
    sync::{Arc, Mutex, mpsc},
    time::{Duration, Instant},
};

use tokio::{
    io::{AsyncRead, AsyncWrite},
    sync::{mpsc as queue, oneshot},
    task::JoinHandle,
};

use crate::{
    protocol::{self, Command, Packet, Request, Response},
    replay::Replay,
};

const QUEUE_CAPACITY: usize = 64;
const REQUEST_TIMEOUT: Duration = Duration::from_secs(12);
const RELEASE_TIMEOUT: Duration = Duration::from_millis(300);
#[cfg(any(windows, test))]
const KVM_TIMEOUT: Duration = Duration::from_millis(300);

type Reply = io::Result<Packet<Response>>;

pub(crate) struct Call {
    pub(crate) packet: Packet<Request>,
    reply: ReplyTo,
    expires: Option<Instant>,
}

enum ReplyTo {
    Caller(mpsc::SyncSender<Reply>),
    Broker(oneshot::Sender<Reply>),
}

impl Call {
    pub(crate) fn queue() -> (queue::Sender<Self>, queue::Receiver<Self>) {
        queue::channel(QUEUE_CAPACITY)
    }

    pub(crate) fn finish(self, result: Reply) {
        match self.reply {
            ReplyTo::Caller(reply) => {
                let _ = reply.send(result);
            }
            ReplyTo::Broker(reply) => {
                let _ = reply.send(result);
            }
        }
    }
}

fn disconnected() -> io::Error {
    io::Error::new(io::ErrorKind::NotConnected, "desktop helper unavailable")
}

pub(crate) fn call(
    main: &queue::Sender<Call>,
    input: impl FnOnce() -> Option<queue::Sender<Call>>,
    packet: Packet<Request>,
) -> Reply {
    let sender = if packet.message.command.is_desktop_input() {
        &input().ok_or_else(disconnected)?
    } else {
        main
    };
    call_with_deadline(sender, packet, None)
}

#[cfg(any(windows, test))]
pub(crate) fn call_kvm(input: &queue::Sender<Call>, packet: Packet<Request>) -> Reply {
    call_with_deadline(input, packet, Some(Instant::now() + KVM_TIMEOUT))
}

fn call_with_deadline(
    sender: &queue::Sender<Call>,
    packet: Packet<Request>,
    expires: Option<Instant>,
) -> Reply {
    let (reply, receiver) = mpsc::sync_channel(1);
    sender
        .try_send(Call {
            packet,
            reply: ReplyTo::Caller(reply),
            expires,
        })
        .map_err(|error| match error {
            queue::error::TrySendError::Full(_) => {
                io::Error::new(io::ErrorKind::WouldBlock, "desktop helper queue is full")
            }
            queue::error::TrySendError::Closed(_) => disconnected(),
        })?;
    receiver
        .recv_timeout(expires.map_or(Duration::from_secs(25), |at| {
            at.saturating_duration_since(Instant::now())
        }))
        .map_err(|error| match error {
            mpsc::RecvTimeoutError::Timeout => io::ErrorKind::TimedOut.into(),
            mpsc::RecvTimeoutError::Disconnected => disconnected(),
        })?
}

/// Both pipes belong to the same helper. Only the input worker writes to its pipe.
pub(crate) struct Pipes<S> {
    main: S,
    input: queue::Sender<Call>,
    retire_input: oneshot::Sender<()>,
    input_worker: JoinHandle<()>,
    helper: (u32, u32),
    main_healthy: bool,
}

impl<S: AsyncRead + AsyncWrite + Unpin + Send + 'static> Pipes<S> {
    pub(crate) fn new(
        main: S,
        input: S,
        helper: (u32, u32),
        check_login: impl Fn() -> io::Result<()> + Send + 'static,
        replay: Arc<Mutex<Replay>>,
    ) -> Self {
        let (sender, receiver) = Call::queue();
        let (retire_input, retired) = oneshot::channel();
        let input_worker = tokio::spawn(serve_input(
            input,
            receiver,
            retired,
            helper,
            check_login,
            replay,
        ));
        Self {
            main,
            input: sender,
            retire_input,
            input_worker,
            helper,
            main_healthy: true,
        }
    }

    pub(crate) fn input(&self) -> &queue::Sender<Call> {
        &self.input
    }

    pub(crate) fn is_connected(&self) -> bool {
        self.main_healthy && !self.input.is_closed()
    }

    pub(crate) async fn exchange(&mut self, packet: &Packet<Request>) -> Reply {
        let Request { slot, command } = &packet.message;
        if matches!(command, Command::Close)
            && !matches!(
                self.input_control(*slot, Command::Close).await?.message,
                Response::Ok
            )
        {
            return Err(io::Error::new(
                io::ErrorKind::InvalidData,
                "unexpected input close response",
            ));
        }
        let mut response = self.exchange_main(packet).await?;
        if matches!(command, Command::Open | Command::OpenWithCapabilities)
            && !matches!(response.message, Response::Error(_))
        {
            match self.input_control(*slot, Command::Open).await?.message {
                Response::InputOpened { relative_mouse } => {
                    if let Response::Opened {
                        relative_mouse: advertised,
                        ..
                    } = &mut response.message
                    {
                        *advertised = relative_mouse;
                    }
                }
                Response::Error(error) => {
                    let close = Packet::new(Request {
                        slot: *slot,
                        command: Command::Close,
                    });
                    self.exchange_main(&close).await?;
                    return Ok(Packet::new(Response::Error(error)));
                }
                _ => {
                    return Err(io::Error::new(
                        io::ErrorKind::InvalidData,
                        "unexpected input open response",
                    ));
                }
            }
        }
        Ok(response)
    }

    async fn exchange_main(&mut self, packet: &Packet<Request>) -> Reply {
        // Cancellation can leave a partial packet or an unread reply.
        self.main_healthy = false;
        let result = tokio::select! {
            _ = self.input.closed() => Err(disconnected()),
            result = exchange(&mut self.main, packet, self.helper, REQUEST_TIMEOUT) => result,
        };
        self.main_healthy = result.is_ok();
        result
    }

    async fn input_control(&self, slot: u64, command: Command) -> Reply {
        let (reply, receiver) = oneshot::channel();
        self.input
            .send(Call {
                packet: Packet::new(Request { slot, command }),
                reply: ReplyTo::Broker(reply),
                expires: None,
            })
            .await
            .map_err(|_| disconnected())?;
        receiver.await.map_err(|_| disconnected())?
    }

    pub(crate) async fn restore(&mut self, commands: Vec<Request>) -> io::Result<()> {
        for request in commands {
            let response = if request.command.is_desktop_input() {
                self.input_control(request.slot, request.command).await?
            } else {
                self.exchange(&Packet::new(request)).await?
            };
            if let Response::Error(error) = response.message {
                return Err(io::Error::other(error));
            }
        }
        Ok(())
    }

    pub(crate) async fn release(mut self) {
        let _ = self.retire_input.send(());
        // Give the input worker time to finish an in-flight exchange and release
        // held keys even if the main pipe is waiting for a video response.
        if tokio::time::timeout(RELEASE_TIMEOUT * 2, &mut self.input_worker)
            .await
            .is_err()
        {
            self.input_worker.abort();
            let _ = self.input_worker.await;
        }
        if self.main_healthy {
            release(&mut self.main, self.helper).await;
        }
    }
}

async fn serve_input(
    mut stream: impl AsyncRead + AsyncWrite + Unpin,
    mut receiver: queue::Receiver<Call>,
    mut retired: oneshot::Receiver<()>,
    helper: (u32, u32),
    check_login: impl Fn() -> io::Result<()>,
    replay: Arc<Mutex<Replay>>,
) {
    loop {
        let call = tokio::select! {
            biased;
            _ = &mut retired => None,
            call = receiver.recv() => call,
        };
        let Some(call) = call else { break };
        if let Err(error) = check_login() {
            call.finish(Err(error));
            break;
        }
        if call.expires.is_some_and(|at| Instant::now() >= at) {
            call.finish(Err(io::ErrorKind::TimedOut.into()));
            continue;
        }
        // A display change can hold up the helper past the KVM caller's deadline.
        // Once sent, read the complete reply before reusing this ordered pipe.
        let result = exchange(&mut stream, &call.packet, helper, REQUEST_TIMEOUT).await;
        if let Err(error) = &result {
            // Close a pipe whose framing or request outcome is uncertain.
            tracing::warn!(session = helper.0, pid = helper.1, %error, "desktop helper input pipe failed");
            call.finish(result);
            return;
        }
        if let Err(error) = check_login() {
            call.finish(Err(error));
            break;
        }
        if matches!(call.packet.message.command, Command::RebuildInput(_))
            && matches!(&result, Ok(response) if matches!(response.message, Response::Ok))
        {
            replay
                .lock()
                .expect("desktop replay")
                .record(&call.packet.message);
        }
        call.finish(result);
    }
    receiver.close();
    drop(receiver);
    release(&mut stream, helper).await;
}

async fn exchange(
    stream: &mut (impl AsyncRead + AsyncWrite + Unpin),
    packet: &Packet<Request>,
    (session, pid): (u32, u32),
    wait: Duration,
) -> Reply {
    protocol::exchange_helper(stream, packet, wait, |message| {
        tracing::info!(session, pid, line = %message.trim_end(), "desktop helper diagnostic");
    })
    .await
}

async fn release(stream: &mut (impl AsyncRead + AsyncWrite + Unpin), helper: (u32, u32)) {
    let packet = Packet::new(Request {
        slot: 0,
        command: Command::ReleaseAll,
    });
    let result = exchange(stream, &packet, helper, RELEASE_TIMEOUT).await;
    if !matches!(
        result,
        Ok(Packet {
            message: Response::Ok,
            ..
        })
    ) {
        tracing::debug!("old helper did not confirm resource release");
    }
}

#[cfg(test)]
mod tests;
