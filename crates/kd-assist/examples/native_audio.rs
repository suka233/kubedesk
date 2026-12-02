//! Local native-device smoke check. It plays only silence and never changes permissions.
use kd_assist::audio::{AudioBackend, FRAME_SAMPLES, NativeAudio};
fn main() -> Result<(), Box<dyn std::error::Error>> {
    println!("libopus={}", opus::version());
    if std::env::args().any(|arg| arg == "--version-only") {
        return Ok(());
    }
    tokio::runtime::Builder::new_current_thread().enable_all().build()?.block_on(async {
        let output = NativeAudio.playback()?;
        output.push(&vec![0.0; FRAME_SAMPLES])?;
        println!("native silent playback opened");
        if std::env::args().any(|arg| arg == "--playback-only") {
            tokio::time::sleep(std::time::Duration::from_millis(100)).await;
            return Ok(());
        }
        let mut capture = NativeAudio.capture()?;
        let mut frames = 0; let mut nonzero = 0;
        let deadline = tokio::time::sleep(std::time::Duration::from_secs(2)); tokio::pin!(deadline);
        loop { tokio::select! {
            _ = &mut deadline => break,
            frame = capture.frames.recv() => {
                let frame = frame.ok_or(kd_assist::Error::Unsupported("audio capture ended"))?;
                frames += 1; nonzero += frame.iter().filter(|x| x.abs() > 0.0001).count();
            }
        }}
        println!("native capture frames={frames}, nonzero_samples={nonzero}; silent playback opened");
        if frames == 0 { return Err(kd_assist::Error::Unsupported("no audio frames captured")); }
        Ok::<_, kd_assist::Error>(())
    })?;
    Ok(())
}
