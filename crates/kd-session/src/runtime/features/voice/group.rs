use super::*;
use crate::runtime::SessionEnd;
use mixer::{Member, Output, VoiceRoom};

pub(super) async fn serve(
    ctx: Arc<Context>,
    mut pipe: Pipe,
    epoch: u64,
    desktop: Option<Arc<WindowsFeatures>>,
) -> Result<()> {
    let available = desktop
        .as_ref()
        .map(|desktop| desktop.available.subscribe());
    let exit = tokio::select! {
        biased;
        _ = revoked(&ctx, epoch) => Exit::Local(VoiceEnd::Revoked),
        _ = retired(available) => Exit::Local(VoiceEnd::Unavailable),
        result = join(&ctx, &mut pipe, epoch, desktop) => match result {
            Err(exit) => exit,
            Ok(()) => unreachable!("a voice stream ends with a reason"),
        }
    };
    pipe.finish(exit).await;
    Ok(())
}

async fn join(
    ctx: &Arc<Context>,
    pipe: &mut Pipe,
    epoch: u64,
    desktop: Option<Arc<WindowsFeatures>>,
) -> std::result::Result<(), Exit> {
    let peer = ctx
        .collaboration
        .as_ref()
        .ok_or(Exit::Local(VoiceEnd::Unavailable))?;
    let room = peer
        .voice_room()
        .ok_or(Exit::Local(VoiceEnd::Unavailable))?;
    let (mut member, first) = room
        .join(peer.id(), devices(ctx, desktop.as_deref()).ok())
        .map_err(local_error)?;
    if first
        && has_devices(ctx)
        && let Ok(call) = Call::reserve(ctx.clone(), VoicePhase::Incoming, epoch, desktop, false)
    {
        tokio::spawn(call.run_local(room, member.generation));
    }

    // Accept authorizes the caller's remote microphone. Local capture requires
    // a separate local Answer or Join action.
    pipe.send(Action::Accept, false, Failure::Unspecified)
        .await?;
    tokio::time::timeout(RING_TIMEOUT, pipe.expect(Action::Ready))
        .await
        .map_err(|_| Exit::Local(VoiceEnd::Timeout))??;
    let mut mute = member.mute_changes();
    member.activate();
    let mut revision = 0;
    loop {
        tokio::select! {
            change = mute.changed() => {
                change.map_err(|_| Exit::Local(VoiceEnd::Disconnected))?;
                let forced = mute.borrow_and_update().revision;
                if forced != revision {
                    tokio::time::timeout(SIGNAL_TIMEOUT, pipe.send.send_wait(mic_signal(Action::ForceMute, true, forced)))
                        .await.map_err(|_| Exit::Local(VoiceEnd::Timeout))?.map_err(link_error)?;
                    revision = forced;
                }
            }
            incoming = pipe.recv.recv() => match incoming.map_err(link_error)?.payload {
                Some(Payload::VoiceSignal(value)) => {
                    let (action, muted) = parse(&value)?;
                    if action != Action::Mute {
                        return Err(Exit::Local(VoiceEnd::MediaError));
                    }
                    member.mute(muted, value.mute_revision);
                }
                Some(Payload::VoicePacket(packet)) => member.packet(packet),
                _ => return Err(Exit::Local(VoiceEnd::MediaError)),
            },
            output = member.receive.changed() => {
                output.map_err(|_| Exit::Local(VoiceEnd::Disconnected))?;
                let frame = member.receive.borrow_and_update().clone();
                match frame.as_deref() {
                    Some(Output::Remote(packet)) if pipe.send.queue_depth() < 3 => {
                        match pipe.send.try_send(message(Payload::VoicePacket(packet.clone()))) {
                            Ok(()) | Err(Error::QueueFull) => {}
                            Err(error) => return Err(link_error(error)),
                        }
                    }
                    Some(Output::Failed) => return Err(Exit::Local(VoiceEnd::MediaError)),
                    _ => {}
                }
            }
        }
    }
}

pub(in crate::runtime) fn join_local_voice(
    room: Arc<VoiceRoom>,
    reply: Reply,
) -> impl Future<Output = ()> + Send {
    let active = room.active_group().map(|(generation, _)| generation);
    async move {
        let result = match active {
            Ok(generation) => LocalMedia::start(&room, generation, None).await,
            Err(error) => Err(error),
        };
        match result {
            Ok(media) => {
                let _ = reply.send(Ok(()));
                if let Some(media) = media {
                    media.run(&room, None).await;
                }
            }
            Err(error) => {
                let _ = reply.send(Err(error));
            }
        }
    }
}

impl Call {
    async fn run_local(mut self, room: Arc<VoiceRoom>, generation: u64) {
        let ctx = self.ctx.clone();
        let mut cancel = self.cancel.clone();
        let mut ended = ctx.session.ended();
        let mut answer = None;
        let available = self
            .desktop
            .as_ref()
            .map(|desktop| desktop.available.subscribe());
        let opened = tokio::select! {
            biased;
            _ = revoked(&ctx, self.epoch) => Err(Exit::Local(VoiceEnd::Revoked)),
            _ = retired(available) => Err(Exit::Local(VoiceEnd::Unavailable)),
            _ = ended.wait_for(|end| *end != SessionEnd::Open) => Err(Exit::Local(VoiceEnd::Disconnected)),
            _ = room.wait_closed(generation) => Err(Exit::Local(VoiceEnd::PeerHungUp)),
            reason = cancelled(&mut cancel) => Err(Exit::Local(reason)),
            result = self.answer_local(&room, generation, &mut answer) => result,
        };
        let exit = match opened {
            Ok(Some(media)) => {
                self.update(|state| state.phase = VoicePhase::Active);
                complete(&mut answer);
                media.run(&room, Some(&mut self)).await
            }
            Ok(None) => {
                complete(&mut answer);
                Exit::Local(VoiceEnd::HungUp)
            }
            Err(exit) => exit,
        };
        let reason = match exit {
            Exit::Local(reason) | Exit::Remote(reason) => reason,
        };
        self.finish(reason);
        if let Some(answer) = answer {
            let _ = answer.send(Err(exit_error(reason)));
        }
    }

    async fn answer_local(
        &mut self,
        room: &Arc<VoiceRoom>,
        generation: u64,
        answer: &mut Option<Reply>,
    ) -> std::result::Result<Option<LocalMedia>, Exit> {
        tokio::select! {
            _ = room.wait_local_joined(generation) => return Ok(None),
            command = tokio::time::timeout(RING_TIMEOUT, self.commands.recv()) => match command {
                Ok(Some(Command::Answer(reply))) => *answer = Some(reply),
                Err(_) => return Err(Exit::Local(VoiceEnd::Timeout)),
                _ => return Err(Exit::Local(VoiceEnd::Disconnected)),
            },
        }
        self.check_grant()?;
        self.update(|state| state.phase = VoicePhase::Connecting);
        let devices = devices(&self.ctx, self.desktop.as_deref()).map_err(local_error)?;
        let media = LocalMedia::start(room, generation, Some(devices))
            .await
            .map_err(local_error)?;
        self.check_grant()?;
        Ok(media)
    }
}

struct LocalMedia {
    io: VoiceIo,
    member: Member,
    // Release the devices and membership before another consent opens a new endpoint.
    _slot: tokio::sync::OwnedMutexGuard<()>,
    available: Option<watch::Receiver<bool>>,
}

impl LocalMedia {
    async fn start(
        room: &Arc<VoiceRoom>,
        generation: u64,
        invitation: Option<VoiceDevices>,
    ) -> Result<Option<Self>> {
        let Some(slot) = room.local_device_slot(generation).await? else {
            return Ok(None);
        };
        let explicit = invitation.is_none();
        let devices = match invitation {
            Some(devices) => devices,
            None => {
                let (current, devices) = room.active_group()?;
                if current != generation {
                    return Err(Error::NoActiveGroupVoice);
                }
                devices.ok_or(Error::Unavailable)?
            }
        };
        let member = room.join_local(generation)?;
        let mut stop = member.stop_requested();
        let (io, available) = tokio::select! {
            biased;
            _ = room.wait_closed(generation) => return Err(Error::NoActiveGroupVoice),
            _ = stop.wait_for(|stop| *stop) => return Err(Error::Closed),
            result = async {
                let (backend, available) = tokio::time::timeout(DEVICE_TIMEOUT, devices.acquire())
                    .await.map_err(|_| Error::Unavailable)??;
                let io = tokio::select! {
                    biased;
                    _ = retired(available.clone()) => return Err(Error::Unavailable),
                    result = open(&*backend) => result?,
                };
                Ok((io, available))
            } => result?,
        };
        member.activate_local(explicit)?;
        Ok(Some(Self {
            io,
            member,
            _slot: slot,
            available,
        }))
    }

    async fn run(mut self, room: &VoiceRoom, call: Option<&mut Call>) -> Exit {
        let mut stop = self.member.stop_requested();
        let cancel = call.as_ref().map(|call| call.cancel.clone());
        // A consented local endpoint belongs to the call. The first viewer
        // may close its desktop session while other participants remain.
        tokio::select! {
            biased;
            _ = retired(self.available.clone()) => Exit::Local(VoiceEnd::Unavailable),
            _ = room.wait_closed(self.member.generation) => Exit::Local(VoiceEnd::PeerHungUp),
            _ = stop.wait_for(|stop| *stop) => Exit::Local(VoiceEnd::HungUp),
            reason = async {
                match cancel {
                    Some(mut cancel) => cancelled(&mut cancel).await,
                    None => std::future::pending().await,
                }
            } => Exit::Local(reason),
            Err(exit) = self.exchange(call) => exit,
        }
    }

    async fn exchange(&mut self, mut call: Option<&mut Call>) -> std::result::Result<(), Exit> {
        let Self { io, member, .. } = self;
        let capture_timeout = Duration::from_secs(5);
        let mut deadline = tokio::time::Instant::now() + capture_timeout;
        let mut mute = member.mute_changes();
        mute.mark_changed();
        loop {
            tokio::select! {
                biased;
                command = async { match &mut call {
                    Some(call) => call.commands.recv().await,
                    None => std::future::pending().await,
                } } => match command {
                    Some(Command::Mute(muted, reply)) => {
                        member.mute(muted, 0);
                        let _ = reply.send(Ok(()));
                    }
                    Some(Command::Answer(reply)) => { let _ = reply.send(Err(Error::Closed)); }
                    None => return Err(Exit::Local(VoiceEnd::Disconnected)),
                },
                Ok(()) = mute.changed() => {
                    let muted = mute.borrow_and_update().muted;
                    if !muted {
                        while io.capture.try_recv().is_ok() {}
                    }
                    if let Some(call) = &call {
                        call.update(|state| state.local_muted = muted);
                    }
                }
                _ = tokio::time::sleep_until(deadline) => return Err(Exit::Local(VoiceEnd::MediaError)),
                frame = io.capture.recv() => {
                    member.frame(frame.ok_or(Exit::Local(VoiceEnd::MediaError))?);
                    deadline = tokio::time::Instant::now() + capture_timeout;
                }
                output = member.receive.changed() => {
                    output.map_err(|_| Exit::Local(VoiceEnd::Disconnected))?;
                    match member.receive.borrow_and_update().as_deref() {
                        Some(Output::Local(samples)) => io.playback.push(samples.as_slice()).map_err(platform_error)?,
                        Some(Output::Failed) => return Err(Exit::Local(VoiceEnd::MediaError)),
                        _ => {}
                    }
                }
            }
        }
    }
}

async fn cancelled(cancel: &mut watch::Receiver<Option<VoiceEnd>>) -> VoiceEnd {
    cancel
        .wait_for(Option::is_some)
        .await
        .ok()
        .and_then(|reason| *reason)
        .unwrap_or(VoiceEnd::Disconnected)
}
