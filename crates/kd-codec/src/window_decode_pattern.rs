use anyhow::{Result, ensure};

use crate::EncodedPacket;

// A window-sized picture with even dimensions that are not both block aligned.
pub(crate) const SIZE: (u32, u32) = (1108, 680);
const FRAMES: usize = 24;
const TILE: [u8; 4] = [48, 160, 232, 255];
const BACKGROUND: [u8; 4] = [32, 32, 32, 255];

fn tile_center(index: usize) -> (usize, usize) {
    (96 + (index % 6) * 180, 80 + (index / 6) * 160)
}

fn pts(index: usize) -> i64 {
    1_000_000 + index as i64 * 1_000_000 / 60
}

pub(crate) fn verify_pixels(bgra: &[u8], index: usize) -> Result<([u8; 4], [u8; 4])> {
    let (width, height) = (SIZE.0 as usize, SIZE.1 as usize);
    ensure!(
        bgra.len() == width * height * 4,
        "incorrect BGRA byte count"
    );
    let pixel = |(x, y): (usize, usize)| {
        let start = (y * width + x) * 4;
        <[u8; 4]>::try_from(&bgra[start..start + 4]).expect("one BGRA pixel")
    };
    let tile = pixel(tile_center(index));
    let background = pixel(tile_center((index + FRAMES - 1) % FRAMES));
    let matches = |actual: [u8; 4], expected: [u8; 4]| {
        actual[3] == 255
            && actual[..3]
                .iter()
                .zip(expected)
                .all(|(&value, expected)| value.abs_diff(expected) <= 32)
    };
    ensure!(
        matches(tile, TILE) && matches(background, BACKGROUND),
        "frame {index}: expected tile {TILE:?} and background {BACKGROUND:?}, got {tile:?} and {background:?}"
    );
    Ok((tile, background))
}

pub(crate) fn packets(mut data: &[u8]) -> Result<Vec<EncodedPacket>> {
    let mut packets = Vec::with_capacity(FRAMES);
    // Each record contains a little-endian packet length and one Annex B access unit.
    for index in 0..FRAMES {
        let (length, remaining) = data
            .split_first_chunk::<4>()
            .expect("fixture packet length");
        let length = u32::from_le_bytes(*length) as usize;
        let (packet, remaining) = remaining.split_at_checked(length).expect("fixture packet");
        packets.push(EncodedPacket {
            data: packet.to_vec(),
            keyframe: index == 0,
            pts: pts(index),
        });
        data = remaining;
    }
    ensure!(data.is_empty(), "trailing window fixture data");
    Ok(packets)
}

#[cfg(target_os = "macos")]
#[test]
#[ignore = "records synthetic window pictures with hardware VideoToolbox"]
fn write_window_video_fixtures() -> Result<()> {
    use anyhow::Context;
    use std::{fs, path::PathBuf};

    use crate::{
        CodecInfo, CodecKind, EncoderConfig, PixelFormat, Plane, RawFrame,
        create_decoder_with_info, create_encoder_with_info, i420_to_bgra,
    };

    let directory = PathBuf::from(
        std::env::var_os("KD_WINDOW_FIXTURE_DIR").context("set KD_WINDOW_FIXTURE_DIR")?,
    );
    let (width, height) = SIZE;
    for (kind, name) in [
        (CodecKind::H264, "window-h264.bin"),
        (CodecKind::H265, "window-hevc.bin"),
    ] {
        let info = CodecInfo {
            kind,
            hardware: true,
        };
        let mut encoder = create_encoder_with_info(
            info,
            EncoderConfig {
                width,
                height,
                framerate: 60,
                text_content: true,
                ..EncoderConfig::default()
            },
        )?;
        let mut fixture = Vec::new();
        let stride = width as usize * 4;
        for index in 0..FRAMES {
            let mut bgra = BACKGROUND.repeat(width as usize * height as usize);
            let (x, y) = tile_center(index);
            for row in bgra.chunks_exact_mut(stride).skip(y - 48).take(96) {
                for pixel in row[(x - 48) * 4..(x + 48) * 4].chunks_exact_mut(4) {
                    pixel.copy_from_slice(&TILE);
                }
            }
            let raw = RawFrame {
                width,
                height,
                format: PixelFormat::Bgra,
                pts: pts(index),
                planes: [
                    Plane {
                        data: &bgra,
                        stride,
                    },
                    Plane::default(),
                    Plane::default(),
                ],
            };
            let packets = encoder.encode(&raw, index == 0)?;
            let [packet] = packets.as_slice() else {
                anyhow::bail!("{kind:?} frame {index}: expected one packet");
            };
            ensure!(packet.pts == raw.pts && packet.keyframe == (index == 0));
            fixture.extend_from_slice(&u32::try_from(packet.data.len())?.to_le_bytes());
            fixture.extend_from_slice(&packet.data);
        }
        drop(encoder);
        let mut decoder = create_decoder_with_info(info)?;
        for (index, packet) in packets(&fixture)?.iter().enumerate() {
            let frame = decoder
                .decode(packet)?
                .context("expected one decoded picture")?;
            ensure!((frame.width, frame.height, frame.pts) == (width, height, packet.pts));
            verify_pixels(&i420_to_bgra(&frame.as_raw())?, index)?;
        }
        fs::write(directory.join(name), &fixture)?;
        println!(
            "{kind:?}: verified {FRAMES} pictures and wrote {} bytes",
            fixture.len()
        );
    }
    Ok(())
}
