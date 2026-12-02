use super::{Error, FRAME_SAMPLES, Result, async_mpsc};
use std::{
    io::Read,
    process::{Child, Command, Stdio},
};

pub(super) struct Session(Child);
impl Drop for Session {
    fn drop(&mut self) {
        let _ = self.0.kill();
        let _ = self.0.wait();
    }
}
pub(super) fn start(send: async_mpsc::Sender<Vec<f32>>) -> Result<Session> {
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
    Ok(Session(child))
}
