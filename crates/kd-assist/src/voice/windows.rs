use super::{device::*, *};
use std::{ptr, sync::mpsc as sync_mpsc, time::Duration};
use windows::{
    Security::Authorization::AppCapabilityAccess::{AppCapability, AppCapabilityAccessStatus},
    Win32::{
        Foundation::E_ACCESSDENIED,
        Media::Audio::*,
        System::Com::{
            CLSCTX_INPROC_SERVER, COINIT_MULTITHREADED, CoCreateInstance, CoInitializeEx,
            CoTaskMemFree, CoUninitialize,
        },
    },
    core::{HSTRING, PCWSTR},
};

struct Com;
impl Com {
    fn initialize() -> windows::core::Result<Self> {
        // SAFETY: Balance every successful COM initialization on this worker thread.
        unsafe { CoInitializeEx(None, COINIT_MULTITHREADED).ok()? };
        Ok(Self)
    }
}
impl Drop for Com {
    fn drop(&mut self) {
        // SAFETY: The worker holds one successful initialization.
        unsafe { CoUninitialize() }
    }
}

pub(super) fn permission() -> MicrophonePermission {
    let Ok(_com) = Com::initialize() else {
        return MicrophonePermission::Unknown;
    };
    check_access()
}

fn check_access() -> MicrophonePermission {
    use AppCapabilityAccessStatus as Status;
    match AppCapability::Create(&HSTRING::from("microphone")).and_then(|c| c.CheckAccess()) {
        Ok(Status::Allowed) => MicrophonePermission::Granted,
        Ok(Status::DeniedBySystem | Status::DeniedByUser) => MicrophonePermission::Denied,
        // The Win32 desktop app may not have a packaged capability declaration.
        // WASAPI open is authoritative for those processes.
        _ => MicrophonePermission::Unknown,
    }
}

struct Device {
    speaker: Speaker,
    _stop: sync_mpsc::Sender<()>,
}
impl VoicePlayback for Device {
    fn push(&mut self, samples: &[f32]) -> Result<()> {
        self.speaker.push(samples);
        Ok(())
    }
}

pub(super) fn open() -> Result<VoiceIo> {
    let lease = DeviceLease::acquire()?;
    let (stop, stopped) = sync_mpsc::channel::<()>();
    let (ready, opened) = sync_mpsc::sync_channel(1);
    let (send, frames) = mpsc::channel(3);
    let speaker = Speaker::default();
    let output = speaker.clone();
    std::thread::Builder::new()
        .name("voice-wasapi".into())
        .spawn(move || {
            let _lease = lease;
            let devices = match Com::initialize().map_err(platform) {
                Ok(com) => {
                    if let Err(error) = check_access().check() {
                        let _ = ready.send(Err(error));
                        return;
                    }
                    Devices::open().map(|devices| (devices, com))
                }
                Err(error) => Err(error),
            };
            match devices {
                Ok((devices, _com)) if ready.send(Ok(())).is_ok() => {
                    let mut capture = Capture::new(send);
                    loop {
                        if let Err(error) = devices.pump(&mut capture, &output) {
                            tracing::debug!(%error, "voice audio device stopped");
                            break;
                        }
                        if !matches!(
                            stopped.recv_timeout(Duration::from_millis(5)),
                            Err(sync_mpsc::RecvTimeoutError::Timeout)
                        ) {
                            break;
                        }
                    }
                    drop(devices);
                }
                Ok(_) => {}
                Err(error) => {
                    let _ = ready.send(Err(error));
                }
            }
        })?;
    opened
        .recv_timeout(Duration::from_secs(8))
        .map_err(|_| Error::Platform("WASAPI voice initialization timed out".into()))??;
    Ok(VoiceIo {
        capture: frames,
        playback: Box::new(Device {
            speaker,
            _stop: stop,
        }),
    })
}

struct Devices {
    capture: IAudioClient2,
    input: IAudioCaptureClient,
    playback: IAudioClient2,
    output: IAudioRenderClient,
    capacity: u32,
}

impl Devices {
    fn open() -> Result<Self> {
        // SAFETY: The endpoint and its COM interfaces stay on this initialized thread.
        unsafe {
            let enumerator: IMMDeviceEnumerator =
                CoCreateInstance(&MMDeviceEnumerator, None, CLSCTX_INPROC_SERVER)
                    .map_err(platform)?;
            let microphone = enumerator
                .GetDefaultAudioEndpoint(eCapture, eCommunications)
                .map_err(capture_error)?;
            let speaker = enumerator
                .GetDefaultAudioEndpoint(eRender, eCommunications)
                .map_err(platform)?;
            let capture = client(&microphone, true)?;
            let playback = client(&speaker, false)?;
            // Newer Windows releases expose direct control of the driver AEC
            // reference. Windows 10 selects the reference through the APO.
            if let Ok(aec) = capture.GetService::<IAcousticEchoCancellationControl>()
                && let Ok(id) = speaker.GetId()
            {
                if let Err(error) = aec.SetEchoCancellationRenderEndpoint(PCWSTR(id.0)) {
                    tracing::debug!(%error, "using the default voice echo reference");
                }
                CoTaskMemFree(Some(id.0.cast()));
            }
            let devices = Self {
                input: capture.GetService().map_err(capture_error)?,
                output: playback.GetService().map_err(platform)?,
                capacity: playback.GetBufferSize().map_err(platform)?,
                capture,
                playback,
            };
            devices.playback.Start().map_err(platform)?;
            devices.capture.Start().map_err(capture_error)?;
            Ok(devices)
        }
    }

    fn pump(&self, capture: &mut Capture, speaker: &Speaker) -> windows::core::Result<()> {
        // SAFETY: The active WASAPI buffers use the initialized mono PCM16
        // format and are released once on this same thread.
        unsafe {
            while self.input.GetNextPacketSize()? != 0 {
                let (mut data, mut count, mut flags) = (ptr::null_mut(), 0, 0);
                self.input
                    .GetBuffer(&mut data, &mut count, &mut flags, None, None)?;
                if flags & AUDCLNT_BUFFERFLAGS_SILENT.0 as u32 != 0 {
                    capture.push(std::iter::repeat_n(0.0, count as usize), SAMPLE_RATE);
                } else if count != 0 {
                    let pcm = std::slice::from_raw_parts(data.cast::<i16>(), count as usize);
                    capture.push(
                        pcm.iter().map(|sample| f32::from(*sample) / 32768.0),
                        SAMPLE_RATE,
                    );
                }
                self.input.ReleaseBuffer(count)?;
            }
            let count = self
                .capacity
                .min(FRAME_SAMPLES as u32)
                .saturating_sub(self.playback.GetCurrentPadding()?);
            if count != 0 {
                let data = self.output.GetBuffer(count)?;
                let pcm = std::slice::from_raw_parts_mut(data.cast::<i16>(), count as usize);
                speaker.fill(pcm, |sample| (sample.clamp(-1.0, 1.0) * 32767.0) as i16);
                self.output.ReleaseBuffer(count, 0)?;
            }
        }
        Ok(())
    }
}
impl Drop for Devices {
    fn drop(&mut self) {
        // SAFETY: These interfaces remain on the thread which started them.
        unsafe {
            let _ = self.capture.Stop();
            let _ = self.playback.Stop();
        }
    }
}

fn client(endpoint: &IMMDevice, capture: bool) -> Result<IAudioClient2> {
    let error = if capture { capture_error } else { platform };
    // SAFETY: Properties and format live throughout the synchronous initialization.
    unsafe {
        let client: IAudioClient2 = endpoint
            .Activate(CLSCTX_INPROC_SERVER, None)
            .map_err(error)?;
        client
            .SetClientProperties(&AudioClientProperties {
                cbSize: std::mem::size_of::<AudioClientProperties>() as u32,
                eCategory: AudioCategory_Communications,
                ..Default::default()
            })
            .map_err(error)?;
        client
            .Initialize(
                AUDCLNT_SHAREMODE_SHARED,
                AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM | AUDCLNT_STREAMFLAGS_SRC_DEFAULT_QUALITY,
                400_000,
                0,
                &WAVEFORMATEX {
                    wFormatTag: WAVE_FORMAT_PCM as u16,
                    nChannels: 1,
                    nSamplesPerSec: SAMPLE_RATE,
                    nAvgBytesPerSec: SAMPLE_RATE * 2,
                    nBlockAlign: 2,
                    wBitsPerSample: 16,
                    cbSize: 0,
                },
                None,
            )
            .map_err(error)?;
        Ok(client)
    }
}
fn platform(error: windows::core::Error) -> Error {
    Error::Platform(error.to_string())
}
fn capture_error(error: windows::core::Error) -> Error {
    if error.code() == E_ACCESSDENIED {
        Error::MicrophonePermission
    } else {
        platform(error)
    }
}
