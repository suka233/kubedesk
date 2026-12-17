use std::{
    collections::VecDeque,
    time::{Duration, Instant},
};

use kd_proto::v1::{QualityPreset, QualityRequest};

use crate::{Error, Result};

/// Negotiated game-mode availability, suggestion and requested quality targets.
#[derive(Clone, Copy, Debug, Default, Eq, PartialEq)]
pub struct GameModeStatus {
    /// Both peers negotiated game mode for this connection.
    pub supported: bool,
    /// This connection has qualified for a low-latency suggestion.
    pub suggested: bool,
    /// The viewer has requested and not yet disabled game quality.
    pub enabled: bool,
    /// Configured game ceiling, not measured or adapted FPS.
    pub target_fps: u32,
    /// Configured game bitrate ceiling in decimal kilobits per second.
    pub max_bitrate_kbps: u32,
    /// Signed relative movement is available on both sides.
    pub relative_mouse_supported: bool,
}

/// Selects the game bitrate ceiling for a display's physical pixel dimensions.
pub fn game_mode_bitrate_kbps(width: u32, height: u32) -> u32 {
    match (width.max(height), width.min(height)) {
        (..=1920, ..=1080) => 30_000,
        (..=2560, ..=1440) => 50_000,
        _ => 80_000,
    }
}

pub(super) fn max_game_fps(second_screen: bool) -> u32 {
    if second_screen { 144 } else { 120 }
}

pub(super) fn validate_quality(
    request: &QualityRequest,
    supported: bool,
    second_screen: bool,
) -> Result<(u32, u64)> {
    if request.game_mode && !supported {
        return Err(Error::Unsupported("game mode"));
    }
    let max_fps = if request.game_mode {
        max_game_fps(second_screen)
    } else {
        60
    };
    if request.target_fps > max_fps || request.max_bitrate_bps > 100_000_000 {
        return Err(Error::Protocol("quality target exceeds limits"));
    }
    let preset = QualityPreset::try_from(request.preset)
        .map_err(|_| Error::Protocol("invalid quality preset"))?;
    let (fps, bitrate) = match preset {
        QualityPreset::Low => (15, 1_000_000),
        QualityPreset::High => (60, 8_000_000),
        _ => (30, 4_000_000),
    };
    Ok((
        if request.target_fps == 0 {
            fps
        } else {
            request.target_fps
        },
        if request.max_bitrate_bps == 0 {
            bitrate
        } else {
            request.max_bitrate_bps.max(1_000)
        },
    ))
}

#[derive(Default)]
pub(super) struct Suggestion {
    generation: Option<u64>,
    samples: VecDeque<(Instant, Duration)>,
    low_since: Option<Instant>,
}

impl Suggestion {
    pub(super) fn observe(
        &mut self,
        now: Instant,
        direct: bool,
        generation: u64,
        rtt: Option<Duration>,
    ) -> bool {
        const WINDOW: Duration = Duration::from_secs(5);
        const MAX_SAMPLE_GAP: Duration = Duration::from_millis(1500);
        if !direct
            || self.generation != Some(generation)
            || self
                .samples
                .back()
                .is_some_and(|(last, _)| now.duration_since(*last) > MAX_SAMPLE_GAP)
        {
            self.samples.clear();
            self.low_since = None;
            self.generation = Some(generation);
        }
        let Some(rtt) = rtt.filter(|rtt| direct && !rtt.is_zero()) else {
            return false;
        };
        self.samples.push_back((now, rtt));
        self.samples
            .retain(|(at, _)| now.duration_since(*at) <= WINDOW);
        let mut ordered: Vec<_> = self.samples.iter().map(|(_, value)| *value).collect();
        ordered.sort_unstable();
        let middle = ordered.len() / 2;
        let lower = ordered[(ordered.len() - 1) / 2];
        let median = lower + (ordered[middle] - lower) / 2;
        if median > Duration::from_millis(10) {
            self.low_since = None;
            return false;
        }
        now.duration_since(*self.low_since.get_or_insert(now)) >= WINDOW
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn resolution_caps_include_portrait_and_boundaries() {
        for (width, height, expected) in [
            (1920, 1080, 30_000),
            (1080, 1920, 30_000),
            (1921, 1080, 50_000),
            (2560, 1440, 50_000),
            (2560, 1441, 80_000),
            (3440, 1440, 80_000),
        ] {
            assert_eq!(game_mode_bitrate_kbps(width, height), expected);
        }
    }

    #[test]
    fn suggestion_requires_five_seconds_of_fresh_low_median_on_one_direct_path() {
        let mut suggestion = Suggestion::default();
        let start = Instant::now();
        let now = |tick: u64| start + Duration::from_millis(tick * 500);
        let low = Some(Duration::from_millis(10));
        let high = Some(Duration::from_millis(30));
        for tick in 0..15 {
            assert!(!suggestion.observe(now(tick), false, 0, low));
        }
        for tick in 15..23 {
            assert!(!suggestion.observe(now(tick), true, 1, low));
        }
        for tick in 23..33 {
            assert!(!suggestion.observe(now(tick), true, 2, if tick == 27 { high } else { low }));
        }
        assert!(suggestion.observe(now(33), true, 2, low));
        assert!(!suggestion.observe(now(37), true, 2, low));
        for tick in 38..49 {
            assert!(!suggestion.observe(now(tick), true, 2, high));
        }
    }
}
