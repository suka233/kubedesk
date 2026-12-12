use kd_codec::{
    CodecInfo, CodecKind, DecodedFrame, EncodedPacket, EncoderConfig, Error, available_decoders,
    available_encoders, create_decoder, create_decoder_with_info, create_encoder,
    create_encoder_with_info, preferred_codec, to_i420,
};

#[path = "support/av1.rs"]
mod av1;
mod support;

fn psnr(left: &DecodedFrame, right: &DecodedFrame) -> f64 {
    assert_eq!((left.width, left.height), (right.width, right.height));
    let (sum, count) = left
        .planes
        .iter()
        .flatten()
        .zip(right.planes.iter().flatten())
        .fold((0u64, 0u64), |(sum, count), (&a, &b)| {
            (sum + u64::from(a.abs_diff(b)).pow(2), count + 1)
        });
    if sum == 0 {
        f64::INFINITY
    } else {
        10.0 * (255.0f64.powi(2) * count as f64 / sum as f64).log10()
    }
}

#[test]
fn negotiation_preference_and_no_software_av1_encoder() {
    let info = |kind, hardware| CodecInfo { kind, hardware };
    let mut send = vec![
        info(CodecKind::Vp8, false),
        info(CodecKind::H264, false),
        info(CodecKind::Vp9, false),
        info(CodecKind::H264, true),
        info(CodecKind::H265, true),
        info(CodecKind::Av1, true),
    ];
    let receive = send.clone();
    for expected in [
        CodecKind::Av1,
        CodecKind::H265,
        CodecKind::H264,
        CodecKind::Vp9,
        CodecKind::H264,
        CodecKind::Vp8,
    ] {
        assert_eq!(preferred_codec(&send, &receive), Some(expected));
        send.pop();
    }
    assert_eq!(preferred_codec(&[], &receive), None);
    assert_eq!(preferred_codec(&receive, &[]), None);
    assert_eq!(
        preferred_codec(&[info(CodecKind::Av1, false)], &receive),
        None
    );
    assert!(matches!(
        create_encoder_with_info(info(CodecKind::Av1, false), EncoderConfig::default()),
        Err(Error::UnsupportedCodec(CodecKind::Av1))
    ));
    // A software AV1 receiver may pair with a hardware AV1 sender.
    assert_eq!(
        preferred_codec(
            &[info(CodecKind::Av1, true)],
            &[info(CodecKind::Av1, false)]
        ),
        Some(CodecKind::Av1)
    );
}

#[test]
fn capabilities_and_unavailable_backends() -> kd_codec::Result<()> {
    let encoders = available_encoders();
    let decoders = available_decoders();
    println!("encoders: {encoders:?}\ndecoders: {decoders:?}");
    for kind in [CodecKind::Av1, CodecKind::H264, CodecKind::H265] {
        if !encoders.iter().any(|info| info.kind == kind) {
            println!("SKIP {kind:?} encoder: no usable backend on this machine");
            assert!(
                matches!(create_encoder(kind, EncoderConfig::default()), Err(Error::UnsupportedCodec(found)) if found == kind)
            );
        }
        if !decoders.iter().any(|info| info.kind == kind) {
            println!("SKIP {kind:?} decoder: no usable backend on this machine");
            assert!(
                matches!(create_decoder(kind), Err(Error::UnsupportedCodec(found)) if found == kind)
            );
        }
    }
    for info in decoders {
        create_decoder_with_info(info)?;
    }
    Ok(())
}

#[test]
fn native_roundtrips_keyframes_and_framerate() -> kd_codec::Result<()> {
    #[cfg(all(target_os = "windows", feature = "platform"))]
    windows_logs::init();
    let decoders = available_decoders();
    let encoders = available_encoders();
    for kind in [CodecKind::H264, CodecKind::H265, CodecKind::Av1] {
        if !encoders.iter().any(|info| info.kind == kind) {
            println!("SKIP {kind:?} roundtrip: encoder unavailable");
        }
    }
    for info in encoders.into_iter().filter(|info| {
        matches!(
            info.kind,
            CodecKind::H264 | CodecKind::H265 | CodecKind::Av1
        )
    }) {
        let receivers: Vec<_> = decoders
            .iter()
            .filter(|decoder| decoder.kind == info.kind)
            .collect();
        if receivers.is_empty() {
            println!("SKIP {info:?} roundtrip: decoder unavailable");
            continue;
        }
        for &&receiver in &receivers {
            let mut encoder = create_encoder_with_info(
                info,
                EncoderConfig {
                    width: 640,
                    height: 360,
                    keyframe_interval: 5,
                    ..EncoderConfig::default()
                },
            )?;
            let mut decoder = create_decoder_with_info(receiver)?;
            let mut minimum = f64::INFINITY;
            let mut keys = Vec::new();
            for index in 0..30 {
                let mut screen = support::Screen::new(640, 360, index);
                if index >= 5 {
                    screen.pts =
                        1_000_000 + 5 * 1_000_000 / 30 + i64::from(index - 5) * 1_000_000 / 60;
                }
                if index == 3 {
                    encoder.request_keyframe();
                }
                if index == 5 {
                    encoder.set_framerate(60)?;
                }
                if index == 3 {
                    let mut invalid = screen.as_raw();
                    invalid.planes[0].data = &[];
                    assert!(encoder.encode(&invalid, false).is_err());
                }
                let packets = encoder.encode(&screen.as_raw(), index == 7)?;
                assert_eq!(packets.len(), 1, "{info:?}: realtime output");
                let packet = &packets[0];
                assert_eq!(packet.pts, screen.pts);
                let frame = decoder.decode(packet)?.expect("visible native frame");
                assert_eq!(frame.pts, packet.pts);
                minimum = minimum.min(psnr(&to_i420(&screen.as_raw())?, &frame));
                if [0, 3, 7].contains(&index) {
                    assert!(packet.keyframe, "{info:?}: frame {index}");
                }
                if packet.keyframe {
                    keys.push(index);
                    let mut independent = create_decoder_with_info(receiver)?;
                    let fresh = independent.decode(packet)?.expect("independent keyframe");
                    assert_eq!((fresh.width, fresh.height), (640, 360));
                    if index == 7 && info.kind != CodecKind::Av1 {
                        for data in [vec![], vec![0xff], vec![0, 0, 1, 0x65, 0xff]] {
                            let malformed = EncodedPacket {
                                data,
                                keyframe: false,
                                pts: packet.pts,
                            };
                            // A system decoder may conceal a damaged access unit.
                            if let Ok(Some(output)) = independent.decode(&malformed) {
                                assert_eq!((output.width, output.height), (640, 360));
                            }
                        }
                        assert!(
                            independent.decode(packet)?.is_some(),
                            "recovery at a fresh keyframe"
                        );
                    }
                }
            }
            assert!(
                keys.windows(2).all(|pair| pair[1] - pair[0] <= 5),
                "{keys:?}"
            );
            println!("{info:?} -> {receiver:?}: min I420 PSNR {minimum:.2} dB, keyframes {keys:?}");
            assert!(minimum > 30.0, "{info:?}: {minimum:.2} dB");
            assert!(encoder.set_bitrate(0).is_err());
            assert!(encoder.set_framerate(0).is_err());
        }
    }
    Ok(())
}

#[cfg(all(target_os = "windows", feature = "platform"))]
#[test]
fn windows_preferred_h264_starts_consecutive_streams() -> kd_codec::Result<()> {
    windows_logs::init();
    if !available_encoders()
        .iter()
        .any(|info| info.kind == CodecKind::H264)
    {
        println!("SKIP H.264 startup: encoder unavailable");
        return Ok(());
    }
    for bitrate_kbps in [8000, 30000] {
        let mut encoder = create_encoder(
            CodecKind::H264,
            EncoderConfig {
                width: 640,
                height: 360,
                framerate: 60,
                bitrate_kbps,
                ..EncoderConfig::default()
            },
        )?;
        let screen = support::Screen::new(640, 360, 0);
        let packets = encoder.encode(&screen.as_raw(), false)?;
        assert_eq!(packets.len(), 1, "{bitrate_kbps} kbps");
        assert!(packets[0].keyframe);
        assert_eq!(packets[0].pts, screen.pts);
    }
    Ok(())
}

#[cfg(all(target_os = "windows", feature = "platform"))]
#[test]
fn windows_software_h264_decodes_fresh_keyframe_and_delta() -> kd_codec::Result<()> {
    use std::{
        hint::spin_loop,
        sync::{
            atomic::{AtomicBool, Ordering},
            mpsc,
        },
        thread,
    };

    struct StopLoad<'a>(&'a AtomicBool);

    impl Drop for StopLoad<'_> {
        fn drop(&mut self) {
            self.0.store(true, Ordering::Relaxed);
        }
    }

    windows_logs::init();
    let info = CodecInfo {
        kind: CodecKind::H264,
        hardware: false,
    };
    let mut encoder = create_encoder_with_info(
        info,
        EncoderConfig {
            width: 640,
            height: 360,
            keyframe_interval: 30,
            ..EncoderConfig::default()
        },
    )?;
    for index in 0..3 {
        encoder.encode(&support::Screen::new(640, 360, index).as_raw(), false)?;
    }

    let mut decoder = create_decoder_with_info(info)?;
    for (index, keyframe) in [(3, true), (4, false)] {
        let screen = support::Screen::new(640, 360, index);
        let packets = encoder.encode(&screen.as_raw(), keyframe)?;
        assert_eq!(packets.len(), 1, "frame {index}");
        let packet = &packets[0];
        assert_eq!(packet.keyframe, keyframe, "frame {index}");
        let frame = decoder
            .decode(packet)?
            .unwrap_or_else(|| panic!("frame {index} must be visible on its first decode"));
        assert_eq!(frame.pts, screen.pts, "frame {index}");
        let expected = to_i420(&screen.as_raw())?;
        let quality = psnr(&expected, &frame);
        assert!(quality > 30.0, "frame {index}: {quality:.2} dB");

        if keyframe {
            let workers = thread::available_parallelism()
                .expect("available parallelism")
                .get();
            let stop = AtomicBool::new(false);
            thread::scope(|scope| -> kd_codec::Result<()> {
                let _stop_load = StopLoad(&stop);
                let (ready, started) = mpsc::channel();
                for _ in 0..workers {
                    let ready = ready.clone();
                    let stop = &stop;
                    scope.spawn(move || {
                        let _ = ready.send(());
                        while !stop.load(Ordering::Relaxed) {
                            spin_loop();
                        }
                    });
                }
                drop(ready);
                for _ in 0..workers {
                    started.recv().expect("CPU load thread started");
                }

                for attempt in 1..=20 {
                    let mut fresh = create_decoder_with_info(info)?;
                    let frame = fresh.decode(packet)?.unwrap_or_else(|| {
                        panic!("attempt {attempt}: keyframe must be visible on its first decode")
                    });
                    assert_eq!((frame.width, frame.height), (640, 360), "attempt {attempt}");
                    assert_eq!(frame.pts, screen.pts, "attempt {attempt}");
                    let quality = psnr(&expected, &frame);
                    assert!(quality > 30.0, "attempt {attempt}: {quality:.2} dB");
                }
                Ok(())
            })?;
        }
    }
    Ok(())
}

#[cfg(all(target_os = "windows", feature = "platform"))]
mod windows_logs {
    use std::{
        fmt::{Debug, Write},
        sync::Once,
    };
    use tracing::{
        Event, Level, Metadata, Subscriber,
        field::Field,
        span::{Attributes, Id, Record},
    };

    pub(super) fn init() {
        static INIT: Once = Once::new();
        // Encoder configuration and decoder diagnostics come from the worker thread.
        INIT.call_once(|| {
            let _ = tracing::subscriber::set_global_default(CodecLogs);
        });
    }

    struct CodecLogs;

    impl Subscriber for CodecLogs {
        fn enabled(&self, metadata: &Metadata<'_>) -> bool {
            // The Windows backend is compiled as `kd_codec::platform`.
            !metadata.is_span()
                && *metadata.level() <= Level::INFO
                && metadata.target().starts_with("kd_codec")
        }

        fn event(&self, event: &Event<'_>) {
            let mut line = format!("{} {}", event.metadata().level(), event.metadata().target());
            event.record(&mut |field: &Field, value: &dyn Debug| {
                let _ = write!(line, " {}={value:?}", field.name());
            });
            eprintln!("{line}");
        }

        fn new_span(&self, _: &Attributes<'_>) -> Id {
            Id::from_u64(1)
        }

        fn record(&self, _: &Id, _: &Record<'_>) {}
        fn record_follows_from(&self, _: &Id, _: &Id) {}
        fn enter(&self, _: &Id) {}
        fn exit(&self, _: &Id) {}
    }
}

fn texture(index: u32) -> kd_codec::Result<DecodedFrame> {
    let mut frame = DecodedFrame::new(640, 360, i64::from(index) * 1_000_000 / 30)?;
    for y in 0..360usize {
        for x in 0..640usize {
            let mut seed = (y as u32 / 16).wrapping_mul(0x9e3779b9)
                ^ (x as u32 / 16).wrapping_mul(0x85ebca6b)
                ^ (index % 60).wrapping_mul(0xc2b2ae35);
            seed ^= seed >> 16;
            seed = seed.wrapping_mul(0x7feb352d);
            seed ^= seed >> 15;
            frame.planes[0][y * 640 + x] = 16 + (seed % 220) as u8;
        }
    }
    frame.planes[1].fill(128);
    frame.planes[2].fill(128);
    Ok(frame)
}

#[test]
fn native_bitrate_changes_affect_output() -> kd_codec::Result<()> {
    #[cfg(all(target_os = "windows", feature = "platform"))]
    windows_logs::init();
    for info in available_encoders().into_iter().filter(|info| {
        matches!(
            info.kind,
            CodecKind::H264 | CodecKind::H265 | CodecKind::Av1
        )
    }) {
        let initial_kbps = 150;
        let config = EncoderConfig {
            width: 640,
            height: 360,
            bitrate_kbps: initial_kbps,
            keyframe_interval: 1000,
            ..EncoderConfig::default()
        };
        let initial_bytes_per_frame =
            f64::from(initial_kbps) * 1000.0 / (f64::from(config.framerate) * 8.0);
        let mut encoder = create_encoder_with_info(info, config)?;
        let mut averages = Vec::new();
        for (phase, bitrate) in [initial_kbps, 2400, initial_kbps].into_iter().enumerate() {
            if phase != 0 {
                encoder.set_bitrate(bitrate)?;
            }
            let mut bytes = 0;
            let mut dropped = 0;
            for step in 0..120 {
                let frame = texture(phase as u32 * 120 + step)?;
                let (packets, stages) = encoder.encode_timed(&frame.as_raw(), false)?;
                assert!(packets.len() <= 1);
                if cfg!(any(
                    target_os = "windows",
                    target_os = "macos",
                    target_os = "ios"
                )) {
                    assert_eq!(
                        stages.is_some(),
                        packets.iter().any(|packet| packet.pts == frame.pts)
                    );
                }
                if phase == 0
                    && step == 0
                    && let Some(stages) = stages
                {
                    println!("{info:?}: first encode stages {stages:?}");
                }
                if step >= 60 {
                    bytes += packets
                        .iter()
                        .map(|packet| packet.data.len())
                        .sum::<usize>();
                    dropped += usize::from(packets.is_empty());
                }
            }
            assert!(bytes > 0, "{info:?}: no output at {bitrate} kbps");
            println!("{info:?}: {bitrate} kbps, {dropped}/60 frames dropped during measurement");
            averages.push(bytes as f64 / 60.0);
        }
        println!("{info:?}: 150 -> 2400 -> 150 kbps: {averages:?} bytes/frame");
        assert!(averages[1] > averages[0] * 1.5, "{info:?}: {averages:?}");
        assert!(averages[2] < averages[1] * 0.7, "{info:?}: {averages:?}");
        if cfg!(target_os = "windows") && info.kind == CodecKind::H264 && !info.hardware {
            // The two-second estimate can include one extra large packet.
            assert!(
                averages[0].max(averages[2]) <= initial_bytes_per_frame * 1.5,
                "{info:?}: {initial_kbps} kbps target, {averages:?} bytes/frame"
            );
        }
    }
    Ok(())
}

#[test]
fn av1_fixture_decodes_with_each_available_backend() -> kd_codec::Result<()> {
    let decoders: Vec<_> = available_decoders()
        .into_iter()
        .filter(|info| info.kind == CodecKind::Av1)
        .collect();
    if decoders.is_empty() {
        println!("SKIP AV1 fixture: neither hardware decoder nor dav1d linked");
    }
    for info in decoders {
        let mut decoder = create_decoder_with_info(info)?;
        let mut minimum = f64::INFINITY;
        for (index, packet) in av1::packets().iter().enumerate() {
            let output = decoder.decode(packet)?.expect("visible AV1 frame");
            assert_eq!(output.pts, packet.pts);
            minimum = minimum.min(psnr(&av1::frame(index as u32), &output));
        }
        println!("{info:?}: AV1 synthetic fixture min PSNR {minimum:.2} dB");
        assert!(minimum > 40.0, "{minimum:.2} dB");
        for data in [Vec::new(), vec![0xff], vec![0xff; 64]] {
            assert!(
                decoder
                    .decode(&EncodedPacket {
                        data,
                        keyframe: true,
                        pts: 0
                    })
                    .is_err()
            );
        }
        assert!(decoder.decode(&av1::packets()[0])?.is_some());
    }
    Ok(())
}
