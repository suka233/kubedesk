#![cfg(all(feature = "platform", any(target_os = "macos", target_os = "windows")))]

use std::io::{Cursor, Read};

use anyhow::{Context, Result};
use kd_codec::{CodecInfo, CodecKind, EncodedPacket, available_decoders, create_decoder_with_info};

#[test]
fn h264_packet_outputs_its_own_pts() -> Result<()> {
    let info = CodecInfo {
        kind: CodecKind::H264,
        // Exercise the Windows system software transform and Mac hardware decoder.
        hardware: cfg!(target_os = "macos"),
    };
    // VideoToolbox is disabled inside macOS virtual machines.
    if cfg!(target_os = "macos") && !available_decoders().contains(&info) {
        println!("SKIP: {info:?} decoder is unavailable on this machine");
        return Ok(());
    }
    let mut decoder = create_decoder_with_info(info)?;
    let fixture = include_bytes!("fixtures/screen-h264.bin");
    let mut source = Cursor::new(fixture);
    let mut count = 0;
    while source.position() < fixture.len() as u64 {
        let mut header = [0; 13];
        source.read_exact(&mut header)?;
        let keyframe = header[0] != 0;
        let pts = i64::from_le_bytes(header[1..9].try_into()?);
        let size = u32::from_le_bytes(header[9..13].try_into()?) as usize;
        let mut data = vec![0; size];
        source.read_exact(&mut data)?;
        let frame = decoder
            .decode(&EncodedPacket {
                data,
                keyframe,
                pts,
            })
            .with_context(|| format!("{info:?} packet {count} at PTS {pts}"))?
            .with_context(|| format!("{info:?} packet {count} at PTS {pts} returned no frame"))?;
        assert_eq!(frame.pts, pts, "{info:?} packet {count}");
        count += 1;
    }
    assert_eq!(count, 16);
    Ok(())
}
