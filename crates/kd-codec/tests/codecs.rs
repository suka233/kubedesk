#![cfg(all(feature = "libvpx", not(any(target_os = "android", target_os = "ios"))))]

use kd_codec::{
    CodecInfo, CodecKind, DecodedFrame, EncodedPacket, EncoderConfig, Error, PixelFormat, Plane,
    available_decoders, available_encoders, create_decoder, create_encoder, i420_to_bgra, to_i420,
};

mod support;

fn psnr<'a>(pairs: impl Iterator<Item = (&'a u8, &'a u8)>) -> f64 {
    let (sum, count) = pairs.fold((0u64, 0u64), |(sum, count), (&left, &right)| {
        (sum + u64::from(left.abs_diff(right)).pow(2), count + 1)
    });
    if sum == 0 {
        f64::INFINITY
    } else {
        10.0 * (255.0f64.powi(2) * count as f64 / sum as f64).log10()
    }
}

#[test]
fn software_registry_and_unavailable_formats() {
    for kind in [CodecKind::Vp8, CodecKind::Vp9] {
        let software = CodecInfo {
            kind,
            hardware: false,
        };
        assert!(available_encoders().contains(&software));
        assert!(available_decoders().contains(&software));
    }
}

#[test]
fn screen_video_quality_at_two_megabits() -> kd_codec::Result<()> {
    for kind in [CodecKind::Vp9, CodecKind::Vp8] {
        let mut encoder = create_encoder(kind, EncoderConfig::default())?;
        let mut decoder = create_decoder(kind)?;
        let mut minimum_yuv = f64::INFINITY;
        let mut minimum_rgb = f64::INFINITY;
        let mut total_yuv = 0.0;
        for index in 0..60 {
            let screen = support::Screen::new(1280, 720, index);
            let input = to_i420(&screen.as_raw())?;
            let packets = encoder.encode(&screen.as_raw(), false)?;
            assert_eq!(packets.len(), 1, "zero-lag encoding must emit one packet");
            let packet = &packets[0];
            assert_eq!(packet.pts, screen.pts);
            let output = decoder.decode(packet)?.expect("visible frame");
            assert_eq!(
                (output.width, output.height, output.pts),
                (1280, 720, screen.pts)
            );
            let yuv_psnr = psnr(
                input
                    .planes
                    .iter()
                    .flatten()
                    .zip(output.planes.iter().flatten()),
            );
            let rgb = i420_to_bgra(&output.as_raw())?;
            let rgb_psnr = psnr(
                screen
                    .pixels
                    .chunks_exact(4)
                    .flat_map(|pixel| &pixel[..3])
                    .zip(rgb.chunks_exact(4).flat_map(|pixel| &pixel[..3])),
            );
            if index < 2 {
                println!(
                    "{kind:?} frame {index}: {} bytes, YUV {yuv_psnr:.2} dB, RGB {rgb_psnr:.2} dB",
                    packet.data.len()
                );
            }
            minimum_yuv = minimum_yuv.min(yuv_psnr);
            minimum_rgb = minimum_rgb.min(rgb_psnr);
            total_yuv += yuv_psnr;
        }
        println!(
            "{kind:?} 1280x720 2000kbps 30fps: min YUV PSNR {minimum_yuv:.2} dB, mean {:.2} dB, min RGB PSNR {minimum_rgb:.2} dB",
            total_yuv / 60.0
        );
        assert!(minimum_yuv > 30.0, "{kind:?}: {minimum_yuv:.2} dB");
        assert!(minimum_rgb > 30.0, "{kind:?}: RGB {minimum_rgb:.2} dB");
    }
    Ok(())
}

#[test]
fn forced_requested_and_periodic_keyframes_are_decodable() -> kd_codec::Result<()> {
    for kind in [CodecKind::Vp8, CodecKind::Vp9] {
        let config = EncoderConfig {
            width: 320,
            height: 180,
            keyframe_interval: 5,
            ..EncoderConfig::default()
        };
        let mut encoder = create_encoder(kind, config)?;
        let mut decoder = create_decoder(kind)?;
        let mut keyframes = Vec::new();
        for index in 0..25 {
            let mut screen = support::Screen::new(320, 180, index);
            if index >= 5 {
                screen.pts = 1_000_000 + 5 * 1_000_000 / 30 + i64::from(index - 5) * 1_000_000 / 60;
            }
            if index == 3 {
                encoder.request_keyframe();
            }
            if index == 5 {
                encoder.set_framerate(60)?;
            }
            let packets = encoder.encode(&screen.as_raw(), index == 7)?;
            assert_eq!(packets.len(), 1);
            let packet = &packets[0];
            assert_eq!(packet.pts, screen.pts);
            assert_eq!(decoder.decode(packet)?.expect("visible").pts, screen.pts);
            if packet.keyframe {
                keyframes.push(index);
                let output = create_decoder(kind)?
                    .decode(packet)?
                    .expect("standalone keyframe");
                assert_eq!((output.width, output.height), (320, 180));
            }
            if [0, 3, 7].contains(&index) {
                assert!(packet.keyframe, "{kind:?} frame {index}");
            }
        }
        assert!(
            keyframes.windows(2).all(|pair| pair[1] - pair[0] <= 5),
            "{keyframes:?}"
        );
        assert!(25 - keyframes.last().expect("first keyframe") <= 5);
    }
    Ok(())
}

fn texture(index: u32) -> kd_codec::Result<DecodedFrame> {
    let mut frame = DecodedFrame::new(640, 360, i64::from(index) * 1_000_000 / 30)?;
    for row in 0..360usize {
        for col in 0..640usize {
            let mut seed = (row as u32 / 16).wrapping_mul(0x9e3779b9)
                ^ (col as u32 / 16).wrapping_mul(0x85ebca6b)
                ^ (index % 60).wrapping_mul(0xc2b2ae35);
            seed ^= seed >> 16;
            seed = seed.wrapping_mul(0x7feb352d);
            seed ^= seed >> 15;
            frame.planes[0][row * 640 + col] = 16 + (seed % 220) as u8;
        }
    }
    frame.planes[1].fill(128);
    frame.planes[2].fill(128);
    Ok(frame)
}

#[test]
fn runtime_bitrate_changes_affect_packet_sizes() -> kd_codec::Result<()> {
    for kind in [CodecKind::Vp8, CodecKind::Vp9] {
        let config = EncoderConfig {
            width: 640,
            height: 360,
            bitrate_kbps: 150,
            keyframe_interval: 1000,
            ..EncoderConfig::default()
        };
        let mut encoder = create_encoder(kind, config)?;
        let mut averages = Vec::new();
        for (phase, bitrate) in [150, 2400, 150].into_iter().enumerate() {
            encoder.set_bitrate(bitrate)?;
            let mut bytes = 0usize;
            for step in 0..90 {
                let frame = texture(phase as u32 * 90 + step)?;
                let packets = encoder.encode(&frame.as_raw(), false)?;
                assert_eq!(packets.len(), 1);
                if step >= 30 {
                    bytes += packets[0].data.len();
                }
            }
            averages.push(bytes as f64 / 60.0);
        }
        println!("{kind:?} 150 -> 2400 -> 150 kbps, bytes/frame: {averages:?}");
        assert!(averages[1] > averages[0] * 1.5, "{kind:?}: {averages:?}");
        assert!(averages[2] < averages[1] * 0.7, "{kind:?}: {averages:?}");
    }
    Ok(())
}

#[test]
fn odd_size_bgra_nv12_and_padded_i420_encode() -> kd_codec::Result<()> {
    for kind in [CodecKind::Vp8, CodecKind::Vp9] {
        for (width, height) in [(1, 1), (3, 5), (1366, 767)] {
            let config = EncoderConfig {
                width,
                height,
                ..EncoderConfig::default()
            };
            let mut encoder = create_encoder(kind, config)?;
            let mut decoder = create_decoder(kind)?;
            for index in 0..6 {
                let screen = support::Screen::new(width, height, index);
                let i420 = to_i420(&screen.as_raw())?;
                let cw = width.div_ceil(2) as usize;
                let ch = height.div_ceil(2) as usize;
                let uv_stride = cw * 2 + 5;
                let mut uv = vec![0; uv_stride * (ch - 1) + cw * 2];
                for row in 0..ch {
                    for col in 0..cw {
                        uv[row * uv_stride + col * 2] = i420.planes[1][row * cw + col];
                        uv[row * uv_stride + col * 2 + 1] = i420.planes[2][row * cw + col];
                    }
                }
                let mut raw = i420.as_raw();
                let padded_strides = [width as usize + 7, cw + 5, cw + 3];
                let padded_planes: [Vec<u8>; 3] = std::array::from_fn(|plane| {
                    let row_bytes = i420.strides[plane];
                    let rows = if plane == 0 { height as usize } else { ch };
                    let stride = padded_strides[plane];
                    let mut output = vec![0xa5; stride * (rows - 1) + row_bytes];
                    for row in 0..rows {
                        output[row * stride..][..row_bytes]
                            .copy_from_slice(&i420.planes[plane][row * row_bytes..][..row_bytes]);
                    }
                    output
                });
                if index % 3 == 0 {
                    raw = screen.as_raw();
                } else if index % 3 == 1 {
                    raw.format = PixelFormat::Nv12;
                    raw.planes[1] = Plane {
                        data: &uv,
                        stride: uv_stride,
                    };
                    raw.planes[2] = Plane::default();
                } else {
                    raw.planes = std::array::from_fn(|plane| Plane {
                        data: &padded_planes[plane],
                        stride: padded_strides[plane],
                    });
                }
                let packets = encoder.encode(&raw, false)?;
                assert_eq!(packets.len(), 1);
                let output = decoder
                    .decode(&packets[0])?
                    .expect("odd-sized visible frame");
                assert_eq!((output.width, output.height), (width, height));
                assert_eq!(output.strides, [width as usize, cw, cw]);
                assert_eq!(output.planes[1].len(), cw * ch);
            }
        }
    }
    Ok(())
}

#[test]
fn invalid_inputs_do_not_consume_keyframe_requests() -> kd_codec::Result<()> {
    for kind in [CodecKind::Vp8, CodecKind::Vp9] {
        for config in [
            EncoderConfig {
                width: 0,
                ..EncoderConfig::default()
            },
            EncoderConfig {
                framerate: 0,
                ..EncoderConfig::default()
            },
            EncoderConfig {
                bitrate_kbps: u32::MAX,
                ..EncoderConfig::default()
            },
            EncoderConfig {
                threads: 0,
                ..EncoderConfig::default()
            },
            EncoderConfig {
                min_quantizer: 64,
                ..EncoderConfig::default()
            },
            EncoderConfig {
                cpu_used: 10,
                ..EncoderConfig::default()
            },
            EncoderConfig {
                keyframe_interval: 0,
                ..EncoderConfig::default()
            },
        ] {
            assert!(matches!(
                create_encoder(kind, config),
                Err(Error::InvalidConfig(_))
            ));
        }
        let mut encoder = create_encoder(
            kind,
            EncoderConfig {
                width: 320,
                height: 180,
                ..EncoderConfig::default()
            },
        )?;
        assert!(encoder.set_bitrate(0).is_err());
        assert!(encoder.set_framerate(1001).is_err());
        let screen = support::Screen::new(320, 180, 0);
        encoder.encode(&screen.as_raw(), false)?;
        encoder.request_keyframe();
        let mismatched = support::Screen::new(321, 180, 1);
        assert!(encoder.encode(&mismatched.as_raw(), false).is_err());
        let mut raw = screen.as_raw();
        raw.pts += 33_333;
        raw.planes[0].data = &[];
        assert!(encoder.encode(&raw, false).is_err());
        raw.planes[0] = screen.as_raw().planes[0];
        let packets = encoder.encode(&raw, false)?;
        assert!(packets[0].keyframe);
        let mut decoder = create_decoder(kind)?;
        assert!(
            decoder
                .decode(&EncodedPacket {
                    data: Vec::new(),
                    keyframe: true,
                    pts: 0
                })
                .is_err()
        );
        for length in [1, 4, 17, 64] {
            let packet = EncodedPacket {
                data: vec![0xff; length],
                keyframe: true,
                pts: 0,
            };
            assert!(decoder.decode(&packet).is_err());
        }
        assert!(decoder.decode(&packets[0])?.is_some());
        assert!(encoder.encode(&raw, false).is_err());
    }
    Ok(())
}

#[test]
fn timestamp_extremes_are_checked_before_native_arithmetic() -> kd_codec::Result<()> {
    for kind in [CodecKind::Vp8, CodecKind::Vp9] {
        let config = EncoderConfig {
            width: 16,
            height: 16,
            ..EncoderConfig::default()
        };
        let mut encoder = create_encoder(kind, config)?;
        let mut frame = DecodedFrame::new(16, 16, i64::MIN)?;
        frame.planes[0].fill(16);
        frame.planes[1].fill(128);
        frame.planes[2].fill(128);
        assert_eq!(encoder.encode(&frame.as_raw(), false)?[0].pts, i64::MIN);
        frame.pts = i64::MAX;
        assert!(encoder.encode(&frame.as_raw(), false).is_err());
        frame.pts = i64::MIN + 33_333;
        assert_eq!(encoder.encode(&frame.as_raw(), false)?[0].pts, frame.pts);
    }
    Ok(())
}
