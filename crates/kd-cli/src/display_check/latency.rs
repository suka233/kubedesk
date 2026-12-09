use std::{
    collections::BTreeMap,
    path::Path,
    sync::Arc,
    time::{Duration, Instant},
};

use anyhow::{Context, Result, ensure};
use kd_sdk::{AppViewWindows, DecodedVideoFrames, RemoteSession, VideoFrame};
use serde_json::json;
use tokio::time::{timeout, timeout_at};

const DURATION: Duration = Duration::from_secs(12);
const FIXTURE_WIDTH: usize = 640;
const FIXTURE_HEIGHT: usize = 360;
const CLOCK_UPTIME_RAW: std::ffi::c_uint = 8;

unsafe extern "C" {
    fn clock_gettime_nsec_np(clock: std::ffi::c_uint) -> u64;
}

fn uptime_ns() -> u64 {
    // SAFETY: CLOCK_UPTIME_RAW takes no pointer and uses the same clock as the fixture.
    unsafe { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }
}

fn timecode(frame: &VideoFrame) -> Option<u64> {
    read_timecode(
        frame.width as usize,
        frame.height as usize,
        frame.i420_planes()[0],
        frame.strides()[0],
    )
}

fn read_timecode(width: usize, height: usize, luma: &[u8], stride: usize) -> Option<u64> {
    if width * FIXTURE_HEIGHT != height * FIXTURE_WIDTH {
        return None;
    }
    let scale = |coordinate| coordinate * width / FIXTURE_WIDTH;
    let mut code = [0_u8; 7];
    for (index, byte) in code.iter_mut().enumerate() {
        for bit in 0..8 {
            let x = scale(28 + (index * 8 + bit) * 8);
            let y = scale(28);
            let value = match *luma.get(y * stride + x)? {
                0..=95 => 0,
                160..=255 => 1,
                _ => return None,
            };
            *byte = (*byte << 1) | value;
        }
    }
    if code[0] != 0xa7 || code[6] != crc8(&code[1..6]) {
        return None;
    }
    Some(u64::from_be_bytes([
        0, 0, 0, code[1], code[2], code[3], code[4], code[5],
    ]))
}

fn crc8(bytes: &[u8]) -> u8 {
    bytes.iter().fold(0_u8, |mut crc, byte| {
        crc ^= byte;
        for _ in 0..8 {
            crc = if crc & 0x80 == 0 {
                crc << 1
            } else {
                (crc << 1) ^ 7
            };
        }
        crc
    })
}

fn percentile(sorted: &[f64], percent: usize) -> Option<f64> {
    sorted
        .get((sorted.len() * percent).div_ceil(100).saturating_sub(1))
        .copied()
}

fn remember_reference(
    directory: &Path,
    frame: &Arc<VideoFrame>,
    references: &mut Vec<Arc<VideoFrame>>,
) {
    let name = format!("{}-{}.bgra", frame.display_id, frame.pts_us);
    if directory.join("raw").join(name).is_file() {
        references.push(frame.clone());
    }
}

fn timing_window_stream(lists: &BTreeMap<u64, AppViewWindows>, app_view_id: u64) -> Option<u64> {
    lists.get(&app_view_id)?.windows.iter().find_map(|window| {
        if window.title == "Latency" && window.parent_window_id.is_none() {
            window.stream_id
        } else {
            None
        }
    })
}

pub(super) async fn run(
    session: &RemoteSession,
    app_view_id: u64,
    mut video: DecodedVideoFrames,
    directory: &Path,
    setup_timeout: Duration,
) -> Result<()> {
    let mut windows = session.app_view_window_lists();
    let stream = {
        let lists = timeout(
            setup_timeout,
            windows.wait_for(|lists| timing_window_stream(lists, app_view_id).is_some()),
        )
        .await??;
        timing_window_stream(&lists, app_view_id).context("timing window has no stream")?
    };
    let initial = timeout(setup_timeout, async {
        loop {
            match video.recv().await {
                Ok(frame) if frame.display_id == stream => {
                    return Ok(frame);
                }
                Ok(_) | Err(tokio::sync::broadcast::error::RecvError::Lagged(_)) => {}
                Err(error) => return Err(error),
            }
        }
    })
    .await
    .context("no decoded frame from timing window")??;
    let mut references = Vec::new();
    remember_reference(directory, &initial, &mut references);
    let start = Instant::now();
    let start_ms = uptime_ns() / 1_000_000;
    std::fs::File::create_new(directory.join("start"))?;
    let deadline = tokio::time::Instant::from_std(start + DURATION);
    let mut count = 0;
    let mut bytes = 0;
    let mut unreadable = 0;
    let mut repeated = 0;
    let mut late_repeats = 0;
    let mut last_stamp = None;
    let mut delays = Vec::new();
    let mut decode = Vec::new();
    let mut last_decoded = None;
    let mut gaps = Vec::new();
    while let Ok(frame) = timeout_at(deadline, video.recv()).await {
        let frame = frame.context("diagnostic frame stream did not keep up")?;
        if frame.display_id != stream || !(start..start + DURATION).contains(&frame.decoded_at()) {
            continue;
        }
        count += 1;
        if let Some(previous) = last_decoded.replace(frame.decoded_at()) {
            gaps.push(frame.decoded_at().duration_since(previous).as_secs_f64() * 1_000.0);
        }
        bytes += frame.encoded_bytes();
        decode.push(frame.decode_time.as_secs_f64() * 1_000.0);
        let now = Instant::now();
        let decoded_ms = uptime_ns()
            .saturating_sub(now.duration_since(frame.decoded_at()).as_nanos() as u64)
            as f64
            / 1_000_000.0;
        if let Some(stamp) = timecode(&frame).filter(|&stamp| {
            stamp >= start_ms
                && stamp as f64 <= decoded_ms
                && last_stamp.is_none_or(|last| stamp >= last)
        }) {
            if last_stamp == Some(stamp) {
                repeated += 1;
                late_repeats += u64::from(decoded_ms - stamp as f64 >= 500.0);
            } else {
                delays.push(decoded_ms - stamp as f64);
            }
            last_stamp = Some(stamp);
        } else {
            unreadable += 1;
        }
        remember_reference(directory, &frame, &mut references);
    }
    ensure!(
        !delays.is_empty(),
        "no timed changes decoded during measurement"
    );
    delays.sort_by(f64::total_cmp);
    decode.sort_by(f64::total_cmp);
    gaps.sort_by(f64::total_cmp);
    let elapsed = DURATION.as_secs_f64();
    let mut result = json!({
        "stream_id": stream,
        "duration_seconds": elapsed,
        "decoded_frames": count,
        "encoded_bytes": bytes,
        "fps": f64::from(count) / elapsed,
        "bitrate_bps": bytes as f64 * 8.0 / elapsed,
        "timed_changes": delays.len(),
        "unreadable_or_pretrial_frames": unreadable,
        "repeated_timecodes": repeated,
        "repeats_after_500_ms": late_repeats,
        "latency_ms": {
            "p50": percentile(&delays, 50), "p95": percentile(&delays, 95), "p99": percentile(&delays, 99)
        },
        "decode_p95_ms": percentile(&decode, 95),
        "inter_frame_gap_p95_ms": percentile(&gaps, 95),
        "max_inter_frame_gap_ms": gaps.last()
    });
    let directory = directory.to_owned();
    tokio::task::spawn_blocking(move || -> Result<()> {
        let mut snapshots = Vec::new();
        for frame in references {
            let stem = format!("{}-{}", frame.display_id, frame.pts_us);
            let path = format!("decoded/{stem}.png");
            crate::validation::snapshot(&directory.join(&path), &frame)?;
            snapshots.push(json!({
                "raw": format!("raw/{stem}.bgra"),
                "decoded": path,
                "timecode_ms": timecode(&frame),
                "initial": Arc::ptr_eq(&initial, &frame)
            }));
        }
        result["references"] = snapshots.into();
        std::fs::write(
            directory.join("measurement.json"),
            serde_json::to_vec_pretty(&result)?,
        )?;
        Ok(())
    })
    .await?
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn timing_stream_comes_from_the_requested_app_even_when_titles_match() {
        let timing = |stream_id| kd_sdk::AppViewWindow {
            title: "Latency".into(),
            stream_id,
            ..Default::default()
        };
        let lists = BTreeMap::from([
            (
                0,
                AppViewWindows {
                    windows: vec![timing(Some(14))],
                    ..Default::default()
                },
            ),
            (
                2,
                AppViewWindows {
                    windows: vec![timing(None), timing(Some(21))],
                    ..Default::default()
                },
            ),
        ]);
        assert_eq!(timing_window_stream(&lists, 0), Some(14));
        assert_eq!(timing_window_stream(&lists, 2), Some(21));
        assert_eq!(timing_window_stream(&lists, 3), None);
    }

    #[test]
    fn timecode_works_at_both_backing_scales_and_rejects_corrupt_bits() {
        let timestamp = [1, 35, 69, 103, 137];
        let fields = [0xa7, 1, 35, 69, 103, 137, crc8(&timestamp)];
        for scale in [1, 2] {
            let stride = FIXTURE_WIDTH * scale + 32;
            let height = FIXTURE_HEIGHT * scale;
            let mut luma = vec![16; stride * height];
            let x = 28 * scale;
            let y = 28 * scale;
            for (index, byte) in fields.into_iter().enumerate() {
                for bit in 0..8 {
                    luma[y * stride + x + (index * 8 + bit) * 8 * scale] =
                        if byte & (0x80 >> bit) == 0 { 16 } else { 235 };
                }
            }
            assert_eq!(
                read_timecode(FIXTURE_WIDTH * scale, height, &luma, stride),
                Some(0x01_23_45_67_89)
            );
            luma[y * stride + x + 8 * 8 * scale] = 235;
            assert_eq!(
                read_timecode(FIXTURE_WIDTH * scale, height, &luma, stride),
                None
            );
        }
    }

    #[test]
    fn latency_percentiles_use_nearest_rank() {
        let samples: Vec<_> = (1..=100).map(f64::from).collect();
        assert_eq!(percentile(&samples, 50), Some(50.0));
        assert_eq!(percentile(&samples, 95), Some(95.0));
        assert_eq!(percentile(&samples, 99), Some(99.0));
        assert_eq!(percentile(&[], 50), None);
    }
}
