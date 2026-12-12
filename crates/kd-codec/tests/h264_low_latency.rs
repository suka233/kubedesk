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
    for (index, packet) in h264_packets()?.into_iter().enumerate() {
        let pts = packet.pts;
        let frame = decoder
            .decode(&packet)
            .with_context(|| format!("{info:?} packet {index} at PTS {pts}"))?
            .with_context(|| format!("{info:?} packet {index} at PTS {pts} returned no frame"))?;
        assert_eq!(frame.pts, pts, "{info:?} packet {index}");
    }
    Ok(())
}

#[cfg(target_os = "macos")]
#[test]
fn videotoolbox_retains_native_output_across_later_packets() -> Result<()> {
    use kd_codec::{DecodeTarget, DecoderOutput, create_presentation_decoder};
    let info = CodecInfo {
        kind: CodecKind::H264,
        hardware: true,
    };
    if !available_decoders().contains(&info) {
        println!("SKIP: {info:?} decoder is unavailable on this machine");
        return Ok(());
    }
    let mut decoder = create_presentation_decoder(info, DecodeTarget::Macos)?;
    let mut kept = None;
    for packet in h264_packets()? {
        let frame = decoder
            .decode_for_presentation(&packet)?
            .context("native decoded output")?;
        assert_eq!(frame.geometry().2, packet.pts);
        let DecoderOutput::Native(frame) = frame else {
            anyhow::bail!("expected native BGRA output");
        };
        if kept.is_none() {
            kept = Some((frame.read_bgra()?, frame));
        }
    }
    drop(decoder);
    let (bgra, kept) = kept.context("retained first frame")?;
    assert_eq!(bgra, kept.read_bgra()?);
    assert_eq!(bgra.len(), kept.width as usize * kept.height as usize * 4);
    assert_eq!(kept.read_i420()?.pts, kept.pts);
    Ok(())
}

fn h264_packets() -> Result<Vec<EncodedPacket>> {
    let fixture = include_bytes!("fixtures/screen-h264.bin");
    let mut source = Cursor::new(fixture);
    let mut packets = Vec::new();
    while source.position() < fixture.len() as u64 {
        let mut header = [0; 13];
        source.read_exact(&mut header)?;
        let keyframe = header[0] != 0;
        let pts = i64::from_le_bytes(header[1..9].try_into()?);
        let size = u32::from_le_bytes(header[9..13].try_into()?) as usize;
        let mut data = vec![0; size];
        source.read_exact(&mut data)?;
        packets.push(EncodedPacket {
            data,
            keyframe,
            pts,
        });
    }
    assert_eq!(packets.len(), 16);
    Ok(packets)
}
