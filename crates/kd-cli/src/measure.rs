use std::{
    collections::{BTreeMap, BTreeSet},
    time::{Duration, Instant},
};

use anyhow::{Context, Result, bail, ensure};
use kd_sdk::{
    Display, Permission, QualityPreset, QualityRequest, RemoteSession,
    unstable_internal::internal::kd_session::runtime::{
        ReceivedVideoTiming, VideoTimingEvent, VideoTimingOptions, game_mode_bitrate_kbps,
        with_video_timing_options,
    },
};
use serde_json::{Value, json};

use crate::{ClientConfig, Connection, recording_pattern, view::MeasurementView};

#[derive(Clone, Copy, PartialEq, Eq)]
pub(super) struct Resolution {
    pub(super) width: u32,
    pub(super) height: u32,
}

impl std::str::FromStr for Resolution {
    type Err = anyhow::Error;

    fn from_str(value: &str) -> Result<Self> {
        let (width, height) = value.split_once('x').context("expected WIDTHxHEIGHT")?;
        let (width, height) = (width.parse()?, height.parse()?);
        ensure!(width > 0 && height > 0, "dimensions must be positive");
        Ok(Self { width, height })
    }
}

#[derive(clap::Args)]
pub(super) struct Args {
    #[command(flatten)]
    connection: Connection,
    /// Select this display ID from the host's inventory.
    #[arg(long)]
    display: Option<u64>,
    /// Measure an existing display of this size (WIDTHxHEIGHT).
    #[arg(long)]
    resolution: Option<Resolution>,
    /// Prefer this codec in the initial negotiation.
    #[arg(long, value_enum)]
    codec: Option<recording_pattern::VideoCodec>,
    /// Requested frame-rate ceiling.
    #[arg(long, default_value_t = 60, value_parser = clap::value_parser!(u32).range(1..=120))]
    fps: u32,
    /// Requested bitrate ceiling in kbit/s.
    #[arg(long, value_parser = clap::value_parser!(u64).range(1..=100_000))]
    bitrate_kbps: Option<u64>,
    /// Request game-mode quality. Without an explicit bitrate, use the remote display's size.
    #[arg(long)]
    game: bool,
    /// Hold the requested quality targets for this measurement.
    #[arg(long, conflicts_with = "game")]
    manual: bool,
    /// Simulate a slower decoder by spending at least this many microseconds per packet.
    #[arg(long, default_value_t = 0, value_parser = clap::value_parser!(u64).range(0..=100_000))]
    decode_delay_us: u64,
    /// Measure a peer that does not negotiate decode feedback.
    #[arg(long)]
    no_decode_feedback: bool,
    /// Discard this many seconds after the first timed frame.
    #[arg(long, default_value_t = 2, value_parser = clap::value_parser!(u64).range(0..=60))]
    warmup: u64,
    /// Number of seconds to sample.
    #[arg(long, default_value_t = 10, value_parser = clap::value_parser!(u64).range(1..=300))]
    duration: u64,
    /// Present frames in the command-line viewer and measure surface submission.
    #[arg(long)]
    pub(super) view: bool,
}

pub(super) async fn run(
    config: ClientConfig,
    mut args: Args,
    view: Option<MeasurementView>,
) -> Result<()> {
    ensure!(
        args.game || args.fps <= 60,
        "frame rates over 60 require --game"
    );
    ensure!(
        args.connection.agent_token.is_none(),
        "video measurement requires a viewer session"
    );
    let desk = crate::builder(config, args.connection.server.take()).build()?;
    let mut options = crate::options(&mut args.connection);
    options.permissions = vec![Permission::View];
    options.view_only = true;
    options.defer_display_selection = true;
    options.preferred_video_codec = args.codec.map(recording_pattern::VideoCodec::wire);
    let timing = VideoTimingOptions {
        minimum_decode_time: Duration::from_micros(args.decode_delay_us),
        disable_decode_feedback: args.no_decode_feedback,
    };
    let mut session = with_video_timing_options(
        timing,
        crate::connect_session(&desk, &args.connection, options),
    )
    .await?;
    let report = measure(&mut session, &args, view).await;
    let closed = session.close().await;
    let report = report?;
    closed?;
    println!("{}", serde_json::to_string_pretty(&report)?);
    Ok(())
}

async fn measure(
    session: &mut RemoteSession,
    args: &Args,
    view: Option<MeasurementView>,
) -> Result<Value> {
    ensure!(
        session.permissions().contains(&Permission::View),
        "view permission was not granted"
    );
    let diagnostics = session
        .take_diagnostics()
        .context("the session closed before video measurement")?;
    let measurement = diagnostics
        .video_measurement
        .context("the peer did not negotiate video timing; use a host that supports measurement")?;
    let game = diagnostics.game_mode_control;
    let mut events = measurement.subscribe();
    let inventory = tokio::time::timeout(Duration::from_secs(20), session.displays()).await??;
    let display = inventory
        .displays
        .iter()
        .filter(|display| args.display.is_none_or(|id| id == display.id))
        .filter(|display| {
            args.resolution
                .is_none_or(|size| (size.width, size.height) == (display.width, display.height))
        })
        .max_by_key(|display| display.primary)
        .context("no remote display matches the requested display and resolution")?;
    let bitrate_kbps = args.bitrate_kbps.unwrap_or_else(|| {
        if args.game {
            u64::from(game_mode_bitrate_kbps(display.width, display.height))
        } else {
            4000
        }
    });
    session
        .request_quality(QualityRequest {
            preset: QualityPreset::Balanced as i32,
            target_fps: args.fps,
            max_bitrate_bps: bitrate_kbps * 1_000,
            automatic: !args.manual,
            game_mode: args.game,
        })
        .await?;
    session.select_display(display.id).await?;
    let mut frames = session.frame_receiver();
    let duration = Duration::from_secs(args.duration);
    let warmup = Duration::from_secs(args.warmup);
    let mut deadline = Instant::now() + Duration::from_secs(20);
    let mut window = None;
    let mut samples = BTreeMap::<i64, Sample>::new();
    let mut check_window = tokio::time::interval(Duration::from_millis(100));
    let stop = tokio::signal::ctrl_c();
    tokio::pin!(stop);
    loop {
        tokio::select! {
            _ = tokio::time::sleep_until(deadline.into()) => break,
            _ = &mut stop => bail!("video measurement interrupted"),
            _ = check_window.tick(), if view.is_some() => {
                ensure!(view.as_ref().is_none_or(|view| !view.is_closed()), "viewer window closed during measurement");
            }
            frame = frames.recv() => {
                let frame = frame.context("video stream closed during measurement")?;
                if let Some(view) = &view {
                    view.submit(&frame, &measurement)?;
                }
            }
            sample = events.recv() => {
                let sample = sample.context("video timing subscription did not keep up")?;
                if let VideoTimingEvent::Received(frame) = sample
                    && frame.display_id == display.id && window.is_none()
                {
                    let start = frame.at + warmup;
                    let end = start + duration;
                    deadline = end + Duration::from_millis(250);
                    window = Some(start..end);
                }
                if let Some(window) = &window {
                    record(&mut samples, display, window, sample)?;
                }
            }
        }
    }
    ensure!(
        !samples.is_empty(),
        "no timed frames in the measurement window"
    );
    let stats = session.statistics();
    let mut report = summarize(&samples, args.duration, view.is_some())?;
    report["display_id"] = display.id.into();
    report["path"] = stats.path.as_str().into();
    report["direct_route"] = stats.path.direct_route().map(|route| route.as_str()).into();
    report["rtt_ms"] = stats.rtt_ms.into();
    report["requested_fps"] = args.fps.into();
    report["requested_bitrate_bps"] = (bitrate_kbps * 1_000).into();
    report["game_mode"] = game.is_some_and(|game| game.status().enabled).into();
    report["automatic_quality"] = (!args.manual).into();
    report["simulated_decode_delay_us"] = args.decode_delay_us.into();
    report["decode_feedback_disabled"] = args.no_decode_feedback.into();
    report["warmup_seconds"] = args.warmup.into();
    Ok(report)
}

struct Sample {
    received: ReceivedVideoTiming,
    decoded: Option<Instant>,
    presented: Option<Instant>,
}

fn record(
    samples: &mut BTreeMap<i64, Sample>,
    display: &Display,
    window: &std::ops::Range<Instant>,
    event: VideoTimingEvent,
) -> Result<()> {
    match event {
        VideoTimingEvent::Received(received)
            if received.display_id == display.id && window.contains(&received.at) =>
        {
            ensure!(
                (received.width, received.height) == (display.width, display.height),
                "display changed from {}x{} to {}x{} during measurement",
                display.width,
                display.height,
                received.width,
                received.height
            );
            samples.insert(
                received.pts_us,
                Sample {
                    received,
                    decoded: None,
                    presented: None,
                },
            );
        }
        VideoTimingEvent::Decoded(frame) if frame.display_id == display.id => {
            if let Some(sample) = samples.get_mut(&frame.pts_us) {
                sample.decoded = Some(frame.at);
            }
        }
        VideoTimingEvent::Presented(frame) if frame.display_id == display.id => {
            if let Some(sample) = samples.get_mut(&frame.pts_us) {
                sample.presented.get_or_insert(frame.at);
            }
        }
        _ => {}
    }
    Ok(())
}

fn distribution(samples: impl Iterator<Item = f64>) -> Value {
    let mut samples: Vec<_> = samples.collect();
    if samples.is_empty() {
        return Value::Null;
    }
    samples.sort_by(f64::total_cmp);
    let n = samples.len();
    let percentile = |p: usize| samples[(n * p).div_ceil(100) - 1];
    json!({
        "samples": n,
        "mean": samples.iter().sum::<f64>() / n as f64,
        "p50": percentile(50),
        "p95": percentile(95),
        "p99": percentile(99)
    })
}

impl Sample {
    fn decode_ms(&self) -> Option<f64> {
        Some(self.decoded?.duration_since(self.received.at).as_secs_f64() * 1_000.0)
    }

    fn present_ms(&self) -> Option<f64> {
        Some(self.presented?.duration_since(self.decoded?).as_secs_f64() * 1_000.0)
    }

    fn capture_to_decode_ms(&self) -> Option<f64> {
        let frame = self.received;
        let before_decode = frame.capture_to_encode_us as f64
            + frame.encode_us as f64
            + frame.encode_to_send_us as f64
            + frame.network?.elapsed_us as f64;
        Some(before_decode / 1_000.0 + self.decode_ms()?)
    }
}

fn summarize(samples: &BTreeMap<i64, Sample>, duration: u64, view: bool) -> Result<Value> {
    let first = &samples
        .first_key_value()
        .context("no measured frames")?
        .1
        .received;
    let received = samples.len();
    let decoded = samples
        .values()
        .filter(|sample| sample.decoded.is_some())
        .count();
    let presented = samples
        .values()
        .filter(|sample| sample.presented.is_some())
        .count();
    let bytes = samples
        .values()
        .map(|sample| sample.received.encoded_bytes as u64)
        .sum::<u64>();
    let codecs: BTreeSet<_> = samples
        .values()
        .map(|sample| sample.received.codec.as_str_name())
        .collect();
    let path_generations: BTreeSet<_> = samples
        .values()
        .map(|sample| sample.received.path_generation)
        .collect();
    let mut before_receive = 0u64;
    let mut capture_overwrites = 0u64;
    let mut paced_out = 0u64;
    let mut previous: Option<ReceivedVideoTiming> = None;
    for sample in samples.values() {
        let current = sample.received;
        if let Some(last) = previous
            && (last.path_generation, last.channel) == (current.path_generation, current.channel)
        {
            before_receive = before_receive.saturating_add(
                current
                    .sequence
                    .saturating_sub(last.sequence)
                    .saturating_sub(1),
            );
            capture_overwrites = capture_overwrites.saturating_add(
                current
                    .capture_overwrites
                    .saturating_sub(last.capture_overwrites),
            );
            paced_out = paced_out.saturating_add(current.paced_out.saturating_sub(last.paced_out));
        }
        previous = Some(current);
    }
    let unpresented = view.then_some(decoded.saturating_sub(presented));
    let decoder_missing = received - decoded;
    let encode_stages = samples.values().filter_map(|s| s.received.encode_stages);
    let dxgi_stages = samples
        .values()
        .filter_map(|s| s.received.dxgi_capture_stages);
    Ok(json!({
        "width": first.width, "height": first.height, "codecs": codecs,
        "path_generations": path_generations,
        "duration_seconds": duration,
        "received_frames": received, "decoded_frames": decoded,
        "presented_frames": view.then_some(presented),
        "received_fps": received as f64 / duration as f64,
        "fps": decoded as f64 / duration as f64,
        "presented_fps": view.then_some(presented as f64 / duration as f64),
        "bitrate_bps": bytes as f64 * 8.0 / duration as f64,
        "dropped_frames": capture_overwrites.saturating_add(before_receive)
            .saturating_add(decoder_missing as u64).saturating_add(unpresented.unwrap_or(0) as u64),
        "capture_overwrites": capture_overwrites,
        "paced_out": paced_out,
        "missing_before_receive": before_receive,
        "missing_decode": decoder_missing,
        "missing_present": unpresented,
        "latency_ms": {
            "capture_work": distribution(samples.values().map(|s| s.received.capture_work_us as f64 / 1_000.0)),
            "capture_dxgi_acquire_wait": distribution(dxgi_stages.clone().map(|s| s.acquire_wait_us as f64 / 1_000.0)),
            "capture_dxgi_staging_copy": distribution(dxgi_stages.clone().map(|s| s.staging_copy_us as f64 / 1_000.0)),
            "capture_dxgi_map": distribution(dxgi_stages.clone().map(|s| s.map_us as f64 / 1_000.0)),
            "capture_dxgi_cpu_and_pointer": distribution(dxgi_stages.map(|s| s.cpu_and_pointer_us as f64 / 1_000.0)),
            "capture_ready_to_encode": distribution(samples.values().map(|s| s.received.capture_to_encode_us as f64 / 1_000.0)),
            "encode": distribution(samples.values().map(|s| s.received.encode_us as f64 / 1_000.0)),
            "encode_color_conversion": distribution(encode_stages.clone().map(|s| s.color_conversion_us as f64 / 1_000.0)),
            "encode_input_sample": distribution(encode_stages.clone().map(|s| s.input_sample_us as f64 / 1_000.0)),
            "encode_codec_processing": distribution(encode_stages.clone().map(|s| s.codec_processing_us as f64 / 1_000.0)),
            "encode_other": distribution(encode_stages.map(|s| s.other_us as f64 / 1_000.0)),
            "encode_done_to_send": distribution(samples.values().map(|s| s.received.encode_to_send_us as f64 / 1_000.0)),
            "estimated_network": distribution(samples.values().filter_map(|s| Some(s.received.network?.elapsed_us as f64 / 1_000.0))),
            "clock_uncertainty": distribution(samples.values().filter_map(|s| Some(s.received.network?.uncertainty_us as f64 / 1_000.0))),
            "receive_to_decode": distribution(samples.values().filter_map(Sample::decode_ms)),
            "decode_to_present": distribution(samples.values().filter_map(Sample::present_ms)),
            "capture_ready_to_decode": distribution(samples.values().filter_map(Sample::capture_to_decode_ms)),
            "capture_ready_to_present": distribution(samples.values().filter_map(|s| Some(s.capture_to_decode_ms()? + s.present_ms()?)))
        }
    }))
}
