use super::*;
use kd_assist::audio;
use wire::audio::Payload as A;

fn packet(payload: A, sequence: u64) -> wire::SessionMessage {
    message(Payload::Audio(wire::Audio {
        payload: Some(payload),
        sequence,
    }))
}

pub(super) async fn enable(ctx: Arc<Context>, enabled: bool, playback: bool) -> Result<()> {
    if ctx.session.info().role != Role::Controller {
        return Err(Error::PermissionDenied);
    }
    let _serial = ctx.audio_control.lock().await;
    if !enabled {
        ctx.audio_enabled.send_replace(false);
        let sender = ctx
            .audio_sender
            .lock()
            .expect("audio sender poisoned")
            .take();
        if let Some(sender) = sender {
            let _ = sender.send_wait(packet(A::Enabled(false), 0)).await;
        }
        return Ok(());
    }
    ctx.require(Permission::Audio)?;
    ctx.negotiated(ChannelKind::Audio)?;
    if *ctx.audio_enabled.borrow() {
        return Ok(());
    }
    let player = if playback {
        let backend = ctx.options.audio.clone();
        Some(
            tokio::task::spawn_blocking(move || backend.playback())
                .await
                .map_err(|_| Error::Closed)??,
        )
    } else {
        None
    };
    let (sender, mut receiver) = ctx.session.open_channel(ChannelKind::Audio).await?;
    sender.send_wait(packet(A::Enabled(true), 0)).await?;
    let reply = tokio::time::timeout(std::time::Duration::from_secs(15), receiver.recv())
        .await
        .map_err(|_| Error::Timeout)??;
    match reply.payload {
        Some(Payload::Audio(wire::Audio {
            payload: Some(A::Enabled(true)),
            ..
        })) => {}
        Some(Payload::Audio(wire::Audio {
            payload: Some(A::Error(error)),
            ..
        })) => return Err(Error::Remote(error)),
        _ => return Err(Error::Protocol("expected audio acknowledgement")),
    }
    ctx.require(Permission::Audio)?;
    ctx.audio_enabled.send_replace(true);
    *ctx.audio_sender.lock().expect("audio sender poisoned") = Some(sender.clone());
    let context = ctx.clone();
    ctx.spawn(async move {
        let audio_channel = sender;
        #[cfg(not(feature = "recording"))]
        let _keepalive = audio_channel;
        let mut decoder = audio::decoder()?;
        let mut enabled = context.audio_enabled.subscribe();
        let mut last = None;
        #[cfg(feature = "recording")]
        let mut clock = super::super::recording::AudioClock::default();
        let result = async {
            loop {
                tokio::select! {
                    _ = context.denied(Permission::Audio) => return Ok(()),
                    _ = enabled.changed() => if !*enabled.borrow_and_update() { return Ok(()); },
                    incoming = receiver.recv() => {
                        context.require(Permission::Audio)?;
                        #[cfg(feature = "recording")]
                        if !playback && !context.recording.active() {
                            let _ = audio_channel.send(packet(A::Enabled(false), 0)).await;
                            return Ok(());
                        }
                        match incoming?.payload {
                            Some(Payload::Audio(wire::Audio { payload: Some(A::Opus(data)), sequence })) => {
                                if last.is_some_and(|previous| sequence <= previous) { return Err(Error::Protocol("audio sequence did not advance")); }
                                last = Some(sequence);
                                let mut pcm = audio::decode(&mut decoder, &data)?;
                                #[cfg(feature = "recording")]
                                context.recording.audio(&mut clock, sequence, &data, std::time::Instant::now());
                                if let Some(player) = &player {
                                    let volume = f32::from_bits(context.audio_volume.load(Ordering::Relaxed));
                                    for sample in &mut pcm { *sample *= volume; }
                                    player.push(&pcm)?;
                                }
                                let _ = context.events.send(FeatureEvent::Audio { sequence });
                            }
                            Some(Payload::Audio(wire::Audio { payload: Some(A::Error(error)), .. })) => return Err(Error::Remote(error)),
                            _ => return Err(Error::Protocol("unexpected audio response")),
                        }
                    }
                }
            }
        }.await;
        context.audio_enabled.send_replace(false);
        result
    })
}

struct Serving(Arc<Context>);
impl Drop for Serving {
    fn drop(&mut self) {
        self.0.audio_serving.store(false, Ordering::SeqCst);
    }
}
pub(super) async fn serve(
    ctx: Arc<Context>,
    sender: MessageSender,
    mut receiver: super::super::MessageReceiver,
    desktop: Option<Arc<super::WindowsFeatures>>,
    waiting_for_desktop: bool,
) -> Result<()> {
    ctx.require(Permission::Audio)?;
    if ctx.session.info().role != Role::Device {
        return Err(Error::PermissionDenied);
    }
    let request = receiver.recv().await?;
    if !matches!(
        request.payload,
        Some(Payload::Audio(wire::Audio {
            payload: Some(A::Enabled(true)),
            ..
        }))
    ) {
        return Err(Error::Protocol("expected audio enable"));
    }
    if waiting_for_desktop {
        return sender
            .send_wait(packet(A::Error(Error::Unavailable.to_string()), 0))
            .await;
    }
    if ctx.audio_serving.swap(true, Ordering::SeqCst) {
        return Err(Error::QueueFull);
    }
    let _serving = Serving(ctx.clone());
    let backend = desktop.map_or_else(
        || ctx.options.audio.clone(),
        |desktop| desktop.audio.clone(),
    );
    if let Some(cast) = ctx.cast_audio.get() {
        return cast.serve(&ctx, sender, receiver, backend).await;
    }
    let capture = tokio::task::spawn_blocking(move || backend.capture())
        .await
        .map_err(|_| Error::Closed)?;
    let mut capture = match capture {
        Ok(capture) => capture,
        Err(error) => {
            sender
                .send_wait(packet(A::Error(error.to_string()), 0))
                .await?;
            return Ok(());
        }
    };
    ctx.require(Permission::Audio)?;
    sender.send_wait(packet(A::Enabled(true), 0)).await?;
    let mut encoder = audio::encoder()?;
    let mut sequence = 0u64;
    #[cfg(feature = "recording")]
    let mut clock = super::super::recording::AudioClock::default();
    loop {
        tokio::select! {
            _ = ctx.denied(Permission::Audio) => return Ok(()),
            request = receiver.recv() => {
                if matches!(request?.payload, Some(Payload::Audio(wire::Audio { payload: Some(A::Enabled(false)), .. }))) { return Ok(()); }
                return Err(Error::Protocol("unexpected audio request"));
            }
            pcm = capture.frames.recv() => {
                ctx.require(Permission::Audio)?;
                let pcm = pcm.ok_or(Error::Remote("system audio source stopped".into()))?;
                sequence = sequence.checked_add(1).ok_or(Error::Protocol("audio sequence exhausted"))?;
                let data = audio::encode(&mut encoder, &pcm)?;
                #[cfg(feature = "recording")]
                ctx.recording.audio(&mut clock, sequence, &data, std::time::Instant::now());
                // A stalled stream is stopped instead of accumulating stale playback.
                tokio::time::timeout(std::time::Duration::from_millis(500), sender.send_wait(packet(A::Opus(data), sequence))).await.map_err(|_| Error::Timeout)??;
            }
        }
    }
}

/// One system-audio capture and Opus encoder for viewers of a cast source.
#[derive(Default)]
pub(in crate::runtime) struct SharedCastAudio {
    stream: tokio::sync::Mutex<std::sync::Weak<CastAudioStream>>,
}

struct CastAudioStream {
    packets: broadcast::Sender<wire::SessionMessage>,
    ended: watch::Receiver<()>,
    worker: tokio::task::AbortHandle,
}

impl Drop for CastAudioStream {
    fn drop(&mut self) {
        self.worker.abort();
    }
}

impl SharedCastAudio {
    async fn subscribe(&self, backend: Arc<dyn AudioBackend>) -> Result<Arc<CastAudioStream>> {
        let mut shared = self.stream.lock().await;
        if let Some(stream) = shared
            .upgrade()
            .filter(|stream| !stream.worker.is_finished())
        {
            return Ok(stream);
        }
        let mut capture = tokio::task::spawn_blocking(move || backend.capture())
            .await
            .map_err(|_| Error::Closed)??;
        let mut encoder = audio::encoder()?;
        let (packets, _) = broadcast::channel(8);
        let (active, ended) = watch::channel(());
        let sink = packets.clone();
        let worker = tokio::spawn(async move {
            let _active = active;
            let mut sequence = 0_u64;
            while let Some(pcm) = capture.frames.recv().await {
                let Ok(data) = audio::encode(&mut encoder, &pcm) else {
                    break;
                };
                sequence += 1;
                let _ = sink.send(packet(A::Opus(data), sequence));
            }
        });
        let stream = Arc::new(CastAudioStream {
            packets,
            ended,
            worker: worker.abort_handle(),
        });
        *shared = Arc::downgrade(&stream);
        Ok(stream)
    }

    async fn serve(
        &self,
        ctx: &Arc<Context>,
        sender: MessageSender,
        mut receiver: super::super::MessageReceiver,
        backend: Arc<dyn AudioBackend>,
    ) -> Result<()> {
        let stream = match self.subscribe(backend).await {
            Ok(stream) => stream,
            Err(error) => {
                sender
                    .send_wait(packet(A::Error(error.to_string()), 0))
                    .await?;
                return Ok(());
            }
        };
        let mut frames = stream.packets.subscribe();
        let mut ended = stream.ended.clone();
        ctx.require(Permission::Audio)?;
        sender.send_wait(packet(A::Enabled(true), 0)).await?;
        loop {
            tokio::select! {
                _ = ctx.denied(Permission::Audio) => return Ok(()),
                _ = ended.changed() => return Ok(()),
                request = receiver.recv() => {
                    if matches!(request?.payload, Some(Payload::Audio(wire::Audio { payload: Some(A::Enabled(false)), .. }))) { return Ok(()); }
                    return Err(Error::Protocol("unexpected audio request"));
                }
                frame = frames.recv() => {
                    let frame = match frame {
                        Ok(frame) => frame,
                        Err(broadcast::error::RecvError::Lagged(_)) => continue,
                        Err(broadcast::error::RecvError::Closed) => return Ok(()),
                    };
                    ctx.require(Permission::Audio)?;
                    tokio::time::timeout(std::time::Duration::from_millis(500), sender.send_wait(frame))
                        .await.map_err(|_| Error::Timeout)??;
                }
            }
        }
    }
}
