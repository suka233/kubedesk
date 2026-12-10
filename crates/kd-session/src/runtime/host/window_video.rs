use std::time::Duration;

use futures::FutureExt;
use kd_capture::{Frame, FrameReceiver, popup_trace};
use tokio::time::{Instant, sleep_until};

use super::MessageSender;

const QUIET: Duration = Duration::from_millis(250);
const HIDDEN_FPS: u32 = 3;

/// Encodes the latest distinct window pixels and sends a single keyframe after motion stops.
pub(super) struct WindowVideo {
    latest: Option<Frame>,
    changed: bool,
    settle_at: Option<Instant>,
    submitted: Option<Instant>,
    visible: bool,
    fps: u32,
    pub(super) traced_popup: bool,
}

impl WindowVideo {
    pub(super) fn new(visible: bool) -> Self {
        Self {
            latest: None,
            changed: false,
            settle_at: None,
            submitted: None,
            visible,
            fps: 60,
            traced_popup: false,
        }
    }

    pub(super) fn reset(&mut self) {
        self.latest = None;
        self.changed = false;
        self.settle_at = None;
        self.submitted = None;
    }

    /// Returns the encoder's effective rate, so the bitrate can follow the frame rate.
    pub(super) fn set_rate(&mut self, fps: u32) -> u32 {
        self.fps = if self.visible {
            fps
        } else {
            fps.min(HIDDEN_FPS)
        };
        self.fps
    }

    /// Returns whether the window needs an immediate keyframe.
    pub(super) fn set_visible(&mut self, visible: bool) -> bool {
        let restored = !self.visible && visible;
        self.visible = visible;
        if restored {
            self.submitted = None;
        }
        restored
    }

    pub(super) fn request_keyframe(&mut self) {
        if self.visible {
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
        self.settle_at = Some(now + QUIET);
    }

    fn deadline(&self, keyframe: bool, now: Instant) -> Option<Instant> {
        self.latest.as_ref()?;
        let paced = self.submitted.map_or(now, |previous| {
            if self.fps == 60 && self.changed {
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
        if self.visible {
            return self.settle_at.map(|settle| settle.max(paced));
        }
        None
    }

    fn submit(&mut self, keyframe: bool, now: Instant) -> (Frame, bool) {
        let mut frame = self.latest.as_ref().expect("ready window frame").clone();
        let refresh = keyframe || self.visible && self.settle_at.is_some_and(|at| now >= at);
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
                    if let Some(frame) = frames.recv().now_or_never() {
                        self.observe(frame?, Instant::now());
                    }
                    return Some(self.submit(keyframe, Instant::now()));
                },
                frame = frames.recv() => self.observe(frame?, Instant::now()),
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use kd_capture::PixelFormat;

    fn pixels(value: u8, now: Instant) -> Frame {
        Frame {
            width: 2,
            height: 2,
            stride: 8,
            format: PixelFormat::Bgra,
            data: vec![value; 16].into(),
            timestamp: now.into_std(),
            dirty_rects: None,
        }
    }

    #[test]
    fn static_window_sends_only_its_initial_keyframe() {
        let now = Instant::now();
        let mut video = WindowVideo::new(true);
        video.observe(pixels(1, now), now);
        assert_eq!(video.deadline(true, now), Some(now));
        assert!(video.submit(true, now).1);
        video.observe(pixels(1, now + QUIET), now + QUIET);
        assert_eq!(video.deadline(false, now + QUIET), None);
    }

    #[test]
    fn motion_in_one_pixel_is_eligible_on_every_capture_at_full_rate() {
        let mut video = WindowVideo::new(true);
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
        let mut video = WindowVideo::new(true);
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
    fn hidden_window_is_paced_and_restores_latest_pixels_immediately() {
        let now = Instant::now();
        let mut video = WindowVideo::new(true);
        video.observe(pixels(1, now), now);
        video.submit(true, now);
        assert!(!video.set_visible(false));
        assert_eq!(video.set_rate(60), 3);
        let changed = now + Duration::from_millis(16);
        video.observe(pixels(2, changed), changed);
        assert_eq!(
            video.deadline(false, changed),
            Some(now + Duration::from_secs(1) / 3)
        );
        let later = changed + Duration::from_millis(100);
        video.observe(pixels(3, later), later);
        assert!(video.set_visible(true));
        assert_eq!(video.set_rate(60), 60);
        assert_eq!(video.deadline(true, later), Some(later));
        let (frame, refresh) = video.submit(true, later);
        assert_eq!(frame.data[0], 3);
        assert!(refresh);
        assert_eq!(video.deadline(false, later), None);
    }
}
