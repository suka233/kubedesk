//! Routes desktop RPC to one helper for the lifetime of its foreground login.

use anyhow::{Result, ensure};
use kd_capture::portal::PortalSession;
use kd_core::{ServiceDesktopResources, internal::kd_session::runtime::ClipboardFactory};
use std::{
    collections::HashSet,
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
    proxy::{self, Rpc},
    user_resources::{RemoteClipboard, Server},
    user_rpc,
};

use super::{
    desktop::Desktop,
    session::{Kind, Seat},
};

struct Call {
    packet: Packet<Request>,
    deadline: Option<Instant>,
    reply: Option<mpsc::SyncSender<io::Result<Packet<Response>>>>,
}

pub(super) struct Broker {
    sender: queue::Sender<Call>,
    runtime: Handle,
    features: watch::Receiver<UserFeatures>,
    wayland: bool,
}

const REQUEST_WAIT: Duration = Duration::from_secs(5);
const NATIVE_OPEN_WAIT: Duration = Duration::from_secs(55);
// The portal enforces the authorization deadline. Leave time after consent
// for the helper to negotiate PipeWire formats and reply to Open.
const PORTAL_OPEN_WAIT: Duration =
    PortalSession::CONSENT_TIMEOUT.saturating_add(Duration::from_secs(15));
// PipeWire capture may retry while waiting up to ten seconds for its first frame.
const PORTAL_CAPTURE_WAIT: Duration = Duration::from_secs(15);

fn opens_resources(command: &Operation) -> bool {
    matches!(command, Operation::Open | Operation::OpenWithCapabilities)
}

fn request_wait(command: &Operation, wayland: bool) -> Duration {
    if wayland
        && matches!(
            command,
            Operation::Start { .. } | Operation::StartDisplay { .. }
        )
    {
        PORTAL_CAPTURE_WAIT
    } else {
        REQUEST_WAIT
    }
}

impl Rpc for Broker {
    fn call(&self, packet: Packet<Request>) -> io::Result<Packet<Response>> {
        // The relay times Open from dispatch so a queued connection gets its
        // own authorization window and a DRM retry has its own deadline.
        let wait = (!opens_resources(&packet.message.command)).then(|| {
            let mut wait =
                request_wait(&packet.message.command, self.wayland) + Duration::from_secs(1);
            if self.wayland {
                // Requests can queue behind the first frame on the ordered helper pipe.
                wait += PORTAL_CAPTURE_WAIT;
            }
            wait
        });
        let (reply, response) = mpsc::sync_channel(1);
        self.sender
            .try_send(Call {
                packet,
                deadline: wait.map(|wait| Instant::now() + wait),
                reply: Some(reply),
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
        let response = match wait {
            Some(wait) => response.recv_timeout(wait),
            None => response
                .recv()
                .map_err(|_| mpsc::RecvTimeoutError::Disconnected),
        };
        response.map_err(|error| match error {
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
            deadline: None,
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
    audio: Arc<proxy::Assistance>,
    drm_setting: Option<bool>,
}

impl Attachment {
    pub fn current(&self, seat: &Seat, drm_enabled: bool) -> bool {
        self.generation == seat.generation
            && self
                .drm_setting
                .is_none_or(|enabled| enabled == drm_enabled)
    }

    pub async fn open(self, slot: u64) -> kd_core::Result<ServiceDesktopResources> {
        let desktop = proxy::resources_async(self.rpc.clone(), slot).await?;
        let features = self.rpc.features.borrow();
        Ok(ServiceDesktopResources {
            desktop,
            clipboard: features.clipboard.clone(),
            audio: self.audio,
            audio_available: features.audio,
        })
    }
}

#[derive(Clone, Copy)]
enum Backend<'a> {
    Session(&'a Desktop),
    Drm,
}

fn backend(seat: &Seat, drm_enabled: bool) -> Option<Backend<'_>> {
    if drm_enabled && seat.needs_drm() {
        Some(Backend::Drm)
    } else {
        seat.desktop.as_ref().ok().map(Backend::Session)
    }
}

struct Endpoint {
    child: Child,
    stream: UnixStream,
    drm: bool,
    wayland: bool,
    clipboard: Option<Arc<user_rpc::Endpoint>>,
    features: UserFeatures,
}

#[derive(Clone, Default)]
struct UserFeatures {
    clipboard: Option<ClipboardFactory>,
    audio: bool,
}

impl Endpoint {
    fn launch(executable: &Path, backend: Backend<'_>, user: bool) -> io::Result<Self> {
        let (service, helper) = StdUnixStream::pair()?;
        service.set_nonblocking(true)?;
        let stream = UnixStream::from_std(service)?;
        let fd = helper.as_raw_fd();
        let root;
        let desktop = match backend {
            Backend::Drm => {
                root = Desktop::drm()?;
                &root
            }
            Backend::Session(desktop) => desktop,
        };
        let drm = matches!(backend, Backend::Drm);
        let audio = user && !drm;
        let clipboard_pair = (audio && desktop.has_clipboard())
            .then(StdUnixStream::pair)
            .transpose()?;
        let mut inherited = vec![fd];
        if let Some((_, helper)) = &clipboard_pair {
            inherited.push(helper.as_raw_fd());
        }
        let mut command = Command::from(desktop.command(executable, &inherited));
        command.arg("helper").arg("--fd").arg(fd.to_string());
        if let Some(clipboard_fd) = inherited.get(1) {
            command.arg("--clipboard-fd").arg(clipboard_fd.to_string());
        }
        if drm {
            command.arg("--drm");
        }
        let child = command.stdin(Stdio::null()).kill_on_drop(true).spawn()?;
        drop(helper);
        let mut features = UserFeatures {
            audio,
            clipboard: None,
        };
        let clipboard = if let Some((service, helper)) = clipboard_pair {
            drop(helper);
            service.set_nonblocking(true)?;
            let server = Server::new(false);
            let endpoint =
                user_rpc::Endpoint::start(UnixStream::from_std(service)?, server.clone());
            let peer = endpoint.clone();
            features.clipboard = Some(Arc::new(move || {
                RemoteClipboard::open(peer.clone(), server.clone())
            }));
            Some(endpoint)
        } else {
            None
        };
        tracing::info!(
            uid = desktop.uid(),
            pid = child.id(),
            drm,
            "desktop helper started"
        );
        Ok(Self {
            child,
            stream,
            drm,
            wayland: desktop.is_wayland(),
            clipboard,
            features,
        })
    }

    async fn request(
        &mut self,
        packet: &Packet<Request>,
        wait: Duration,
    ) -> io::Result<Packet<Response>> {
        protocol::exchange_helper(&mut self.stream, packet, wait, |message| {
            tracing::debug!(line = %message.trim_end(), "desktop helper diagnostic");
        })
        .await
    }

    async fn retire(self) {
        let Self {
            mut child,
            stream,
            clipboard,
            ..
        } = self;
        if let Some(clipboard) = clipboard {
            clipboard.close();
        }
        // EOF lets the helper release held keys and stop capture.
        drop(stream);
        if time::timeout(Duration::from_millis(500), child.wait())
            .await
            .is_err()
        {
            let _ = child.kill().await;
        }
    }
}

fn opened(response: &io::Result<Packet<Response>>) -> bool {
    matches!(response, Ok(packet) if matches!(packet.message, Response::Opened { .. } | Response::Codecs(_)))
}

async fn relay(
    executable: &Path,
    endpoint: &mut Option<Endpoint>,
    mut calls: queue::Receiver<Call>,
    portal: Option<(&Desktop, bool)>,
    features: watch::Sender<UserFeatures>,
) -> io::Result<()> {
    let mut slots = HashSet::new();
    loop {
        let active = endpoint.as_mut().expect("active helper endpoint");
        let call = tokio::select! {
            call = calls.recv() => match call {
                Some(call) => call,
                None => return Ok(()),
            },
            status = active.child.wait() => {
                return Err(io::Error::other(format!("desktop helper exited: {status:?}")));
            }
        };
        let request = &call.packet.message;
        if !active.features.audio
            && matches!(
                request.command,
                Operation::AudioStart | Operation::AudioRead | Operation::AudioStop
            )
        {
            if let Some(reply) = call.reply {
                let _ = reply.send(Ok(Packet::new(Response::Error(
                    "No user session audio is available".into(),
                ))));
            }
            continue;
        }
        let open = opens_resources(&request.command);
        let wait = if open {
            if active.wayland {
                PORTAL_OPEN_WAIT
            } else {
                NATIVE_OPEN_WAIT
            }
        } else {
            request_wait(&request.command, active.wayland)
        };
        let wait = if let Some(deadline) = call.deadline {
            let Some(remaining) = deadline.checked_duration_since(Instant::now()) else {
                continue;
            };
            wait.min(remaining)
        } else {
            wait
        };
        let try_fallback = open && portal.is_some() && slots.is_empty() && active.wayland;
        let mut response = active.request(&call.packet, wait).await;
        if try_fallback && !opened(&response) {
            features.send_replace(UserFeatures::default());
            let reason = match &response {
                Ok(packet) => format!("{:?}", packet.message),
                Err(error) => error.to_string(),
            };
            tracing::info!(%reason, "desktop portal could not open; trying DRM helper");
            // The same authenticated Open reaches the privileged backend only
            // after retiring the portal helper, including a pending dialog.
            endpoint
                .take()
                .expect("active portal helper")
                .retire()
                .await;
            match Endpoint::launch(executable, Backend::Drm, false) {
                Ok(drm) => {
                    let drm = endpoint.insert(drm);
                    response = drm.request(&call.packet, REQUEST_WAIT).await;
                }
                Err(error) => {
                    response = Ok(Packet::new(Response::Error(format!(
                        "start DRM helper: {error}"
                    ))));
                }
            }
        }
        if open && opened(&response) {
            slots.insert(request.slot);
        } else if matches!(request.command, Operation::Close) {
            slots.remove(&request.slot);
        }
        let drm = endpoint.as_ref().is_some_and(|endpoint| endpoint.drm);
        let capture_failed = matches!(request.command, Operation::Frame)
            || drm
                && matches!(
                    request.command,
                    Operation::Displays
                        | Operation::Start { .. }
                        | Operation::StartDisplay { .. }
                        | Operation::DisplayFrame { .. }
                );
        let failed = response.is_err()
            || capture_failed
                && matches!(&response, Ok(packet) if matches!(packet.message, Response::Error(_)));
        if (failed || drm && open)
            && let Ok(packet) = &response
            && let Response::Error(reason) = &packet.message
        {
            tracing::warn!(%reason, "desktop helper operation failed");
        }
        if let Some(reply) = call.reply {
            let _ = reply.send(response);
        }
        if failed {
            return Err(io::Error::other("desktop helper RPC failed"));
        }
        if let Some((desktop, user)) = portal
            && slots.is_empty()
            && (drm || endpoint.is_none())
        {
            if let Some(fallback) = endpoint.take() {
                fallback.retire().await;
            }
            // A fresh request on the same unlocked seat can try portal again.
            let next = Endpoint::launch(executable, Backend::Session(desktop), user)?;
            features.send_replace(next.features.clone());
            *endpoint = Some(next);
        }
    }
}

pub(super) async fn supervise(
    executable: &Path,
    mut seats: watch::Receiver<Seat>,
    mut drm_enabled: watch::Receiver<bool>,
    attached: watch::Sender<Option<Attachment>>,
) {
    let mut epoch = 0;
    loop {
        if seats.has_changed().is_err() {
            break;
        }
        let seat = seats.borrow_and_update().clone();
        let enabled = *drm_enabled.borrow_and_update();
        let uses_setting = !seat
            .login
            .as_ref()
            .is_some_and(|login| login.kind == Kind::X11);
        if let Some(backend) = backend(&seat, enabled) {
            let user = seat
                .login
                .as_ref()
                .is_some_and(|login| login.user_session());
            match Endpoint::launch(executable, backend, user) {
                Ok(endpoint) => {
                    let (features, current_features) = watch::channel(endpoint.features.clone());
                    let wayland = endpoint.wayland;
                    let mut endpoint = Some(endpoint);
                    let portal = match backend {
                        Backend::Session(desktop) if enabled && desktop.is_wayland() => {
                            Some((desktop, user))
                        }
                        _ => None,
                    };
                    let (sender, receiver) = queue::channel(64);
                    let rpc = Arc::new(Broker {
                        sender,
                        runtime: Handle::current(),
                        features: current_features,
                        wayland,
                    });
                    epoch += 1;
                    attached.send_replace(Some(Attachment {
                        generation: seat.generation,
                        epoch,
                        audio: proxy::Assistance::new(rpc.clone()),
                        rpc,
                        drm_setting: uses_setting.then_some(enabled),
                    }));
                    let same_seat = tokio::select! {
                        biased;
                        _ = attached.closed() => break,
                        _ = seats.changed() => false,
                        _ = drm_enabled.changed(), if uses_setting => false,
                        result = relay(executable, &mut endpoint, receiver, portal, features) => {
                            tracing::debug!(?result, "desktop helper connection closed");
                            true
                        }
                    };
                    attached.send_replace(None);
                    if let Some(endpoint) = endpoint {
                        endpoint.retire().await;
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
            result = drm_enabled.changed(), if uses_setting => if result.is_err() { break; },
            _ = time::sleep(Duration::from_secs(1)) => {}
        }
    }
}

fn authenticated_socket(fd: RawFd) -> Result<UnixStream> {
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
    let stream = UnixStream::from_std(socket)?;
    let peer = stream.peer_cred()?;
    // SAFETY: getppid has no arguments or memory effects.
    ensure!(
        peer.uid() == 0 && peer.pid() == Some(unsafe { libc::getppid() }),
        "invalid helper parent"
    );
    Ok(stream)
}

pub(super) async fn run_helper(fd: RawFd, drm: bool, clipboard_fd: Option<RawFd>) -> Result<()> {
    ensure!(
        !drm || nix::unistd::geteuid().is_root(),
        "DRM helper requires root"
    );
    ensure!(
        clipboard_fd.is_none_or(|clipboard_fd| clipboard_fd != fd && !drm),
        "invalid clipboard descriptor"
    );
    let mut stream = authenticated_socket(fd)?;
    let clipboard = clipboard_fd
        .map(authenticated_socket)
        .transpose()?
        .map(|socket| user_rpc::Endpoint::start(socket, Server::new(true)));
    let resources = if drm {
        super::drm_resources
    } else {
        kd_core::native_resources
    };
    let result = helper::serve(&mut stream, resources).await;
    if let Some(clipboard) = clipboard {
        clipboard.close();
    }
    result
}
