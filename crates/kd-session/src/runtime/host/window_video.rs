use std::time::Duration;

use futures::FutureExt;
use kd_capture::{Frame, FrameReceiver, popup_trace};
use kd_proto::v1::{AppViewWindowPresence as Presence, AppViewWindowVisibility};
use tokio::time::{Instant, sleep_until};

use super::MessageSender;

const QUIET: Duration = Duration::from_millis(250);
const FOREGROUND_FPS: u32 = 60;
const BACKGROUND_FPS: u32 = 15;
const HIDDEN_FPS: u32 = 1;

pub(super) fn presence_from_report(update: &AppViewWindowVisibility, negotiated: bool) -> Presence {
    if negotiated && update.presence() != Presence::Unspecified {
        update.presence()
    } else if update.visible {
        Presence::Foreground
    } else {
        Presence::Hidden
    }
}

pub(super) fn limit_fps(presence: Presence, fps: u32) -> u32 {
    fps.min(match presence {
        Presence::Unspecified | Presence::Foreground => FOREGROUND_FPS,
        Presence::Background => BACKGROUND_FPS,
        Presence::Hidden => HIDDEN_FPS,
    })
}

/// Encodes the latest distinct window pixels and sends a single keyframe after motion stops.
pub(super) struct WindowVideo {
    latest: Option<Frame>,
    changed: bool,
    settle_at: Option<Instant>,
    submitted: Option<Instant>,
    pub(super) presence: Presence,
    fps: u32,
    pub(super) traced_popup: bool,
    pub(super) stage: Option<(u64, u64)>,
}

impl WindowVideo {
    pub(super) fn new(presence: Presence) -> Self {
        Self {
            latest: None,
            changed: false,
            settle_at: None,
            submitted: None,
            presence,
            fps: limit_fps(presence, FOREGROUND_FPS),
            traced_popup: false,
            stage: None,
        }
    }

    pub(super) fn reset(&mut self) {
        self.latest = None;
        self.changed = false;
        self.settle_at = None;
        self.submitted = None;
    }

    pub(super) fn set_stage(&mut self, stage: (u64, u64)) -> bool {
        let changed = self.stage.replace(stage) != Some(stage);
        if changed {
            self.reset();
        }
        changed
    }

    pub(super) fn generation(&self) -> u64 {
        self.stage.map_or(0, |(generation, _)| generation)
    }

    pub(super) fn set_rate(&mut self, fps: u32) {
        self.fps = fps;
    }

    /// Returns whether the window needs an immediate keyframe.
    pub(super) fn set_presence(&mut self, presence: Presence) -> bool {
        let restored = self.presence == Presence::Hidden && presence != Presence::Hidden;
        self.presence = presence;
        restored
    }

    pub(super) fn request_keyframe(&mut self) {
        if self.presence != Presence::Hidden {
            self.submitted = None;
        }
    }

    pub(super) fn popup_sample(&self, frame: &Frame) -> Option<std::time::Instant> {
        if !self.traced_popup && popup_trace::enabled() && popup_trace::in_capture(frame) {
            return self.latest.as_ref().map(|sample| sample.timestamp);
        }
        None
    }

    fn observe(&mut self, frame: Frame, now: Instant) {
        if self.latest.as_ref().is_some_and(|previous| {
            (frame.width, frame.height, frame.stride, frame.format)
                == (
                    previous.width,
                    previous.height,
                    previous.stride,
                    previous.format,
                )
                && frame.data == previous.data
        }) {
            return;
        }
        self.latest = Some(frame);
        self.changed = true;
        self.settle_at = self.stage.is_none().then_some(now + QUIET);
    }

    fn deadline(&self, keyframe: bool, now: Instant) -> Option<Instant> {
        self.latest.as_ref()?;
        let paced = self.submitted.map_or(now, |previous| {
            if self.fps == FOREGROUND_FPS && self.changed {
                // Screen capture already supplies at most 60 Hz. Avoid adding
                // a timer to frames delivered a little ahead of that cadence.
                now
            } else {
                let interval = Duration::from_secs(1) / self.fps;
                previous
                    + if keyframe && !self.changed {
                        interval.max(QUIET)
                    } else {
                        interval
                    }
            }
        });
        if keyframe || self.changed {
            return Some(paced);
        }
        if self.presence != Presence::Hidden {
            return self.settle_at.map(|settle| settle.max(paced));
        }
        None
    }

    fn submit(&mut self, keyframe: bool, now: Instant) -> (Frame, bool) {
        let mut frame = self.latest.as_ref().expect("ready window frame").clone();
        let refresh = keyframe
            || self.presence != Presence::Hidden && self.settle_at.is_some_and(|at| now >= at);
        if refresh {
            self.settle_at = None;
            frame.timestamp = now.into_std();
        }
        self.submitted = Some(now);
        self.changed = false;
        (frame, refresh)
    }

    pub(super) async fn next(
        &mut self,
        frames: &mut FrameReceiver,
        output: &MessageSender,
        keyframe: bool,
    ) -> Option<(Frame, bool)> {
        loop {
            let deadline = self.deadline(keyframe, Instant::now());
            tokio::select! {
                biased;
                () = async {
                    let deadline = deadline.expect("active deadline");
                    if deadline > Instant::now() {
                        sleep_until(deadline).await;
                    }
                    output.wait_for_video_queue(1).await;
                }, if deadline.is_some() => {
                    if let Some(frame) = frames.recv_with_layout().now_or_never() {
                        let (frame, generation) = frame?;
                        if generation == self.generation() {
                            self.observe(frame, Instant::now());
                        }
                    }
                    return Some(self.submit(keyframe, Instant::now()));
                },
                frame = frames.recv_with_layout() => {
                    let (frame, generation) = frame?;
                    if generation == self.generation() {
                        self.observe(frame, Instant::now());
                    }
                },
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use kd_capture::{CpuFrame, PixelFormat};

    fn pixels(value: u8, now: Instant) -> Frame {
        CpuFrame {
            width: 2,
            height: 2,
            stride: 8,
            format: PixelFormat::Bgra,
            data: vec![value; 16].into(),
            timestamp: now.into_std(),
            dirty_rects: None,
        }
        .into()
    }

    #[test]
    fn static_window_sends_only_its_initial_keyframe() {
        let now = Instant::now();
        let mut video = WindowVideo::new(Presence::Foreground);
        video.observe(pixels(1, now), now);
        assert_eq!(video.deadline(true, now), Some(now));
        assert!(video.submit(true, now).1);
        video.observe(pixels(1, now + QUIET), now + QUIET);
        assert_eq!(video.deadline(false, now + QUIET), None);
    }

    #[test]
    fn shared_stage_stays_quiet_after_motion_and_accepts_new_layout_for_same_pixels() {
        let now = Instant::now();
        let mut video = WindowVideo::new(Presence::Background);
        assert!(video.set_stage((11, 400)));
        video.observe(pixels(1, now), now);
        assert!(video.submit(true, now).1);
        let changed = now + Duration::from_millis(100);
        video.observe(pixels(2, changed), changed);
        assert!(!video.submit(false, changed).1);
        assert_eq!(video.deadline(false, changed + QUIET), None);
        assert!(video.set_stage((12, 400)));
        assert!(video.latest.is_none());
        video.observe(pixels(2, changed), changed);
        assert_eq!(video.deadline(true, changed), Some(changed));
    }

    #[test]
    fn motion_in_one_pixel_is_eligible_on_every_capture_at_full_rate() {
        let mut video = WindowVideo::new(Presence::Foreground);
        let start = Instant::now();
        for tick in 0..60 {
            let now = start + Duration::from_micros(tick * 16_666);
            let mut frame = pixels(0, now);
            let mut data = [0; 16];
            data[12] = tick as u8;
            frame.data = data.to_vec().into();
            video.observe(frame, now);
            assert_eq!(video.deadline(tick == 0, now), Some(now));
            assert_eq!(video.submit(tick == 0, now).0.data[12], tick as u8);
        }
    }

    #[test]
    fn refreshes_once_after_the_last_distinct_frame() {
        let now = Instant::now();
        let mut video = WindowVideo::new(Presence::Foreground);
        video.observe(pixels(1, now), now);
        video.submit(true, now);
        let changed = now + Duration::from_millis(20);
        video.observe(pixels(2, changed), changed);
        assert!(!video.submit(false, changed).1);
        video.observe(pixels(2, changed + QUIET / 2), changed + QUIET / 2);
        let settled = changed + QUIET;
        assert_eq!(video.deadline(false, changed), Some(settled));
        let (frame, refresh) = video.submit(false, settled);
        assert!(refresh);
        assert_eq!(frame.data[0], 2);
        assert_eq!(frame.timestamp, settled.into_std());
        assert_eq!(video.deadline(false, settled), None);
    }

    #[test]
    fn window_presence_caps_capture_and_restores_latest_pixels_immediately() {
        let now = Instant::now();
        for (presence, fps) in [(Presence::Foreground, 60), (Presence::Background, 15)] {
            assert_eq!(limit_fps(presence, 60), fps);
            assert_eq!(limit_fps(presence, 10), 10);
            let mut video = WindowVideo::new(presence);
            video.observe(pixels(1, now), now);
            video.submit(true, now);
            assert!(!video.set_presence(Presence::Hidden));
            video.set_rate(limit_fps(Presence::Hidden, 60));
            assert_eq!(video.fps, 1);
            let changed = now + Duration::from_millis(16);
            video.observe(pixels(2, changed), changed);
            assert_eq!(
                video.deadline(false, changed),
                Some(now + Duration::from_secs(1))
            );
            assert!(video.set_presence(presence));
            video.set_rate(fps);
            video.request_keyframe();
            assert_eq!(video.deadline(true, changed), Some(changed));
            let (frame, refresh) = video.submit(true, changed);
            assert_eq!(frame.data[0], 2);
            assert!(refresh);
            assert_eq!(video.deadline(false, changed), None);
        }
    }

    #[test]
    fn old_visibility_reports_fall_back_to_foreground_and_hidden() {
        for (visible, expected) in [(true, Presence::Foreground), (false, Presence::Hidden)] {
            let mut update = AppViewWindowVisibility {
                visible,
                ..Default::default()
            };
            assert_eq!(presence_from_report(&update, true), expected);
            update.presence = Presence::Background as i32;
            assert_eq!(presence_from_report(&update, false), expected);
            assert_eq!(presence_from_report(&update, true), Presence::Background);
        }
    }
}
