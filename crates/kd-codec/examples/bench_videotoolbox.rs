//! Measures VideoToolbox encoder calls with prepared BGRA and NV12 inputs.

#[cfg(target_os = "macos")]
#[path = "../tests/support/mod.rs"]
mod support;

#[cfg(target_os = "macos")]
fn main() -> anyhow::Result<()> {
    use std::time::Instant;

    use anyhow::{Context, ensure};
    use kd_codec::{
        CodecInfo, CodecKind, EncoderConfig, PixelFormat, Plane, RawFrame,
        create_encoder_with_info, to_i420,
    };

    let mut args = std::env::args().skip(1);
    let frames = args.next().as_deref().unwrap_or("120").parse::<u32>()?;
    let fps = args.next().as_deref().unwrap_or("60").parse::<u32>()?;
    let kbps = args.next().as_deref().unwrap_or("4000").parse::<u32>()?;
    let width_filter = args.next().map(|width| width.parse::<u32>()).transpose()?;
    ensure!(
        frames > 0 && frames <= 10_000 && args.next().is_none(),
        "usage: bench_videotoolbox [frames] [fps] [kbps] [width]"
    );
    let sizes = [(1920, 1080), (2560, 1440), (3840, 2160)];
    ensure!(
        width_filter.is_none_or(|width| sizes.iter().any(|size| size.0 == width)),
        "width must be 1920, 2560 or 3840"
    );
    const WARMUP: u32 = 12;
    println!("codec,input,width,height,frames,fps,kbps,mean_ms,p50_ms,p95_ms,p99_ms");
    for (width, height) in sizes {
        if width_filter.is_some_and(|filter| filter != width) {
            continue;
        }
        let config = EncoderConfig {
            width,
            height,
            framerate: fps,
            bitrate_kbps: kbps,
            ..EncoderConfig::default()
        };
        let screens: Vec<_> = (0..4)
            .map(|index| support::Screen::new(width, height, index * 25))
            .collect();
        let chroma: Vec<_> = screens
            .iter()
            .map(|screen| -> anyhow::Result<_> {
                let frame = to_i420(&screen.as_raw())?;
                let [y, u, v] = frame.planes;
                let uv = u
                    .into_iter()
                    .zip(v)
                    .flat_map(|(u, v)| [u, v])
                    .collect::<Vec<_>>();
                Ok((y, uv))
            })
            .collect::<anyhow::Result<_>>()?;
        for kind in [CodecKind::H264, CodecKind::H265] {
            for format in [PixelFormat::Nv12, PixelFormat::Bgra] {
                let mut encoder = create_encoder_with_info(
                    CodecInfo {
                        kind,
                        hardware: true,
                    },
                    config.clone(),
                )
                .with_context(|| format!("create {kind:?} encoder at {width}x{height}"))?;
                let mut times = Vec::with_capacity(frames as usize);
                for index in 0..(WARMUP + frames) {
                    let sample = index as usize % screens.len();
                    let pts = 1_000_000 + i64::from(index) * 1_000_000 / i64::from(fps);
                    let frame = if format == PixelFormat::Nv12 {
                        let (y, uv) = &chroma[sample];
                        RawFrame {
                            width,
                            height,
                            format,
                            planes: [
                                Plane {
                                    data: y,
                                    stride: width as usize,
                                },
                                Plane {
                                    data: uv,
                                    stride: width as usize,
                                },
                                Plane::default(),
                            ],
                            pts,
                        }
                    } else {
                        RawFrame {
                            pts,
                            ..screens[sample].as_raw()
                        }
                    };
                    let start = Instant::now();
                    let packets = encoder.encode(&frame, index == 0)?;
                    let elapsed = start.elapsed();
                    ensure!(
                        packets.len() == 1 && packets[0].pts == pts,
                        "expected one packet for frame {index}"
                    );
                    if index >= WARMUP {
                        times.push(elapsed.as_secs_f64() * 1000.0);
                    }
                }
                times.sort_by(f64::total_cmp);
                let percentile = |percent: usize| times[(times.len() * percent).div_ceil(100) - 1];
                println!(
                    "{kind:?},{format:?},{width},{height},{frames},{fps},{kbps},{:.3},{:.3},{:.3},{:.3}",
                    times.iter().sum::<f64>() / f64::from(frames),
                    percentile(50),
                    percentile(95),
                    percentile(99)
                );
            }
        }
    }
    Ok(())
}

#[cfg(not(target_os = "macos"))]
fn main() -> anyhow::Result<()> {
    anyhow::bail!("VideoToolbox benchmarking requires macOS")
}
