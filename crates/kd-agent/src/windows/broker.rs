use super::{pipe, process, sessions::Target};
use crate::{
    desktop_rpc::{self, Call, Pipes},
    protocol::{Codec, Command, Packet, Request, Response},
    proxy::Rpc,
    replay::Replay,
};
use std::{
    future, io,
    path::PathBuf,
    sync::{
        Arc, Mutex,
        atomic::{AtomicBool, AtomicU64, Ordering},
    },
    thread,
    time::Duration,
};
use tokio::{
    net::windows::named_pipe::NamedPipeServer,
    sync::{mpsc as queue, watch},
};

pub struct Broker {
    sender: queue::Sender<Call>,
    destination: Destination,
    ready: watch::Receiver<Option<ReadyDesktop>>,
}

#[derive(Clone)]
struct ReadyDesktop {
    login: (u32, u64),
    codecs: Vec<Codec>,
    input: queue::Sender<Call>,
}

#[derive(Clone)]
enum Destination {
    Console {
        epoch: Arc<AtomicU64>,
        data_dir: PathBuf,
    },
    Selected(Target),
    SameLogin {
        session: u32,
        pattern: Option<(u32, u32)>,
    },
}

impl Destination {
    fn session(&self) -> io::Result<(u32, u64)> {
        match self {
            Self::Console { epoch, .. } => process::active_session()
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

    fn check_login(&self, login: (u32, u64)) -> io::Result<()> {
        if self.session()? == login {
            Ok(())
        } else {
            Err(io::Error::new(
                io::ErrorKind::NotConnected,
                "desktop login changed",
            ))
        }
    }
}

impl Broker {
    pub fn start(
        stop: Arc<AtomicBool>,
        epoch: Arc<AtomicU64>,
        data_dir: PathBuf,
    ) -> io::Result<Arc<Self>> {
        Self::start_for(stop, Destination::Console { epoch, data_dir })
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
        let (sender, receiver) = Call::queue();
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

    pub(super) fn kvm_input(&self) -> Option<((u32, u64), queue::Sender<Call>)> {
        let login = self.destination.session().ok()?;
        let ready = self.ready.borrow();
        let desktop = ready
            .as_ref()
            .filter(|desktop| desktop.login == login && !desktop.input.is_closed())?;
        Some((login, desktop.input.clone()))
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
        desktop_rpc::call(
            &self.sender,
            || {
                self.ready
                    .borrow()
                    .as_ref()
                    .map(|ready| ready.input.clone())
            },
            packet,
        )
    }
    fn notify(&self, packet: Packet<Request>) {
        if let Err(error) = self.call(packet) {
            tracing::debug!(%error, "helper cleanup unavailable");
        }
    }
    fn secure_attention(&self) -> io::Result<()> {
        match &self.destination {
            Destination::Console { .. } => process::secure_attention(),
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

fn interrupted() -> io::Error {
    io::Error::new(io::ErrorKind::Interrupted, "service is stopping")
}

struct Attachment {
    pipes: Pipes<NamedPipeServer>,
    child: process::Child,
    login: (u32, u64),
}

pub(super) fn finish_child(session: u32, child: process::Child) {
    let pid = child.pid;
    match child.finish() {
        Ok((code, job_closed_while_running)) => tracing::info!(
            session,
            pid,
            exit_code = %format_args!("{code:#010x}"),
            job_closed_while_running,
            "desktop helper exited"
        ),
        Err(error) => tracing::info!(session, pid, %error, "desktop helper exit code unavailable"),
    }
}

struct Supervisor {
    destination: Destination,
    stop: Arc<AtomicBool>,
    started: watch::Sender<Option<ReadyDesktop>>,
    replay: Arc<Mutex<Replay>>,
    attachment: Option<Attachment>,
}

impl Supervisor {
    async fn maintain(&mut self) -> io::Result<()> {
        let desired = self.destination.session();
        if self.attachment.as_ref().is_some_and(|attachment| {
            desired
                .as_ref()
                .is_ok_and(|login| *login == attachment.login)
                && attachment.child.running()
                && attachment.pipes.is_connected()
        }) {
            return Ok(());
        }
        self.disconnect().await;
        let login @ (session, epoch) = self.destination.session()?;
        let launch = async {
            match &self.destination {
                Destination::SameLogin { pattern, .. } => {
                    pipe::launch_test(session, *pattern).await
                }
                Destination::Console { data_dir, .. } => {
                    pipe::launch_desktop(session, epoch, Some(data_dir)).await
                }
                Destination::Selected(_) => pipe::launch_desktop(session, epoch, None).await,
            }
        };
        let connection = tokio::select! {
            result = launch => result?,
            _ = stopping(&self.stop) => return Err(interrupted()),
        };
        let destination = self.destination.clone();
        let child = connection.child;
        let mut pipes = Pipes::new(
            connection.pipe,
            connection.input.expect("desktop input pipe"),
            (session, child.pid),
            move || destination.check_login(login),
            self.replay.clone(),
        );
        let initialize = async {
            self.destination.check_login(login)?;
            let mut codecs = Vec::new();
            if matches!(self.destination, Destination::Console { .. }) {
                let request = Packet::new(Request {
                    slot: 0,
                    command: Command::EncoderCodecs,
                });
                if let Response::Codecs(available) = pipes.exchange(&request).await?.message {
                    codecs = available;
                }
            }
            let commands = self.replay.lock().expect("desktop replay").commands();
            pipes.restore(commands).await?;
            self.destination.check_login(login)?;
            Ok(codecs)
        };
        let codecs = match tokio::select! {
            result = initialize => result,
            _ = stopping(&self.stop) => Err(interrupted()),
        } {
            Ok(codecs) => codecs,
            Err(error) => {
                pipes.release().await;
                finish_child(session, child);
                return Err(error);
            }
        };
        tracing::info!(session, pid = child.pid, "desktop helper ready");
        self.started.send_replace(Some(ReadyDesktop {
            login,
            codecs,
            input: pipes.input().clone(),
        }));
        self.attachment = Some(Attachment {
            pipes,
            child,
            login,
        });
        Ok(())
    }

    async fn disconnect(&mut self) {
        self.started.send_replace(None);
        if let Some(Attachment {
            pipes,
            child,
            login,
        }) = self.attachment.take()
        {
            // A departed helper can leave an input acknowledgement buffered.
            // Finish the old worker before the replacement snapshots replay state.
            pipes.release().await;
            finish_child(login.0, child);
        }
    }

    async fn input_disconnected(&self) {
        match &self.attachment {
            Some(attachment) => attachment.pipes.input().closed().await,
            None => future::pending().await,
        }
    }

    async fn exchange(&mut self, packet: &Packet<Request>) -> io::Result<Packet<Response>> {
        let attachment = self.attachment.as_mut().expect("desktop attachment");
        tokio::select! {
            result = attachment.pipes.exchange(packet) => result,
            _ = stopping(&self.stop) => Err(interrupted()),
        }
    }

    async fn ready(&mut self) -> io::Result<()> {
        let deadline = tokio::time::Instant::now() + Duration::from_secs(8);
        loop {
            if self.stop.load(Ordering::Acquire) {
                return Err(interrupted());
            }
            match self.maintain().await {
                Ok(()) => return Ok(()),
                Err(error)
                    if error.kind() != io::ErrorKind::PermissionDenied
                        && tokio::time::Instant::now() < deadline =>
                {
                    // Attachment can briefly disappear during a console login change.
                    tokio::time::sleep(Duration::from_millis(100)).await;
                }
                Err(error) => return Err(error),
            }
        }
    }

    fn record(&self, request: &Request) {
        self.replay.lock().expect("desktop replay").record(request);
    }

    async fn console_call(&mut self, packet: &Packet<Request>) -> io::Result<Packet<Response>> {
        // Retired objects must not be resurrected if the old helper is gone.
        if matches!(
            packet.message.command,
            Command::Close
                | Command::Stop
                | Command::StopDisplay { .. }
                | Command::DropEncoder { .. }
        ) {
            self.record(&packet.message);
        }
        self.ready().await?;
        let response = match self.exchange(packet).await {
            Ok(response) => response,
            Err(error) => {
                self.disconnect().await;
                if matches!(
                    packet.message.command,
                    Command::Agent { .. } | Command::AgentExec { .. }
                ) {
                    return Err(error);
                }
                self.ready().await?;
                let result = self.exchange(packet).await;
                if result.is_err() {
                    self.disconnect().await;
                }
                result?
            }
        };
        if !matches!(response.message, Response::Error(_)) {
            self.record(&packet.message);
        }
        Ok(response)
    }
}

async fn run(
    mut receiver: queue::Receiver<Call>,
    stop: Arc<AtomicBool>,
    destination: Destination,
    started: watch::Sender<Option<ReadyDesktop>>,
) {
    let selected = matches!(destination, Destination::Selected(_));
    let mut supervisor = Supervisor {
        destination,
        stop: stop.clone(),
        started,
        replay: Arc::new(Mutex::new(Replay::default())),
        attachment: None,
    };
    if selected && let Err(error) = supervisor.maintain().await {
        tracing::debug!(%error, "could not start selected desktop helper");
        return;
    }
    let mut tick = tokio::time::interval(Duration::from_millis(500));
    loop {
        tokio::select! {
            biased;
            _ = stopping(&stop) => break,
            _ = supervisor.input_disconnected() => {
                supervisor.disconnect().await;
                if selected { break; }
            }
            _ = tick.tick(), if !selected => {
                if let Err(error) = supervisor.maintain().await {
                    tracing::debug!(%error, "waiting for desktop helper");
                }
            }
            call = receiver.recv() => {
                let Some(call) = call else { break; };
                if selected {
                    // The authenticated session owns this attachment. Only it can
                    // replace the helper and issue a new display/input epoch.
                    if matches!(call.packet.message.command, Command::Close) {
                        supervisor.disconnect().await;
                        call.finish(Ok(Packet::new(Response::Ok)));
                        break;
                    }
                    let result = async {
                        supervisor.destination.session()?;
                        let response = supervisor.exchange(&call.packet).await?;
                        supervisor.destination.session()?;
                        Ok(response)
                    }.await;
                    let failed = match &result {
                        Err(_) => true,
                        Ok(response) => matches!(call.packet.message.command, Command::Frame)
                            && matches!(response.message, Response::Error(_)),
                    };
                    call.finish(result);
                    if failed { break; }
                    continue;
                }
                let result = supervisor.console_call(&call.packet).await;
                call.finish(result);
            }
        }
    }
    supervisor.disconnect().await;
}
