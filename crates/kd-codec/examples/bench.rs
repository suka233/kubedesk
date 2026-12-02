use std::time::{Duration, Instant};

use anyhow::{Result, ensure};
use kd_codec::{
    CodecKind, EncoderConfig, available_decoders, available_encoders, create_decoder_with_info,
    create_encoder_with_info, to_i420,
};

#[path = "../tests/support/av1.rs"]
mod av1;
#[path = "../tests/support/mod.rs"]
mod support;

fn main() -> Result<()> {
    const FRAMES: u32 = 300;
    let encoders = available_encoders();
    let decoders = available_decoders();
    eprintln!("encoders: {encoders:?}\ndecoders: {decoders:?}");
    for kind in [
        CodecKind::Av1,
        CodecKind::H265,
        CodecKind::H264,
        CodecKind::Vp9,
        CodecKind::Vp8,
    ] {
        if !encoders.iter().any(|info| info.kind == kind) {
            eprintln!("SKIP {kind:?} roundtrip: no usable encoder");
        }
    }
    println!(
        "codec,encoder_hardware,decoder_hardware,mode,width,height,frames,configured_threads,kbps,encode_ms,decode_ms,bytes_per_packet"
    );
    for (width, height, bitrate_kbps) in [(1920, 1080, 4000), (2560, 1440, 8000)] {
        for &info in &encoders {
            let kind = info.kind;
            let Some(&decoder_info) = decoders
                .iter()
                .filter(|decoder| decoder.kind == kind)
                .max_by_key(|decoder| decoder.hardware)
            else {
                eprintln!("SKIP {info:?}: no usable decoder");
                continue;
            };
            let config = EncoderConfig {
                width,
                height,
                bitrate_kbps,
                ..EncoderConfig::default()
            };
            let threads = config.threads;
            let mut encoder = create_encoder_with_info(info, config)?;
            let mut decoder = create_decoder_with_info(decoder_info)?;
            let mut encode_time = Duration::ZERO;
            let mut decode_time = Duration::ZERO;
            let mut total_bytes = 0usize;
            let mut packet_count = 0usize;
            for index in 0..FRAMES {
                let screen = support::Screen::new(width, height, index);
                // Measure codec calls, excluding generation and BGRA conversion.
                let frame = to_i420(&screen.as_raw())?;
                let started = Instant::now();
                let packets = encoder.encode(&frame.as_raw(), false)?;
                encode_time += started.elapsed();
                ensure!(packets.len() == 1, "expected one packet per realtime frame");
                for packet in packets {
                    total_bytes += packet.data.len();
                    packet_count += 1;
                    let started = Instant::now();
                    let decoded = decoder.decode(&packet)?;
                    decode_time += started.elapsed();
                    ensure!(decoded.is_some(), "expected one decoded frame per packet");
                }
            }
            println!(
                "{kind:?},{},{},roundtrip,{width},{height},{FRAMES},{threads},{bitrate_kbps},{:.3},{:.3},{:.1}",
                info.hardware,
                decoder_info.hardware,
                encode_time.as_secs_f64() * 1000.0 / f64::from(FRAMES),
                decode_time.as_secs_f64() * 1000.0 / packet_count as f64,
                total_bytes as f64 / packet_count as f64
            );
        }
    }
    for info in decoders
        .into_iter()
        .filter(|info| info.kind == CodecKind::Av1)
    {
        let mut decoder = create_decoder_with_info(info)?;
        let fixture = av1::packets();
        let mut duration = Duration::ZERO;
        let mut total_bytes = 0;
        for index in 0..FRAMES {
            let mut packet = fixture[index as usize % fixture.len()].clone();
            packet.pts = i64::from(index) * 1_000_000 / 30;
            total_bytes += packet.data.len();
            let start = Instant::now();
            let frame = decoder.decode(&packet)?;
            duration += start.elapsed();
            ensure!(frame.is_some(), "expected one AV1 display frame");
        }
        println!(
            "Av1,,{},fixture_decode,64,64,{FRAMES},{},0,,{:.3},{:.1}",
            info.hardware,
            EncoderConfig::default().threads,
            duration.as_secs_f64() * 1000.0 / f64::from(FRAMES),
            total_bytes as f64 / f64::from(FRAMES)
        );
    }
    Ok(())
}
