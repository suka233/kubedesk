use super::*;
use kd_assist::voice::{self as pcm, MicrophonePermission, VoiceBackend, VoiceIo};
use serde::{Deserialize, Serialize};
use std::time::Duration;
use tokio::sync::{mpsc, oneshot};
use wire::{VoiceAction as Action, VoiceFailure as Failure, VoicePacket, VoiceSignal};

mod jitter;
use jitter::Jitter;
mod group;
mod mixer;
pub(in crate::runtime) use group::join_local_voice;
pub(in crate::runtime) use mixer::{VoicePresence, VoiceRoom};

const RING_TIMEOUT: Duration = Duration::from_secs(30);
const DEVICE_TIMEOUT: Duration = Duration::from_secs(10);
const SIGNAL_TIMEOUT: Duration = Duration::from_millis(500);
static NEXT_CALL: AtomicU64 = AtomicU64::new(1);

/// The current phase of a voice call, visible to the local user.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum VoicePhase {
    /// No call is in progress.
    #[default]
    Idle,
    /// Waiting for the peer to answer.
    Outgoing,
    /// An incoming call needs a local decision.
    Incoming,
    /// The parties consented and audio devices are starting.
    Connecting,
    /// This endpoint is exchanging voice media.
    Active,
}

/// Why the most recent call ended.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum VoiceEnd {
    /// The local user declined an incoming call.
    Rejected,
    /// The peer declined an outgoing call.
    PeerRejected,
    /// The local user hung up.
    HungUp,
    /// The peer hung up.
    PeerHungUp,
    /// Voice permission was revoked.
    Revoked,
    /// The shared session or voice stream ended.
    Disconnected,
    /// No reply or ready signal arrived before the deadline.
    Timeout,
    /// A participant or its audio device was busy.
    Busy,
    /// The local OS has not authorized microphone access.
    MicrophonePermissionDenied,
    /// The peer's OS has not authorized microphone access.
    PeerMicrophonePermissionDenied,
    /// A login user or audio backend is unavailable.
    Unavailable,
    /// A media device or packet failed.
    MediaError,
}

/// A snapshot, including the call ID needed to act on a particular prompt.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct VoiceState {
    /// Local, session-scoped ID. Zero means no call has occurred yet.
    pub id: u64,
    /// Current call activity.
    pub phase: VoicePhase,
    /// Whether the local microphone's samples are suppressed.
    pub local_muted: bool,
    /// Whether the peer is suppressing microphone samples.
    pub peer_muted: bool,
    /// Set on the idle snapshot of a terminated call.
    pub end_reason: Option<VoiceEnd>,
}

type Reply = oneshot::Sender<Result<()>>;
enum Command {
    Answer(Reply),
    Mute(bool, Reply),
}

#[derive(Clone)]
struct Active {
    commands: mpsc::Sender<Command>,
    cancel: watch::Sender<Option<VoiceEnd>>,
    finished: watch::Receiver<()>,
}

pub(super) struct VoiceControl {
    slot: Mutex<Option<Active>>,
    state: watch::Sender<VoiceState>,
}
impl Default for VoiceControl {
    fn default() -> Self {
        Self {
            slot: Mutex::new(None),
            state: watch::channel(VoiceState::default()).0,
        }
    }
}

/// Local voice controls for either role of a negotiated session.
#[derive(Clone)]
pub struct VoiceHandle(Arc<Context>);
impl VoiceHandle {
    pub(super) fn new(ctx: &Arc<Context>) -> Option<Self> {
        let negotiated = &ctx.session.ready()?.negotiated;
        ((has_devices(ctx) && negotiated.features.contains(&wire::Feature::Voice)
            || group_enabled(ctx) && (ctx.is_device() || has_devices(ctx)))
            && negotiated.channels.contains(&wire::ChannelKind::Voice))
        .then(|| Self(ctx.clone()))
    }

    /// Current call state, including ringing and the last termination reason.
    pub fn state(&self) -> VoiceState {
        *self.0.voice.state.borrow()
    }

    /// Watches current snapshots; an incoming phase is the incoming-call event.
    pub fn changes(&self) -> watch::Receiver<VoiceState> {
        self.0.voice.state.subscribe()
    }

    /// Checks the local OS microphone status without opening a device.
    pub async fn microphone_permission(&self) -> Result<MicrophonePermission> {
        let (backend, _) = resources(&self.0, self.desktop().as_deref()).await?;
        Ok(backend.microphone_permission().await?)
    }

    /// Invokes the local OS permission prompt in response to a user action.
    pub async fn request_microphone(&self) -> Result<MicrophonePermission> {
        let (backend, _) = resources(&self.0, self.desktop().as_deref()).await?;
        Ok(backend.request_microphone().await?)
    }

    /// Starts or joins voice. One-to-one calls wait for the peer to answer.
    pub async fn call(&self) -> Result<u64> {
        let call = Call::reserve(
            self.0.clone(),
            VoicePhase::Outgoing,
            self.0.session.voice_epoch(),
            self.desktop(),
            true,
        )?;
        let id = call.id;
        let (reply, response) = oneshot::channel();
        self.0.spawn(call.run(None, Some(reply)))?;
        response.await.map_err(|_| Error::Closed)??;
        Ok(id)
    }

    fn desktop(&self) -> Option<Arc<WindowsFeatures>> {
        self.0
            .windows
            .as_ref()
            .and_then(|bound| bound.borrow().clone())
    }

    /// Answers the matching incoming call and initializes the audio devices.
    pub async fn answer(&self, id: u64) -> Result<()> {
        self.0.require(Permission::Voice)?;
        self.command(id, VoicePhase::Incoming, Command::Answer)
            .await
    }

    /// Declines a specific incoming call.
    pub async fn reject(&self, id: u64) -> Result<()> {
        self.terminate(id, Some(VoicePhase::Incoming), VoiceEnd::Rejected)
            .await
    }

    /// Cancels an outgoing call or hangs up a connected call.
    pub async fn hang_up(&self, id: u64) -> Result<()> {
        self.terminate(id, None, VoiceEnd::HungUp).await
    }

    /// Suppresses or resumes this endpoint's microphone packets.
    pub async fn set_muted(&self, id: u64, muted: bool) -> Result<()> {
        self.0.require(Permission::Voice)?;
        self.command(id, VoicePhase::Active, |reply| Command::Mute(muted, reply))
            .await
    }

    fn active(&self, id: u64, phase: Option<VoicePhase>) -> Result<Active> {
        let slot = self.0.voice.slot.lock().expect("voice slot poisoned");
        let state = self.state();
        if state.id != id || phase.is_some_and(|expected| state.phase != expected) {
            return Err(Error::Closed);
        }
        slot.clone().ok_or(Error::Closed)
    }

    async fn command(
        &self,
        id: u64,
        phase: VoicePhase,
        command: impl FnOnce(Reply) -> Command,
    ) -> Result<()> {
        let active = self.active(id, Some(phase))?;
        let (reply, response) = oneshot::channel();
        active
            .commands
            .try_send(command(reply))
            .map_err(|error| match error {
                mpsc::error::TrySendError::Full(_) => Error::QueueFull,
                mpsc::error::TrySendError::Closed(_) => Error::Closed,
            })?;
        response.await.map_err(|_| Error::Closed)?
    }

    async fn terminate(&self, id: u64, phase: Option<VoicePhase>, end: VoiceEnd) -> Result<()> {
        let mut active = self.active(id, phase)?;
        active.cancel.send_if_modified(|reason| {
            if reason.is_some() {
                return false;
            }
            *reason = Some(end);
            true
        });
        // The actor clears local media immediately and finishes signaling before
        // the caller can close the surrounding desktop session.
        let _ = active.finished.changed().await;
        Ok(())
    }
}

impl Context {
    fn is_device(&self) -> bool {
        self.session.info().role == Role::Device
    }
}

async fn resources(
    ctx: &Context,
    desktop: Option<&WindowsFeatures>,
) -> Result<(Arc<dyn VoiceBackend>, Option<watch::Receiver<bool>>)> {
    devices(ctx, desktop)?.acquire().await
}

#[derive(Clone)]
enum VoiceDevices {
    Native(Arc<dyn VoiceBackend>),
    Login(Arc<dyn FeatureAvailability>),
}

impl VoiceDevices {
    async fn acquire(self) -> Result<(Arc<dyn VoiceBackend>, Option<watch::Receiver<bool>>)> {
        match self {
            Self::Login(factory) => {
                let lease = factory.acquire().await?;
                Ok((
                    lease.voice.ok_or(Error::Unavailable)?,
                    Some(lease.available),
                ))
            }
            Self::Native(backend) => Ok((backend, None)),
        }
    }
}

fn devices(ctx: &Context, desktop: Option<&WindowsFeatures>) -> Result<VoiceDevices> {
    let factory = if ctx.windows.is_some() {
        let desktop = desktop
            .filter(|desktop| desktop_supports_voice(desktop))
            .ok_or(Error::Unavailable)?;
        Some(&desktop.user)
    } else if ctx.is_device() {
        ctx.options.availability.as_ref()
    } else {
        None
    };
    if let Some(factory) = factory {
        return Ok(VoiceDevices::Login(factory.clone()));
    }
    ctx.options
        .voice
        .clone()
        .map(VoiceDevices::Native)
        .ok_or(Error::Unsupported("voice devices"))
}

fn desktop_supports_voice(desktop: &WindowsFeatures) -> bool {
    // The service's consent UI belongs to the interactive console App.
    desktop.console_user && *desktop.available.borrow()
}

fn has_devices(ctx: &Context) -> bool {
    ctx.options.voice.is_some()
        || (ctx.is_device() && (ctx.windows.is_some() || ctx.options.availability.is_some()))
}

fn group_enabled(ctx: &Context) -> bool {
    let caps = &ctx.session.ready().expect("authenticated voice").negotiated;
    super::super::collaboration::negotiated(caps)
        && caps.features.contains(&wire::Feature::GroupVoice)
}

struct Call {
    ctx: Arc<Context>,
    id: u64,
    epoch: u64,
    desktop: Option<Arc<WindowsFeatures>>,
    commands: mpsc::Receiver<Command>,
    cancel: watch::Receiver<Option<VoiceEnd>>,
    _finished: watch::Sender<()>,
    _legacy: Option<mixer::LegacyClaim>,
}
impl Call {
    fn reserve(
        ctx: Arc<Context>,
        phase: VoicePhase,
        epoch: u64,
        desktop: Option<Arc<WindowsFeatures>>,
        legacy: bool,
    ) -> Result<Self> {
        ctx.require(Permission::Voice)?;
        if ctx.windows.is_some() && !desktop.as_deref().is_some_and(desktop_supports_voice) {
            return Err(Error::Unavailable);
        }
        if ctx.session.voice_epoch() != epoch {
            return Err(Error::PermissionDenied);
        }
        let legacy = if legacy && ctx.is_device() {
            ctx.collaboration
                .as_ref()
                .and_then(|peer| peer.voice_room().map(|room| (peer.id(), room)))
                .map(|(id, room)| room.claim_legacy(id))
                .transpose()?
        } else {
            None
        };
        let mut slot = ctx.voice.slot.lock().expect("voice slot poisoned");
        if let Some(active) = &*slot {
            // The controller's invitation wins a crossed-call race. The device
            // switches to a new incoming prompt and still needs explicit consent.
            if phase == VoicePhase::Incoming
                && ctx.is_device()
                && ctx.voice.state.borrow().phase == VoicePhase::Outgoing
            {
                active.cancel.send_replace(Some(VoiceEnd::Busy));
            } else {
                return Err(kd_assist::Error::VoiceBusy.into());
            }
        }
        let id = NEXT_CALL.fetch_add(1, Ordering::Relaxed);
        let (send, commands) = mpsc::channel(4);
        let (stop, cancel) = watch::channel(None);
        let (completion, finished) = watch::channel(());
        *slot = Some(Active {
            commands: send,
            cancel: stop,
            finished,
        });
        ctx.voice.state.send_replace(VoiceState {
            id,
            phase,
            ..Default::default()
        });
        drop(slot);
        Ok(Self {
            ctx,
            id,
            epoch,
            desktop,
            commands,
            cancel,
            _finished: completion,
            _legacy: legacy,
        })
    }

    fn check_grant(&self) -> std::result::Result<(), Exit> {
        if let Some(reason) = *self.cancel.borrow() {
            return Err(Exit::Local(reason));
        }
        self.ctx.require(Permission::Voice).map_err(local_error)?;
        if self.ctx.session.voice_epoch() != self.epoch {
            return Err(Exit::Local(VoiceEnd::Revoked));
        }
        if self
            .desktop
            .as_deref()
            .is_some_and(|desktop| !desktop_supports_voice(desktop))
        {
            return Err(Exit::Local(VoiceEnd::Unavailable));
        }
        Ok(())
    }

    fn update(&self, change: impl FnOnce(&mut VoiceState)) {
        self.ctx.voice.state.send_if_modified(|state| {
            if state.id != self.id || state.phase == VoicePhase::Idle {
                return false;
            }
            change(state);
            true
        });
    }

    fn finish(&self, reason: VoiceEnd) {
        let mut slot = self.ctx.voice.slot.lock().expect("voice slot poisoned");
        if self.ctx.voice.state.borrow().id == self.id && slot.take().is_some() {
            self.ctx.voice.state.send_replace(VoiceState {
                id: self.id,
                end_reason: Some(reason),
                ..Default::default()
            });
        }
    }

    async fn run(mut self, mut pipe: Option<Pipe>, mut invite: Option<Reply>) -> Result<()> {
        let ctx = self.ctx.clone();
        let mut cancel = self.cancel.clone();
        let mut answer = None;
        let available = self
            .desktop
            .as_ref()
            .map(|desktop| desktop.available.subscribe());
        let exit = tokio::select! {
            biased;
            _ = revoked(&ctx, self.epoch) => Exit::Local(VoiceEnd::Revoked),
            _ = retired(available) => Exit::Local(VoiceEnd::Unavailable),
            request = cancel.wait_for(Option::is_some) =>
                Exit::Local(request.ok().and_then(|request| *request).unwrap_or(VoiceEnd::Disconnected)),
            exit = self.with_resources(&mut pipe, &mut invite, &mut answer) => exit,
        };
        let reason = match exit {
            Exit::Local(reason) | Exit::Remote(reason) => reason,
        };
        // Dropping the raced future above drops its media before publishing idle.
        self.finish(reason);
        for reply in [invite, answer].into_iter().flatten() {
            let _ = reply.send(Err(exit_error(reason)));
        }
        if let Some(mut pipe) = pipe {
            pipe.finish(exit).await;
        }
        Ok(())
    }

    async fn with_resources(
        &mut self,
        pipe: &mut Option<Pipe>,
        invite: &mut Option<Reply>,
        answer: &mut Option<Reply>,
    ) -> Exit {
        let (backend, lease) = match tokio::time::timeout(
            DEVICE_TIMEOUT,
            resources(&self.ctx, self.desktop.as_deref()),
        )
        .await
        {
            Ok(Ok(resources)) => resources,
            Ok(Err(error)) => return local_error(error),
            Err(_) => return Exit::Local(VoiceEnd::Unavailable),
        };
        tokio::select! {
            biased;
            _ = retired(lease) => Exit::Local(VoiceEnd::Unavailable),
            exit = self.conduct(pipe, invite, answer, &*backend) => exit,
        }
    }

    async fn conduct(
        &mut self,
        pipe: &mut Option<Pipe>,
        invite: &mut Option<Reply>,
        answer: &mut Option<Reply>,
        backend: &dyn VoiceBackend,
    ) -> Exit {
        let group = pipe.is_none() && !self.ctx.is_device() && group_enabled(&self.ctx);
        let connecting =
            tokio::time::timeout(RING_TIMEOUT, self.handshake(pipe, invite, answer, backend));
        let io = match connecting.await {
            Ok(Ok(io)) => io,
            Ok(Err(exit)) => return exit,
            Err(_) => return Exit::Local(VoiceEnd::Timeout),
        };
        self.update(|state| state.phase = VoicePhase::Active);
        match self
            .media(pipe.as_mut().expect("connected voice stream"), io, group)
            .await
        {
            Err(exit) => exit,
            Ok(()) => unreachable!("voice media ends with a call reason"),
        }
    }

    async fn handshake(
        &mut self,
        pipe: &mut Option<Pipe>,
        invite: &mut Option<Reply>,
        answer: &mut Option<Reply>,
        backend: &dyn VoiceBackend,
    ) -> std::result::Result<VoiceIo, Exit> {
        if let Some(pipe) = pipe {
            tokio::select! {
                // Consume any prior cancel/invalid data before starting hardware.
                biased;
                incoming = pipe.signal() => {
                    incoming?;
                    return Err(Exit::Local(VoiceEnd::MediaError));
                }
                command = self.commands.recv() => match command {
                    Some(Command::Answer(reply)) => *answer = Some(reply),
                    _ => return Err(Exit::Local(VoiceEnd::Disconnected)),
                }
            }
            self.check_grant()?;
            self.update(|state| state.phase = VoicePhase::Connecting);
            let io = tokio::select! {
                biased;
                incoming = pipe.signal() => {
                    incoming?;
                    return Err(Exit::Local(VoiceEnd::MediaError));
                }
                io = open(backend) => io.map_err(local_error)?,
            };
            self.check_grant()?;
            pipe.send(Action::Accept, false, Failure::Unspecified)
                .await?;
            complete(answer);
            pipe.expect(Action::Ready).await?;
            return Ok(io);
        }

        backend
            .microphone_permission()
            .await
            .map_err(platform_error)?
            .check()
            .map_err(platform_error)?;
        self.check_grant()?;
        let (send, recv) = self
            .ctx
            .session
            .open_channel(ChannelKind::Voice)
            .await
            .map_err(link_error)?;
        let pipe = pipe.insert(Pipe { send, recv });
        pipe.send(Action::Invite, false, Failure::Unspecified)
            .await?;
        complete(invite);
        pipe.expect(Action::Accept).await?;

        self.check_grant()?;
        self.update(|state| state.phase = VoicePhase::Connecting);
        let io = tokio::select! {
            biased;
            incoming = pipe.signal() => {
                incoming?;
                return Err(Exit::Local(VoiceEnd::MediaError));
            }
            io = open(backend) => io.map_err(local_error)?,
        };
        self.check_grant()?;
        pipe.send(Action::Ready, false, Failure::Unspecified)
            .await?;
        Ok(io)
    }

    async fn media(
        &mut self,
        pipe: &mut Pipe,
        mut io: VoiceIo,
        group: bool,
    ) -> std::result::Result<(), Exit> {
        let mut encoder = pcm::encoder().map_err(platform_error)?;
        let mut decoder = pcm::decoder().map_err(platform_error)?;
        let mut jitter = Jitter::default();
        let mut local_muted = false;
        let mut muted_by_host = false;
        let mut revision = 0;
        let mut peer_muted = false;
        let mut capture_deadline = tokio::time::Instant::now() + Duration::from_secs(5);
        loop {
            self.check_grant()?;
            tokio::select! {
                biased;
                command = self.commands.recv() => match command {
                    Some(Command::Mute(muted, reply)) => {
                        // Do not hold up revocation or media playout on a full stream.
                        if muted != local_muted || muted_by_host {
                            let result = pipe.send.try_send(mic_signal(Action::Mute, muted, revision));
                            if let Err(error) = result {
                                let _ = reply.send(Err(error));
                                return Err(Exit::Local(VoiceEnd::MediaError));
                            }
                            local_muted = muted;
                            muted_by_host = false;
                            if !muted {
                                while io.capture.try_recv().is_ok() {}
                            }
                            self.update(|state| state.local_muted = muted);
                        }
                        let _ = reply.send(Ok(()));
                    }
                    Some(Command::Answer(reply)) => { let _ = reply.send(Err(Error::Closed)); }
                    None => return Err(Exit::Local(VoiceEnd::Disconnected)),
                },
                _ = tokio::time::sleep_until(capture_deadline) => return Err(Exit::Local(VoiceEnd::MediaError)),
                _ = jitter.wait() => {
                    self.check_grant()?;
                    let packet = jitter.next();
                    let samples = pcm::decode(&mut decoder, packet.as_deref()).map_err(platform_error)?;
                    io.playback.push(&samples).map_err(platform_error)?;
                }
                frame = io.capture.recv() => {
                    self.check_grant()?;
                    let frame = frame.ok_or(Exit::Local(VoiceEnd::MediaError))?;
                    capture_deadline = tokio::time::Instant::now() + Duration::from_secs(5);
                    if !local_muted && pipe.send.queue_depth() < 3 && (!group || pcm::audible(&frame.samples)) {
                        let sequence = frame.sequence;
                        let timestamp_us = sequence.checked_mul(pcm::FRAME_US)
                            .ok_or(Exit::Local(VoiceEnd::MediaError))?;
                        let opus = pcm::encode(&mut encoder, &frame.samples).map_err(platform_error)?;
                        match pipe.send.try_send(message(Payload::VoicePacket(VoicePacket {
                            opus, sequence, timestamp_us,
                        }))) {
                            Ok(()) | Err(Error::QueueFull) => {}
                            Err(error) => return Err(link_error(error)),
                        }
                    }
                }
                incoming = pipe.recv.recv() => match incoming.map_err(link_error)?.payload {
                    Some(Payload::VoiceSignal(value)) => {
                        let (action, muted) = parse(&value)?;
                        match action {
                            Action::Mute => {
                                peer_muted = muted;
                                jitter.clear();
                                self.update(|state| state.peer_muted = muted);
                            }
                            Action::ForceMute if group && value.mute_revision > revision => {
                                revision = value.mute_revision;
                                local_muted = true;
                                muted_by_host = true;
                                self.update(|state| state.local_muted = true);
                            }
                            _ => return Err(Exit::Local(VoiceEnd::MediaError)),
                        }
                    }
                    Some(Payload::VoicePacket(packet)) if !peer_muted => jitter.insert(packet)?,
                    _ => return Err(Exit::Local(VoiceEnd::MediaError)),
                }
            }
        }
    }
}

impl Drop for Call {
    fn drop(&mut self) {
        self.finish(VoiceEnd::Disconnected);
    }
}

async fn revoked(ctx: &Context, epoch: u64) {
    let mut grants = ctx.session.permission_changes();
    loop {
        if !grants.borrow_and_update().contains(&Permission::Voice)
            || ctx.session.voice_epoch() != epoch
            || grants.changed().await.is_err()
        {
            return;
        }
    }
}

async fn retired(available: Option<watch::Receiver<bool>>) {
    if let Some(mut available) = available {
        let _ = available.wait_for(|value| !*value).await;
    } else {
        std::future::pending().await
    }
}

async fn open(backend: &dyn VoiceBackend) -> Result<VoiceIo> {
    tokio::time::timeout(DEVICE_TIMEOUT, async {
        backend.microphone_permission().await?.check()?;
        backend.open().await
    })
    .await
    .map_err(|_| Error::Unavailable)?
    .map_err(Error::from)
}

fn complete(reply: &mut Option<Reply>) {
    if let Some(reply) = reply.take() {
        let _ = reply.send(Ok(()));
    }
}

#[derive(Clone, Copy)]
enum Exit {
    Local(VoiceEnd),
    Remote(VoiceEnd),
}

fn platform_error(error: kd_assist::Error) -> Exit {
    local_error(Error::Assistance(error))
}

fn local_error(error: Error) -> Exit {
    let reason = match error {
        Error::Assistance(kd_assist::Error::MicrophonePermission) => {
            VoiceEnd::MicrophonePermissionDenied
        }
        Error::Assistance(kd_assist::Error::VoiceBusy) => VoiceEnd::Busy,
        Error::PermissionDenied => VoiceEnd::Revoked,
        Error::Closed | Error::Disconnected => VoiceEnd::Disconnected,
        Error::NoActiveGroupVoice => VoiceEnd::PeerHungUp,
        Error::Unavailable | Error::Unsupported(_) => VoiceEnd::Unavailable,
        Error::Assistance(kd_assist::Error::Io(error))
            if error.kind() == std::io::ErrorKind::NotConnected =>
        {
            VoiceEnd::Unavailable
        }
        _ => {
            tracing::debug!(%error, "voice device or packet failed");
            VoiceEnd::MediaError
        }
    };
    Exit::Local(reason)
}

fn link_error(error: Error) -> Exit {
    tracing::debug!(%error, "voice stream closed");
    Exit::Remote(VoiceEnd::Disconnected)
}

fn exit_error(reason: VoiceEnd) -> Error {
    match reason {
        VoiceEnd::Revoked => Error::PermissionDenied,
        VoiceEnd::Busy => kd_assist::Error::VoiceBusy.into(),
        VoiceEnd::MicrophonePermissionDenied => kd_assist::Error::MicrophonePermission.into(),
        VoiceEnd::Timeout => Error::Timeout,
        VoiceEnd::Unavailable => Error::Unavailable,
        VoiceEnd::MediaError => Error::Remote("voice media failed".into()),
        _ => Error::Closed,
    }
}

fn signal(action: Action, muted: bool, failure: Failure) -> wire::SessionMessage {
    message(Payload::VoiceSignal(VoiceSignal {
        action: action as i32,
        muted,
        failure: failure as i32,
        ..Default::default()
    }))
}

fn mic_signal(action: Action, muted: bool, revision: u64) -> wire::SessionMessage {
    message(Payload::VoiceSignal(VoiceSignal {
        action: action as i32,
        muted,
        mute_revision: revision,
        ..Default::default()
    }))
}

fn parse(signal: &VoiceSignal) -> std::result::Result<(Action, bool), Exit> {
    let invalid = Exit::Local(VoiceEnd::MediaError);
    let action = Action::try_from(signal.action).map_err(|_| invalid)?;
    let failure = Failure::try_from(signal.failure).map_err(|_| invalid)?;
    if (!matches!(action, Action::Mute | Action::ForceMute)
        && (signal.muted || signal.mute_revision != 0))
        || (action == Action::ForceMute && (!signal.muted || signal.mute_revision == 0))
    {
        return Err(invalid);
    }
    match (action, failure) {
        (Action::Reject | Action::HangUp, failure) => Err(Exit::Remote(match failure {
            Failure::Unspecified if action == Action::Reject => VoiceEnd::PeerRejected,
            Failure::Unspecified => VoiceEnd::PeerHungUp,
            Failure::MicrophonePermission => VoiceEnd::PeerMicrophonePermissionDenied,
            Failure::Busy => VoiceEnd::Busy,
            Failure::Unavailable => VoiceEnd::Unavailable,
            Failure::Media => VoiceEnd::MediaError,
            Failure::Timeout => VoiceEnd::Timeout,
            Failure::Revoked => VoiceEnd::Revoked,
        })),
        (
            Action::Invite | Action::Accept | Action::Ready | Action::Mute | Action::ForceMute,
            Failure::Unspecified,
        ) => Ok((action, signal.muted)),
        _ => Err(invalid),
    }
}

struct Pipe {
    send: MessageSender,
    recv: MessageReceiver,
}
impl Pipe {
    async fn send(
        &self,
        action: Action,
        muted: bool,
        failure: Failure,
    ) -> std::result::Result<(), Exit> {
        tokio::time::timeout(
            SIGNAL_TIMEOUT,
            self.send.send_wait(signal(action, muted, failure)),
        )
        .await
        .map_err(|_| Exit::Local(VoiceEnd::Timeout))?
        .map_err(link_error)
    }

    async fn signal(&mut self) -> std::result::Result<Action, Exit> {
        match self.recv.recv().await.map_err(link_error)?.payload {
            Some(Payload::VoiceSignal(value)) => parse(&value).map(|(action, _)| action),
            _ => Err(Exit::Local(VoiceEnd::MediaError)),
        }
    }

    async fn expect(&mut self, action: Action) -> std::result::Result<(), Exit> {
        if self.signal().await? != action {
            return Err(Exit::Local(VoiceEnd::MediaError));
        }
        Ok(())
    }

    async fn finish(&mut self, exit: Exit) {
        let _ = tokio::time::timeout(SIGNAL_TIMEOUT, async {
            if let Exit::Local(reason) = exit {
                let (action, failure) = match reason {
                    VoiceEnd::Rejected => (Action::Reject, Failure::Unspecified),
                    VoiceEnd::Busy => (Action::Reject, Failure::Busy),
                    VoiceEnd::MicrophonePermissionDenied => {
                        (Action::HangUp, Failure::MicrophonePermission)
                    }
                    VoiceEnd::Unavailable => (Action::HangUp, Failure::Unavailable),
                    VoiceEnd::MediaError => (Action::HangUp, Failure::Media),
                    VoiceEnd::Timeout => (Action::HangUp, Failure::Timeout),
                    VoiceEnd::Revoked => (Action::HangUp, Failure::Revoked),
                    _ => (Action::HangUp, Failure::Unspecified),
                };
                self.send.send_wait(signal(action, false, failure)).await?;
            }
            self.send.finish().await?;
            while self.recv.recv().await.is_ok() {}
            Ok::<_, Error>(())
        })
        .await;
    }
}

pub(super) async fn serve(
    ctx: Arc<Context>,
    sender: MessageSender,
    receiver: MessageReceiver,
    desktop: Option<Arc<WindowsFeatures>>,
    waiting_for_desktop: bool,
) -> Result<()> {
    if VoiceHandle::new(&ctx).is_none() {
        return Err(Error::Unsupported("voice calls"));
    }
    ctx.require(Permission::Voice)?;
    let mut pipe = Pipe {
        send: sender,
        recv: receiver,
    };
    if waiting_for_desktop {
        pipe.finish(Exit::Local(VoiceEnd::Unavailable)).await;
        return Ok(());
    }
    let epoch = ctx.session.voice_epoch();
    tokio::select! {
        biased;
        _ = revoked(&ctx, epoch) => return Ok(()),
        result = tokio::time::timeout(Duration::from_secs(2), pipe.expect(Action::Invite)) =>
            result.map_err(|_| Error::Timeout)?.map_err(|_| Error::Protocol("expected voice invitation"))?,
    }
    if ctx.session.voice_epoch() != epoch {
        return Ok(());
    }
    if ctx.is_device() && group_enabled(&ctx) {
        return group::serve(ctx, pipe, epoch, desktop).await;
    }
    match Call::reserve(ctx, VoicePhase::Incoming, epoch, desktop, true) {
        Ok(call) => call.run(Some(pipe), None).await,
        Err(error) => {
            pipe.finish(local_error(error)).await;
            Ok(())
        }
    }
}
