use super::{
    pipe::{self, Connection},
    process,
    sessions::Target,
};
use crate::{
    protocol::{self, Codec, Command, Packet, Request, Response},
    proxy::Rpc,
    replay::Replay,
};
use std::{
    io,
    sync::{
        Arc,
        atomic::{AtomicBool, AtomicU64, Ordering},
        mpsc,
    },
    thread,
    time::Duration,
};
use tokio::sync::{mpsc as queue, watch};

struct Call {
    packet: Packet<Request>,
    reply: mpsc::SyncSender<io::Result<Packet<Response>>>,
}

pub struct Broker {
    sender: queue::Sender<Call>,
    destination: Destination,
    ready: watch::Receiver<Option<ReadyDesktop>>,
}

#[derive(Clone)]
struct ReadyDesktop {
    login: (u32, u64),
    codecs: Vec<Codec>,
}

#[derive(Clone)]
enum Destination {
    Console(Arc<AtomicU64>),
    Selected(Target),
    SameLogin {
        session: u32,
        pattern: Option<(u32, u32)>,
    },
}

impl Destination {
    fn session(&self) -> io::Result<(u32, u64)> {
        match self {
            Self::Console(epoch) => process::active_session()
                .map(|id| (id, epoch.load(Ordering::Acquire)))
                .ok_or_else(|| {
                    io::Error::new(io::ErrorKind::NotConnected, "no active console session")
                }),
            Self::Selected(target) => {
                target.check()?;
                Ok((target.candidate.id, target.candidate.key))
            }
            Self::SameLogin { session, .. } => Ok((*session, 0)),
        }
    }
}

impl Broker {
    pub fn start(stop: Arc<AtomicBool>, epoch: Arc<AtomicU64>) -> io::Result<Arc<Self>> {
        Self::start_for(stop, Destination::Console(epoch))
    }

    pub(super) fn for_session(stop: Arc<AtomicBool>, target: Target) -> io::Result<Arc<Self>> {
        Self::start_for(stop, Destination::Selected(target))
    }

    pub(super) fn same_login(
        stop: Arc<AtomicBool>,
        pattern: Option<(u32, u32)>,
    ) -> io::Result<Arc<Self>> {
        let session = process::Token::current()?.session()?;
        Self::start_for(stop, Destination::SameLogin { session, pattern })
    }

    fn start_for(stop: Arc<AtomicBool>, destination: Destination) -> io::Result<Arc<Self>> {
        let (sender, receiver) = queue::channel(64);
        let (ready, observed) = watch::channel(None);
        let target = destination.clone();
        thread::Builder::new()
            .name("service.desktop".into())
            .spawn(move || {
                let result = tokio::runtime::Builder::new_current_thread()
                    .enable_all()
                    .build()
                    .map(|runtime| runtime.block_on(run(receiver, stop, target, ready)));
                if let Err(error) = result {
                    tracing::error!(%error, "desktop broker stopped");
                }
            })?;
        Ok(Arc::new(Self {
            sender,
            destination,
            ready: observed,
        }))
    }

    pub(super) async fn wait_ready(&self) -> io::Result<()> {
        let mut ready = self.ready.clone();
        let result =
            tokio::time::timeout(Duration::from_secs(12), ready.wait_for(Option::is_some)).await;
        match result {
            Ok(Ok(_)) => Ok(()),
            Ok(Err(_)) => Err(io::Error::new(
                io::ErrorKind::NotConnected,
                "desktop helper exited",
            )),
            Err(_) => Err(io::Error::new(
                io::ErrorKind::TimedOut,
                "desktop helper did not start",
            )),
        }
    }

    pub(super) fn encoder_codecs(&self) -> Option<Vec<kd_core::internal::kd_codec::CodecKind>> {
        let login = self.destination.session().ok()?;
        let ready = self.ready.borrow();
        let desktop = ready
            .as_ref()
            .filter(|desktop| desktop.login == login && !desktop.codecs.is_empty())?;
        Some(desktop.codecs.iter().copied().map(Into::into).collect())
    }
}

impl Rpc for Broker {
    fn call(&self, packet: Packet<Request>) -> io::Result<Packet<Response>> {
        // Let cleanup reach the broker after logoff. The selected broker can
        // retire its helper, and checks the login before forwarding annotation.
        if let Destination::Selected(target) = &self.destination
            && !matches!(
                &packet.message.command,
                Command::Close
                    | Command::Annotation(
                        kd_assist::annotation::Update::Clear
                            | kd_assist::annotation::Update::Remove { .. }
                    )
            )
        {
            target.check()?;
        }
        let (reply, receiver) = mpsc::sync_channel(1);
        self.sender
            .try_send(Call { packet, reply })
            .map_err(|error| io::Error::new(io::ErrorKind::WouldBlock, error.to_string()))?;
        receiver
            .recv_timeout(Duration::from_secs(25))
            .map_err(|error| io::Error::new(io::ErrorKind::TimedOut, error))?
    }
    fn notify(&self, packet: Packet<Request>) {
        if let Err(error) = self.call(packet) {
            tracing::debug!(%error, "helper cleanup unavailable");
        }
    }
    fn secure_attention(&self) -> io::Result<()> {
        match &self.destination {
            Destination::Console(_) => process::secure_attention(),
            Destination::Selected(target) => target.secure_attention(),
            Destination::SameLogin { .. } => Err(io::ErrorKind::PermissionDenied.into()),
        }
    }
}

async fn stopping(stop: &AtomicBool) {
    while !stop.load(Ordering::Acquire) {
        tokio::time::sleep(Duration::from_millis(100)).await;
    }
}

async fn exchange(
    connection: &mut Connection,
    packet: &Packet<Request>,
    stop: &AtomicBool,
) -> io::Result<Packet<Response>> {
    tokio::select! {
        result = exchange_timed(connection, packet, Duration::from_secs(12)) => result,
        _ = stopping(stop) => Err(io::Error::new(io::ErrorKind::Interrupted, "service is stopping")),
    }
}

async fn exchange_timed(
    connection: &mut Connection,
    packet: &Packet<Request>,
    wait: Duration,
) -> io::Result<Packet<Response>> {
    let (session, pid) = (connection.session, connection.child.pid);
    protocol::exchange_helper(&mut connection.pipe, packet, wait, |message| {
        tracing::info!(session, pid, line = %message.trim_end(), "desktop helper diagnostic");
    })
    .await
}

async fn maintain(
    connection: &mut Option<Connection>,
    replay: &Replay,
    destination: &Destination,
    stop: &AtomicBool,
) -> io::Result<()> {
    let desired = destination.session();
    if desired.is_err() {
        release(connection).await;
        *connection = None;
    }
    let (session, epoch) = desired?;
    if connection
        .as_ref()
        .is_some_and(|c| c.session == session && c.epoch == epoch && c.child.running())
    {
        return Ok(());
    }
    release(connection).await;
    *connection = None;
    let launch = async {
        if let Destination::SameLogin { pattern, .. } = destination {
            pipe::launch_test(session, *pattern).await
        } else {
            pipe::launch(false, session, epoch).await
        }
    };
    let mut next = tokio::select! {
        result = launch => result?,
        _ = stopping(stop) => return Err(io::Error::new(io::ErrorKind::Interrupted, "service is stopping")),
    };
    if matches!(destination, Destination::Selected(_)) {
        destination.session()?;
    }
    if matches!(destination, Destination::Console(_)) {
        let request = Packet::new(Request {
            slot: 0,
            command: Command::EncoderCodecs,
        });
        let response = exchange(&mut next, &request, stop).await?;
        if let Response::Codecs(codecs) = response.message {
            next.codecs = codecs;
        }
    }
    for command in replay.commands() {
        let response = exchange(&mut next, &Packet::new(command), stop).await?;
        if let Response::Error(error) = response.message {
            return Err(io::Error::other(error));
        }
    }
    tracing::info!(session, pid = next.child.pid, "desktop helper ready");
    *connection = Some(next);
    Ok(())
}

async fn release(connection: &mut Option<Connection>) {
    if let Some(connection) = connection.as_mut()
        && connection.child.running()
    {
        let result = exchange_timed(
            connection,
            &Packet::new(Request {
                slot: 0,
                command: Command::ReleaseAll,
            }),
            Duration::from_millis(300),
        )
        .await;
        if !matches!(
            result,
            Ok(Packet {
                message: Response::Ok,
                ..
            })
        ) {
            tracing::debug!("old helper did not confirm input release");
        }
    }
}

async fn ready(
    connection: &mut Option<Connection>,
    replay: &Replay,
    destination: &Destination,
    stop: &AtomicBool,
) -> io::Result<()> {
    let deadline = tokio::time::Instant::now() + Duration::from_secs(8);
    loop {
        if stop.load(Ordering::Acquire) {
            return Err(io::Error::new(
                io::ErrorKind::Interrupted,
                "service is stopping",
            ));
        }
        match maintain(connection, replay, destination, stop).await {
            Ok(()) => return Ok(()),
            Err(error)
                if error.kind() != io::ErrorKind::PermissionDenied
                    && tokio::time::Instant::now() < deadline =>
            {
                // Console attachment is briefly absent during sign-out and
                // user switching. Keep the authenticated network session alive.
                tokio::time::sleep(Duration::from_millis(100)).await;
            }
            Err(error) => return Err(error),
        }
    }
}

async fn run(
    mut receiver: queue::Receiver<Call>,
    stop: Arc<AtomicBool>,
    destination: Destination,
    started: watch::Sender<Option<ReadyDesktop>>,
) {
    let mut connection = None;
    let mut replay = Replay::default();
    let selected = matches!(destination, Destination::Selected(_));
    if selected {
        if let Err(error) = maintain(&mut connection, &replay, &destination, &stop).await {
            tracing::debug!(%error, "could not start selected desktop helper");
            return;
        }
        started.send_replace(connection.as_ref().map(ready_desktop));
    }
    let mut tick = tokio::time::interval(Duration::from_millis(500));
    loop {
        tokio::select! {
            biased;
            _ = stopping(&stop) => break,
            _ = tick.tick(), if !selected => {
                let ready = maintain(&mut connection, &replay, &destination, &stop).await;
                started.send_replace(connection.as_ref().map(ready_desktop));
                if let Err(error) = ready { tracing::debug!(%error, "waiting for desktop helper"); }
            }
            call = receiver.recv() => {
                let Some(call) = call else { break; };
                if selected {
                    // The authenticated session owns this attachment. Only it can
                    // replace the helper and issue a new display/input epoch.
                    if matches!(call.packet.message.command, Command::Close) {
                        release(&mut connection).await;
                        drop(connection.take());
                        let _ = call.reply.send(Ok(Packet::new(Response::Ok)));
                        break;
                    }
                    let result = async {
                        destination.session()?;
                        let response = exchange(connection.as_mut().expect("selected connection"), &call.packet, &stop).await?;
                        destination.session()?;
                        Ok(response)
                    }.await;
                    let failed = match &result {
                        Err(_) => true,
                        Ok(response) => matches!(call.packet.message.command, Command::Frame)
                            && matches!(response.message, Response::Error(_)),
                    };
                    let _ = call.reply.send(result);
                    if failed { break; }
                    continue;
                }
                // Retired objects must not be resurrected if the old helper is
                // already gone. Cleanup is idempotent on a replacement helper.
                if matches!(call.packet.message.command, Command::Close | Command::Stop | Command::StopDisplay { .. } | Command::DropEncoder { .. }) {
                    replay.record(&call.packet.message);
                }
                let result = async {
                    ready(&mut connection, &replay, &destination, &stop).await?;
                    let result = exchange(connection.as_mut().expect("maintained connection"), &call.packet, &stop).await;
                    let response = match result {
                        Ok(response) => response,
                        Err(error) => {
                            connection = None;
                            // Encoders and read-only queries are safe to retry on a
                            // fresh helper. Keystrokes and text are never repeated.
                            if matches!(call.packet.message.command, Command::Input(_) | Command::Agent { .. } | Command::AgentExec { .. }) { return Err(error); }
                            ready(&mut connection, &replay, &destination, &stop).await?;
                            exchange(connection.as_mut().expect("maintained connection"), &call.packet, &stop).await?
                        }
                    };
                    if !matches!(response.message, Response::Error(_)) { replay.record(&call.packet.message); }
                    Ok(response)
                }.await;
                let _ = call.reply.send(result);
            }
        }
    }
    release(&mut connection).await;
    // Closing the job also terminates any child that stopped responding.
    drop(connection);
}

fn ready_desktop(connection: &Connection) -> ReadyDesktop {
    ReadyDesktop {
        login: (connection.session, connection.epoch),
        codecs: connection.codecs.clone(),
    }
}
