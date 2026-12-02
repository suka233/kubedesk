use jni::{
    Env, JavaVM,
    errors::Result as JniResult,
    jni_sig, jni_str,
    objects::{Global, JClass, JObject, JValue},
};
use kd_sdk::{
    AssistanceError as Error, MicrophonePermission, VOICE_FRAME_SAMPLES as FRAME, VoiceBackend,
    VoiceFrame, VoiceIo, VoicePlayback,
};
use std::{
    sync::{
        OnceLock,
        atomic::{AtomicBool, Ordering},
        mpsc as sync_mpsc,
    },
    time::Duration,
};
use tokio::sync::mpsc;

struct ActivityAudio {
    vm: JavaVM,
    context: Global<JObject<'static>>,
    class: Global<JClass<'static>>,
}

static AUDIO: OnceLock<ActivityAudio> = OnceLock::new();
static IN_USE: AtomicBool = AtomicBool::new(false);

pub(super) fn initialize(env: &mut Env<'_>, context: &JObject<'_>) -> JniResult<()> {
    if AUDIO.get().is_none() {
        let class = env.find_class(jni_str!("com/usekube/kubedesk/texture/VoiceAudio"))?;
        let _ = AUDIO.set(ActivityAudio {
            vm: env.get_java_vm()?,
            context: env.new_global_ref(context)?,
            class: env.new_global_ref(class)?,
        });
    }
    Ok(())
}

impl ActivityAudio {
    fn permission(&self, env: &mut Env<'_>) -> JniResult<MicrophonePermission> {
        let granted = env
            .call_static_method(
                &*self.class,
                jni_str!("hasPermission"),
                jni_sig!("(Landroid/content/Context;)Z"),
                &[JValue::Object(&self.context)],
            )?
            .z()?;
        Ok(if granted {
            MicrophonePermission::Granted
        } else {
            MicrophonePermission::Denied
        })
    }
}

pub(crate) struct Voice;
impl Voice {
    pub(crate) fn available() -> bool {
        AUDIO.get().is_some()
    }
}

#[async_trait::async_trait]
impl VoiceBackend for Voice {
    async fn microphone_permission(&self) -> Result<MicrophonePermission, Error> {
        let Some(audio) = AUDIO.get() else {
            return Ok(MicrophonePermission::Unsupported);
        };
        tokio::task::spawn_blocking(move || {
            audio
                .vm
                .attach_current_thread_for_scope(|env| audio.permission(env))
        })
        .await
        .map_err(platform)?
        .map_err(platform)
    }

    async fn open(&self) -> Result<VoiceIo, Error> {
        let audio = AUDIO
            .get()
            .ok_or(Error::Unsupported("Android voice support"))?;
        tokio::task::spawn_blocking(move || open(audio))
            .await
            .map_err(platform)?
    }
}

struct Lease;
impl Drop for Lease {
    fn drop(&mut self) {
        IN_USE.store(false, Ordering::Release);
    }
}

struct Playback {
    frames: mpsc::Sender<[i16; FRAME]>,
    _stop: sync_mpsc::Sender<()>,
}
impl VoicePlayback for Playback {
    fn push(&mut self, samples: &[f32]) -> Result<(), Error> {
        let mut pcm = [0; FRAME];
        for (sample, output) in samples.iter().zip(&mut pcm) {
            *output = (sample.clamp(-1.0, 1.0) * 32767.0) as i16;
        }
        match self.frames.try_send(pcm) {
            Ok(()) | Err(mpsc::error::TrySendError::Full(_)) => Ok(()),
            Err(mpsc::error::TrySendError::Closed(_)) => {
                Err(Error::Platform("Android voice device closed".into()))
            }
        }
    }
}

fn open(audio: &'static ActivityAudio) -> Result<VoiceIo, Error> {
    IN_USE
        .compare_exchange(false, true, Ordering::AcqRel, Ordering::Acquire)
        .map_err(|_| Error::VoiceBusy)?;
    let lease = Lease;
    let (stop, stopped) = sync_mpsc::channel();
    let (ready, opened) = sync_mpsc::sync_channel(1);
    let (source, capture) = mpsc::channel(3);
    let (frames, playback) = mpsc::channel(3);
    std::thread::Builder::new()
        .name("voice-android".into())
        .spawn(move || {
            let _lease = lease;
            let result = audio.vm.attach_current_thread_for_scope(|env| {
                let device = env
                    .call_static_method(
                        &*audio.class,
                        jni_str!("open"),
                        jni_sig!(
                            "(Landroid/content/Context;)Lcom/usekube/kubedesk/texture/VoiceAudio;"
                        ),
                        &[JValue::Object(&audio.context)],
                    )?
                    .l()?;
                if device.is_null() {
                    let error = if audio.permission(env)? == MicrophonePermission::Denied {
                        Error::MicrophonePermission
                    } else {
                        Error::Platform("Could not open Android voice devices".into())
                    };
                    let _ = ready.send(Err(error));
                    return Ok::<_, jni::errors::Error>(());
                }
                let result = if ready.send(Ok(())).is_ok() {
                    pump(env, &device, stopped, source, playback)
                } else {
                    Ok(())
                };
                // Malformed or interrupted platform I/O can raise during a JNI call.
                env.exception_clear();
                let close = env.call_method(&device, jni_str!("close"), jni_sig!("()V"), &[]);
                result.and(close.map(|_| ()))
            });
            if let Err(error) = result {
                let _ = ready.try_send(Err(platform(error)));
            }
        })?;
    opened
        .recv_timeout(Duration::from_secs(8))
        .map_err(|_| Error::Platform("Android voice initialization timed out".into()))??;
    Ok(VoiceIo {
        capture,
        playback: Box::new(Playback {
            frames,
            _stop: stop,
        }),
    })
}

fn pump(
    env: &mut Env<'_>,
    device: &JObject<'_>,
    stop: sync_mpsc::Receiver<()>,
    source: mpsc::Sender<VoiceFrame>,
    mut playback: mpsc::Receiver<[i16; FRAME]>,
) -> JniResult<()> {
    let input = env.new_short_array(FRAME)?;
    let output = env.new_short_array(FRAME)?;
    let mut pcm = [0i16; FRAME];
    let mut used = 0;
    let mut sequence = 0;
    while matches!(
        stop.recv_timeout(Duration::from_millis(5)),
        Err(sync_mpsc::RecvTimeoutError::Timeout)
    ) {
        let count = env
            .call_method(
                device,
                jni_str!("read"),
                jni_sig!("([SII)I"),
                &[
                    JValue::Object(&input),
                    JValue::Int(used as i32),
                    JValue::Int((FRAME - used) as i32),
                ],
            )?
            .i()?;
        if !(0..=(FRAME - used) as i32).contains(&count) {
            break;
        }
        used += count as usize;
        if used == FRAME {
            input.get_region(env, 0, &mut pcm)?;
            let _ = source.try_send(VoiceFrame {
                sequence,
                samples: pcm
                    .iter()
                    .map(|value| f32::from(*value) / 32768.0)
                    .collect(),
            });
            sequence += 1;
            used = 0;
        }
        if let Ok(pcm) = playback.try_recv() {
            output.set_region(env, 0, &pcm)?;
            let written = env
                .call_method(
                    device,
                    jni_str!("write"),
                    jni_sig!("([S)I"),
                    &[JValue::Object(&output)],
                )?
                .i()?;
            if written < 0 {
                break;
            }
        }
    }
    Ok(())
}

fn platform(error: impl std::fmt::Display) -> Error {
    Error::Platform(error.to_string())
}
