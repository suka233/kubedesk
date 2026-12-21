use super::{Error, FRAME_SAMPLES, Framer, Result, async_mpsc};
use std::{
    io::Read,
    process::{Child, Command, Stdio},
};

#[cfg(kd_alsa_trampolines)]
#[path = "alsa_loader.rs"]
mod alsa_loader;

pub(super) fn ensure_playback_available() -> Result<()> {
    #[cfg(kd_alsa_trampolines)]
    alsa_loader::ensure_loaded()?;
    Ok(())
}

pub(super) struct Session(Child);
impl Drop for Session {
    fn drop(&mut self) {
        let _ = self.0.kill();
        let _ = self.0.wait();
    }
}
pub(super) fn start(send: async_mpsc::Sender<Vec<f32>>) -> Result<Box<dyn std::any::Any>> {
    let mut framer = Framer::new(48_000, 2, send.clone());
    match kd_capture::OutputMonitor::start(move |samples| framer.push(samples)) {
        Ok(monitor) => {
            tracing::debug!("capturing the default PipeWire output monitor");
            Ok(Box::new(monitor))
        }
        Err(error) => {
            tracing::debug!(%error, "PipeWire output monitor unavailable, trying parec");
            Ok(Box::new(start_parec(send)?))
        }
    }
}

fn start_parec(send: async_mpsc::Sender<Vec<f32>>) -> Result<Session> {
    // The PulseAudio compatibility service in PipeWire supports the same monitor source.
    let mut child = Command::new("parec")
        .args([
            "--device=@DEFAULT_MONITOR@",
            "--format=float32le",
            "--rate=48000",
            "--channels=2",
            "--raw",
        ])
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()
        .map_err(|e| Error::Platform(format!("PulseAudio/PipeWire monitor needs parec: {e}")))?;
    let mut output = child.stdout.take().expect("piped capture output");
    let session = Session(child);
    std::thread::Builder::new()
        .name("audio-monitor".into())
        .spawn(move || {
            let mut bytes = [0u8; FRAME_SAMPLES * 4];
            while output.read_exact(&mut bytes).is_ok() {
                let pcm = bytes
                    .chunks_exact(4)
                    .map(|b| f32::from_le_bytes(b.try_into().expect("sample")))
                    .collect();
                if send.is_closed() {
                    break;
                }
                let _ = send.try_send(pcm);
            }
        })?;
    Ok(session)
}

#[cfg(test)]
mod tests {
    use crate::audio::{AudioBackend, FRAME_SAMPLES, NativeAudio};
    use std::time::Duration;

    #[tokio::test]
    #[ignore = "requires distinct left and right tones on the default output"]
    async fn output_monitor_captures_stereo_audio() {
        let mut capture = NativeAudio.capture().unwrap();
        tokio::time::timeout(Duration::from_secs(8), async {
            while let Some(samples) = capture.frames.recv().await {
                assert_eq!(samples.len(), FRAME_SAMPLES);
                assert!(samples.iter().all(|sample| sample.is_finite()));
                let mut energy = [0.0, 0.0];
                let mut difference = 0.0;
                for frame in samples.chunks_exact(2) {
                    energy[0] += frame[0].abs();
                    energy[1] += frame[1].abs();
                    difference += (frame[0] - frame[1]).abs();
                }
                if energy[0] > 1.0 && energy[1] > 1.0 && difference > 1.0 {
                    return;
                }
            }
            panic!("output monitor closed before capturing stereo samples");
        })
        .await
        .expect("output monitor did not capture both channels");
    }
}
