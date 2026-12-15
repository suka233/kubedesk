#[cfg(target_os = "macos")]
#[path = "../tests/support/mod.rs"]
mod support;

#[cfg(target_os = "macos")]
fn main() -> anyhow::Result<()> {
    use std::{ffi::OsStr, fs::File, io::Write};

    use anyhow::{Context, bail, ensure};
    use kd_codec::{CodecInfo, CodecKind, EncoderConfig, create_encoder_with_info};

    let mut args = std::env::args_os().skip(1);
    let kind = match args.next().as_deref().and_then(OsStr::to_str) {
        Some("h264") => CodecKind::H264,
        Some("hevc") => CodecKind::H265,
        _ => bail!("usage: record_videotoolbox <h264|hevc> <output> [--1080p60]"),
    };
    let path = args.next().context("output path required")?;
    let (width, height, frames, framerate, bitrate_kbps) = match args.next().as_deref() {
        None => (640, 360, 16, 30, 2_000),
        Some(flag) if flag == "--1080p60" => (1920, 1080, 720, 60, 24_000),
        Some(_) => bail!("expected --1080p60 after the output path"),
    };
    ensure!(args.next().is_none(), "unexpected extra arguments");
    let mut encoder = create_encoder_with_info(
        CodecInfo {
            kind,
            hardware: true,
        },
        EncoderConfig {
            width,
            height,
            framerate,
            bitrate_kbps,
            ..EncoderConfig::default()
        },
    )?;
    let mut output = File::create(path)?;
    for index in 0..frames {
        let mut screen = support::Screen::new(width, height, index);
        screen.pts = 1_000_000 + i64::from(index) * 1_000_000 / i64::from(framerate);
        let packets = encoder.encode(&screen.as_raw(), index == 0)?;
        let [packet] = packets.as_slice() else {
            bail!("frame {index}: expected one packet, got {}", packets.len());
        };
        ensure!(packet.pts == screen.pts, "frame {index}: PTS changed");
        ensure!(
            index != 0 || packet.keyframe,
            "first packet must be a keyframe"
        );
        // Each record contains the keyframe flag, i64 PTS, u32 size and Annex B data.
        output.write_all(&[u8::from(packet.keyframe)])?;
        output.write_all(&packet.pts.to_le_bytes())?;
        output.write_all(&u32::try_from(packet.data.len())?.to_le_bytes())?;
        output.write_all(&packet.data)?;
    }
    println!(
        "Recorded {frames} frames at {width}x{height}, {framerate} fps with hardware {kind:?}"
    );
    Ok(())
}

#[cfg(not(target_os = "macos"))]
fn main() -> anyhow::Result<()> {
    anyhow::bail!("VideoToolbox recording requires macOS")
}
