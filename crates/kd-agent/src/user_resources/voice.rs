use super::*;
use kd_assist::{
    Error,
    voice::{FRAME_SAMPLES, Frame, MicrophonePermission, VoiceIo, VoicePlayback},
};

const PCM_BYTES: usize = FRAME_SAMPLES * size_of::<f32>();

pub(super) struct Device {
    capture: AsyncMutex<mpsc::Receiver<Frame>>,
    playback: Mutex<Option<Box<dyn VoicePlayback>>>,
}
impl Device {
    pub(super) fn new(io: VoiceIo) -> Self {
        Self {
            capture: AsyncMutex::new(io.capture),
            playback: Mutex::new(Some(io.playback)),
        }
    }

    pub(super) fn stop(&self) {
        self.playback.lock().expect("user voice poisoned").take();
    }

    pub(super) async fn read(&self) -> io::Result<Vec<u8>> {
        let mut frames = self.capture.lock().await;
        let frame = match tokio::time::timeout(Duration::from_millis(80), frames.recv()).await {
            Ok(Some(frame)) => frame,
            Ok(None) => return Err(user_rpc::unavailable()),
            Err(_) => return Ok(Vec::new()),
        };
        let mut bytes = Vec::with_capacity(8 + PCM_BYTES);
        bytes.extend_from_slice(&frame.sequence.to_le_bytes());
        bytes.extend(frame.samples.iter().flat_map(|sample| sample.to_le_bytes()));
        Ok(bytes)
    }

    pub(super) fn play(&self, bytes: &[u8]) -> io::Result<Vec<u8>> {
        let samples = decode_pcm(bytes)?;
        let mut playback = self.playback.lock().expect("user voice poisoned");
        playback
            .as_mut()
            .ok_or_else(user_rpc::unavailable)?
            .push(&samples)
            .map_err(local_error)?;
        Ok(Vec::new())
    }
}

impl Server {
    pub(super) fn voice_device(&self, id: u64) -> io::Result<Arc<Device>> {
        match self
            .resources
            .lock()
            .expect("user resources poisoned")
            .get(&id)
        {
            Some(Resource::Voice(device)) => Ok(device.clone()),
            _ => Err(user_rpc::unavailable()),
        }
    }
}

pub(super) fn local_error(error: Error) -> io::Error {
    match error {
        Error::VoiceBusy => io::Error::other("voice_busy"),
        _ => io::Error::other(error),
    }
}

fn remote_error(error: io::Error) -> Error {
    match error.to_string().as_str() {
        "microphone_permission_denied" => Error::MicrophonePermission,
        "voice_busy" => Error::VoiceBusy,
        _ => Error::Io(error),
    }
}

fn decode_pcm(bytes: &[u8]) -> io::Result<Vec<f32>> {
    if bytes.len() != PCM_BYTES {
        return Err(io::Error::new(
            io::ErrorKind::InvalidData,
            "invalid voice frame size",
        ));
    }
    let samples: Vec<_> = bytes
        .chunks_exact(4)
        .map(|sample| f32::from_le_bytes(sample.try_into().expect("fixed sample size")))
        .collect();
    if samples.iter().any(|sample| !sample.is_finite()) {
        return Err(io::Error::new(
            io::ErrorKind::InvalidData,
            "non-finite voice sample",
        ));
    }
    Ok(samples)
}

struct Player {
    send: mpsc::Sender<Vec<u8>>,
    task: tokio::task::JoinHandle<()>,
    _resource: RemoteVoice,
}

struct RemoteVoice {
    peer: Arc<Endpoint>,
    id: u64,
}
impl Drop for RemoteVoice {
    fn drop(&mut self) {
        self.peer.release_media(self.id);
    }
}
impl VoicePlayback for Player {
    fn push(&mut self, samples: &[f32]) -> kd_assist::Result<()> {
        let bytes = samples
            .iter()
            .flat_map(|sample| sample.to_le_bytes())
            .collect();
        match self.send.try_send(bytes) {
            Ok(()) | Err(mpsc::error::TrySendError::Full(_)) => Ok(()),
            Err(mpsc::error::TrySendError::Closed(_)) => Err(user_rpc::unavailable().into()),
        }
    }
}
impl Drop for Player {
    fn drop(&mut self) {
        self.task.abort();
    }
}

#[async_trait::async_trait]
impl kd_core::VoiceBackend for BoundResources {
    async fn microphone_permission(&self) -> kd_assist::Result<MicrophonePermission> {
        let bytes = self
            .peer
            .call(Operation::VoicePermission, Vec::new())
            .await
            .map_err(remote_error)?;
        Ok(user_rpc::decode(&bytes)?)
    }

    async fn open(&self) -> kd_assist::Result<VoiceIo> {
        let peer = self.peer.clone();
        // The caller can cancel during allocation. The detached task releases
        // a successful allocation even if its result can no longer be consumed.
        let resource = tokio::spawn(async move {
            let bytes = peer
                .call(Operation::VoiceOpen, Vec::new())
                .await
                .map_err(remote_error)?;
            let id = user_rpc::decode(&bytes)?;
            Ok::<_, Error>(RemoteVoice { peer, id })
        })
        .await
        .map_err(|error| Error::Platform(error.to_string()))??;
        let id = resource.id;
        let peer = self.peer.clone();
        let (capture, frames) = mpsc::channel(3);
        let (send, mut playback) = mpsc::channel(3);
        let task = tokio::spawn(async move {
            let read = async {
                loop {
                    let bytes = peer
                        .call(Operation::VoiceCapture { id }, Vec::new())
                        .await?;
                    if let Some((index, bytes)) = bytes.split_first_chunk::<8>() {
                        let frame = Frame {
                            sequence: u64::from_le_bytes(*index),
                            samples: decode_pcm(bytes)?,
                        };
                        if matches!(
                            capture.try_send(frame),
                            Err(mpsc::error::TrySendError::Closed(_))
                        ) {
                            break;
                        }
                    } else if !bytes.is_empty() {
                        return Err(io::Error::new(
                            io::ErrorKind::InvalidData,
                            "invalid voice sequence",
                        ));
                    }
                }
                Ok::<_, io::Error>(())
            };
            let play = async {
                while let Some(bytes) = playback.recv().await {
                    peer.call(Operation::VoicePlay { id }, bytes).await?;
                }
                Ok::<_, io::Error>(())
            };
            let result = tokio::select! { result = read => result, result = play => result };
            if let Err(error) = result {
                tracing::debug!(%error, "login user voice device stopped");
            }
        });
        Ok(VoiceIo {
            capture: frames,
            playback: Box::new(Player {
                send,
                task,
                _resource: resource,
            }),
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use kd_core::VoiceBackend;
    use std::sync::atomic::{AtomicBool, Ordering};

    struct Fake(Arc<AtomicBool>);
    impl VoicePlayback for Fake {
        fn push(&mut self, samples: &[f32]) -> kd_assist::Result<()> {
            assert_eq!(samples, &[0.25; FRAME_SAMPLES]);
            self.0.store(true, Ordering::Release);
            Ok(())
        }
    }
    #[async_trait::async_trait]
    impl VoiceBackend for Fake {
        async fn microphone_permission(&self) -> kd_assist::Result<MicrophonePermission> {
            Ok(MicrophonePermission::Granted)
        }
        async fn open(&self) -> kd_assist::Result<VoiceIo> {
            let (sender, capture) = mpsc::channel(1);
            sender
                .try_send(Frame {
                    sequence: 10,
                    samples: vec![0.5; FRAME_SAMPLES],
                })
                .unwrap();
            // Deliver one frame and keep a pending read during release.
            let player = Fake(self.0.clone());
            struct Holding {
                player: Fake,
                _sender: mpsc::Sender<Frame>,
            }
            impl VoicePlayback for Holding {
                fn push(&mut self, samples: &[f32]) -> kd_assist::Result<()> {
                    self.player.push(samples)
                }
            }
            player.0.store(false, Ordering::Release);
            Ok(VoiceIo {
                capture,
                playback: Box::new(Holding {
                    player,
                    _sender: sender,
                }),
            })
        }
    }

    #[tokio::test]
    async fn pcm_crosses_the_user_pipe_and_releases_native_handle() {
        let played = Arc::new(AtomicBool::new(false));
        let mut user = Server::new(true);
        Arc::get_mut(&mut user).unwrap().voice = Arc::new(Fake(played.clone()));
        let (a, b) = tokio::io::duplex(32 * 1024);
        let _worker = Endpoint::start(a, user.clone());
        let backend = BoundResources {
            peer: Endpoint::start(b, Server::new(false)),
        };
        assert_eq!(
            backend.microphone_permission().await.unwrap(),
            MicrophonePermission::Granted
        );
        let mut io = backend.open().await.unwrap();
        let frame = tokio::time::timeout(Duration::from_secs(2), io.capture.recv())
            .await
            .unwrap()
            .unwrap();
        assert_eq!(frame.sequence, 10);
        assert_eq!(frame.samples, vec![0.5; FRAME_SAMPLES]);
        io.playback.push(&[0.25; FRAME_SAMPLES]).unwrap();
        tokio::time::timeout(Duration::from_secs(2), async {
            while !played.load(Ordering::Acquire) {
                tokio::task::yield_now().await;
            }
        })
        .await
        .unwrap();
        let device = user.voice_device(1).unwrap();
        drop(io);
        tokio::time::timeout(Duration::from_secs(2), async {
            while device.playback.lock().unwrap().is_some() {
                tokio::task::yield_now().await;
            }
        })
        .await
        .unwrap();
    }
}
