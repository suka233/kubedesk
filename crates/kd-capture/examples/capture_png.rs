//! Saves one PNG per display, then measures delivered frames for three seconds.

use anyhow::{Context, Result, bail};
use kd_capture::{
    CaptureOptions, PermissionStatus, PixelFormat, default_capturer, default_cursor_source,
    permission_status,
};
use std::{
    fs::File,
    io::BufWriter,
    path::PathBuf,
    time::{Duration, Instant},
};

#[tokio::main(flavor = "current_thread")]
async fn main() -> Result<()> {
    let mut output = PathBuf::from("target/capture-png");
    let mut format = PixelFormat::Bgra;
    for argument in std::env::args().skip(1) {
        match argument.as_str() {
            "--nv12" => format = PixelFormat::Nv12,
            "--i420" => format = PixelFormat::I420,
            _ if argument.starts_with('-') => bail!("unknown option: {argument}"),
            _ => output = argument.into(),
        }
    }
    let mut capturer = default_capturer()?;
    let displays = capturer.displays()?;
    println!("screen recording permission: {:?}", permission_status());
    for display in &displays {
        println!(
            "{}: {} ({}x{}, scale {}, pixels {:?}, points {:?}, primary {})",
            display.id,
            display.name,
            display.width,
            display.height,
            display.scale_factor,
            display.position_pixels,
            display.position_points,
            display.is_primary
        );
    }
    if permission_status() != PermissionStatus::Granted {
        bail!(
            "screen recording permission denied; grant Screen Recording to the terminal or application in System Settings, then relaunch it"
        );
    }
    if displays.is_empty() {
        bail!("no active displays in this desktop session");
    }
    let cursor = default_cursor_source()?
        .poll()
        .context("reading current system cursor")?;
    println!(
        "cursor: {}x{}, hotspot {:?}, id {}, visible {}, pixels {:?}",
        cursor.shape.width,
        cursor.shape.height,
        cursor.shape.hotspot,
        cursor.shape.id,
        cursor.visible,
        cursor.position_pixels
    );
    std::fs::create_dir_all(&output)?;
    for (index, display) in displays.iter().enumerate() {
        let started = Instant::now();
        let mut frames = capturer
            .start(
                &display.id,
                CaptureOptions {
                    preferred_format: format,
                    ..Default::default()
                },
            )
            .with_context(|| format!("starting capture for {}", display.name))?;
        let frame = tokio::time::timeout(Duration::from_secs(10), frames.recv())
            .await
            .context("waiting for first screen frame timed out")?
            .context("capture stopped before the first frame")?;
        let first_frame_time = started.elapsed();
        frame.validate()?;
        if (frame.width, frame.height) != (display.width, display.height) {
            bail!(
                "frame dimensions {}x{} differ from display {}x{}",
                frame.width,
                frame.height,
                display.width,
                display.height
            );
        }
        let path = output.join(format!("display-{index}.png"));
        let mut encoder = png::Encoder::new(
            BufWriter::new(File::create(&path)?),
            frame.width,
            frame.height,
        );
        encoder.set_color(png::ColorType::Rgba);
        encoder.set_depth(png::BitDepth::Eight);
        encoder.set_compression(png::Compression::Fast);
        let mut writer = encoder.write_header()?;
        writer.write_image_data(&frame.to_rgba()?)?;
        writer.finish()?;
        let measured = Instant::now();
        let deadline = tokio::time::Instant::now() + Duration::from_secs(3);
        let mut count = 0;
        loop {
            match tokio::time::timeout_at(deadline, frames.recv()).await {
                Ok(Some(_)) => count += 1,
                Ok(None) => bail!("capture stopped while measuring frame rate"),
                Err(_) => break,
            }
        }
        let elapsed = measured.elapsed();
        capturer.stop()?;
        println!(
            "{}: saved {}, {:?}, first frame {:.2} ms, {} frames in {:.3} s, {:.2} delivered fps",
            display.name,
            path.display(),
            frame.format,
            first_frame_time.as_secs_f64() * 1000.0,
            count,
            elapsed.as_secs_f64(),
            f64::from(count) / elapsed.as_secs_f64()
        );
    }
    Ok(())
}
