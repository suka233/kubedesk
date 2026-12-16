use kd_proto::v1::{self as wire, DisplayStreamStatus as Status, session_message::Payload};

use super::*;

impl HostSession {
    pub(super) fn multi_display(&self) -> bool {
        self.session
            .ready()
            .expect("authenticated")
            .negotiated
            .features
            .contains(&wire::Feature::MultiDisplay)
    }

    pub(super) async fn display_failure(&self, id: u64, status: Status) -> Result<()> {
        self.session
            .control_sender()
            .send(message(Payload::DisplayStreamFailure(
                wire::DisplayStreamFailure {
                    display_id: id,
                    status: status as i32,
                },
            )))
            .await
    }

    pub(super) async fn subscribe_displays(
        &mut self,
        requested: &[u64],
        captures: &mut Vec<Capture>,
        outputs: &mut HashMap<u64, VideoOutput>,
        congestion: &CongestionController,
    ) -> Result<()> {
        let requested: Vec<_> = requested
            .iter()
            .copied()
            .filter(|&id| !self.app_window_excluded(id))
            .collect();
        captures.retain(|active| {
            requested.contains(&active.id)
                && (self.app_view_paused(active.id)
                    || active.ended
                        && self.displays.is_app_view_window(active.id)
                        && active
                            ._app_view
                            .as_ref()
                            .is_some_and(|stream| stream.error().is_some())
                        && self.app_window_capture_is_current(active.id, active._app_view.as_ref())
                    || active.recovering_from_lock
                        && active.ended
                        && self.displays.get(active.id).is_some()
                    || !active.ended
                        && self.displays.get(active.id).is_some_and(|display| {
                            (self.displays.is_app_view_window(active.id)
                                && self.window_for_stream(active.id).is_some()
                                && (active._app_view.is_none()
                                    || self.app_window_capture_is_current(
                                        active.id,
                                        active._app_view.as_ref(),
                                    ))
                                || (display.width, display.height) == active.dimensions
                                    && !self.displays.is_app_view_window(active.id))
                                && active
                                    .shared
                                    .as_ref()
                                    .is_none_or(|stream| stream.matches(display))
                        }))
        });
        let total_area = requested
            .iter()
            .filter_map(|&id| {
                let display = self.displays.get(id)?;
                Some(self.app_stage_stream(id).map_or_else(
                    || u64::from(display.width) * u64::from(display.height),
                    |(_, area)| area,
                ))
            })
            .sum();
        for &id in &requested {
            if captures.iter().any(|capture| capture.id == id) {
                continue;
            }
            let Some(display) = self.displays.get(id) else {
                self.display_failure(id, Status::DisplayNotFound).await?;
                continue;
            };
            let dimensions = (display.width, display.height);
            let app_window = self.displays.is_app_view_window(id);
            let stage = self.app_stage_stream(id);
            let text = app_window && !LatencyReferences::baseline_requested();
            let congestion = congestion.for_display(id, text);
            let rate = display_rate(
                &congestion.sample,
                stage.map_or(
                    u64::from(display.width) * u64::from(display.height),
                    |(_, area)| area,
                ),
                total_area,
            );
            let desktop = self.desktop_video(id);
            // App capture can obtain and retain its first frame while the encoder opens.
            let app_stream = self
                .displays
                .is_app_view(id)
                .then(|| self.app_view_stream(id));
            let (codec, encoder) = match self
                .create_display_encoder(id, dimensions, &congestion, rate.bitrate_bps, desktop)
                .await
            {
                Ok(encoder) => encoder,
                Err(error) => {
                    tracing::warn!(display_id = id, %error, "could not start display encoder");
                    self.display_failure(id, Status::EncodeFailed).await?;
                    continue;
                }
            };
            let demand = FrameDemand {
                target_fps: congestion.capture_fps(),
                accepts_native: encoder.accepts_native(),
            };
            let (mut frames, source, shared, app_view) = if let Some(stream) = app_stream {
                match stream {
                    Ok(stream) => (
                        VideoFrames::Local(stream.frames.subscribe()),
                        None,
                        None,
                        Some(stream),
                    ),
                    Err(error) => {
                        tracing::warn!(display_id = id, %error, "could not start app view capture");
                        if !app_window {
                            self.display_failure(id, Status::CaptureFailed).await?;
                            continue;
                        }
                        // Keep the subscription and report failure from the video loop,
                        // after the controller has received the window inventory.
                        (
                            VideoFrames::Local(kd_capture::frame_channel().1),
                            None,
                            None,
                            None,
                        )
                    }
                }
            } else if let Some(desktop) = desktop {
                match desktop.start(&display.id, demand.target_fps, true) {
                    Ok(capture) => (VideoFrames::Desktop(capture), None, None, None),
                    Err(error) => {
                        tracing::warn!(display_id = id, %error, "could not start display capture");
                        self.display_failure(id, Status::CaptureFailed).await?;
                        continue;
                    }
                }
            } else if let Some((frames, shared)) = self.shared_capture(display, demand) {
                (VideoFrames::Local(frames), None, Some(shared), None)
            } else {
                let Some(mut source) = self.resources.capturer.independent_display_capturer()
                else {
                    self.display_failure(id, Status::Unavailable).await?;
                    continue;
                };
                match source.start(
                    &display.id,
                    CaptureOptions {
                        target_fps: demand.target_fps,
                        ..Default::default()
                    },
                ) {
                    Ok(frames) => (VideoFrames::Local(frames), Some(source), None, None),
                    Err(error) => {
                        tracing::warn!(display_id = id, %error, "could not start display capture");
                        self.display_failure(id, Status::CaptureFailed).await?;
                        continue;
                    }
                }
            };
            if !self.displays.is_app_view(id)
                && let VideoFrames::Local(frames) = &mut frames
            {
                frames.set_demand(demand);
            }
            let direct_capture_fps = (source.is_some()
                || matches!(frames, VideoFrames::Desktop(_)))
            .then_some(demand.target_fps);
            self.video_output(id, outputs).await?;
            captures.push(Capture {
                id,
                codec,
                frames,
                encoder,
                encoder_rebuild: None,
                encoder_retries: 0,
                congestion,
                dimensions,
                last_pts: -1,
                need_keyframe: true,
                ended: false,
                recovering_from_lock: false,
                workspace_input_id: 0,
                first: None,
                last_frame: None,
                bitrate_hint: 0,
                tried_overload_switch: false,
                source,
                direct_capture_fps,
                shared,
                _app_view: app_view,
                app_window_state: app_window.then_some(AppWindowCaptureState::Starting),
                window_video: (text || stage.is_some()).then(|| {
                    let mut video = WindowVideo::new(self.app_window_presence(id));
                    if let Some(stage) = stage {
                        video.set_stage(stage);
                    }
                    video
                }),
                latency_references: app_window
                    .then(LatencyReferences::from_environment)
                    .flatten(),
                #[cfg(feature = "workspace")]
                worker: None,
            });
        }
        captures.sort_by_key(|capture| requested.iter().position(|id| *id == capture.id));
        apply_display_rates(captures);
        Ok(())
    }

    pub(super) fn update_stage_video(&self, captures: &mut [Capture]) {
        for capture in captures.iter_mut() {
            if let Some(stage) = self.app_stage_stream(capture.id)
                && let Some(video) = &mut capture.window_video
            {
                let changed = video.set_stage(stage);
                let restored = video.set_presence(self.app_window_presence(capture.id));
                if changed || restored {
                    capture.request_keyframe();
                }
            }
        }
        apply_display_rates(captures);
    }
}

pub(super) fn apply_display_rates(captures: &mut [Capture]) {
    let allocation = DisplayRateAllocation::new(captures);
    for capture in captures {
        capture.set_rate(&capture.rate(allocation));
    }
}

#[derive(Clone, Copy, Default)]
pub(super) struct DisplayRateAllocation {
    total_area: u64,
    foreground_area: u64,
    released_bps: u64,
}

impl DisplayRateAllocation {
    pub(super) fn new(captures: &[Capture]) -> Self {
        let mut allocation = Self {
            total_area: captures.iter().map(Capture::area).sum(),
            ..Self::default()
        };
        for capture in captures {
            let area = capture.area();
            if let Some(window) = &capture.window_video {
                if window.presence == wire::AppViewWindowPresence::Foreground {
                    allocation.foreground_area += area;
                } else {
                    let baseline =
                        display_rate(&capture.congestion.sample, area, allocation.total_area);
                    let fps = window_video::limit_fps(window.presence, baseline.fps);
                    allocation.released_bps +=
                        baseline.bitrate_bps - bitrate_at_fps(&baseline, fps);
                }
            }
        }
        allocation
    }

    pub(super) fn rate(
        self,
        sample: &CongestionSample,
        area: u64,
        presence: Option<wire::AppViewWindowPresence>,
    ) -> CongestionSample {
        let mut rate = display_rate(sample, area, self.total_area);
        if let Some(presence) = presence {
            let fps = window_video::limit_fps(presence, rate.fps);
            rate.bitrate_bps = bitrate_at_fps(&rate, fps);
            rate.fps = fps;
            if presence == wire::AppViewWindowPresence::Foreground && self.foreground_area != 0 {
                // Redistribute only the share released by the window frame caps.
                let extra = self.released_bps * area / self.foreground_area;
                rate.bitrate_bps = (rate.bitrate_bps + extra).min(sample.bitrate_bps);
            }
        }
        rate
    }
}

fn bitrate_at_fps(sample: &CongestionSample, fps: u32) -> u64 {
    sample.bitrate_bps * u64::from(fps) / u64::from(sample.fps)
}

pub(super) fn display_rate(
    sample: &CongestionSample,
    area: u64,
    total_area: u64,
) -> CongestionSample {
    let mut target = sample.clone();
    if total_area > 0 {
        target.bitrate_bps =
            ((u128::from(sample.bitrate_bps) * u128::from(area)) / u128::from(total_area)) as u64;
    }
    target
}

pub(super) async fn next_video(
    single: &mut Option<Capture>,
    captures: &mut [Capture],
    outputs: &HashMap<u64, VideoOutput>,
    next: usize,
    timing: &super::super::diagnostics::Timing,
    capture_frames: bool,
) -> (u64, VideoEvent) {
    if let Some(active) = single {
        return active
            .next_video(&outputs[&active.id], timing, capture_frames)
            .await;
    }
    if captures.is_empty() {
        return std::future::pending().await;
    }
    let index = next % captures.len();
    let (before, after) = captures.split_at_mut(index);
    let futures = after.iter_mut().chain(before).map(|capture| {
        let output = &outputs[&capture.id];
        Box::pin(capture.next_video(output, timing, capture_frames))
    });
    futures::future::select_all(futures).await.0
}

#[cfg(test)]
mod tests {
    use super::*;
    use wire::AppViewWindowPresence::{Background, Foreground, Hidden};

    #[test]
    fn foreground_receives_the_bitrate_released_by_slower_windows() {
        let sample = CongestionSample {
            bitrate_bps: 8_000_000,
            fps: 60,
            ..CongestionController::default().sample
        };
        let area = 100;
        let equal_share = display_rate(&sample, area, 4 * area);
        let released = 2 * equal_share.bitrate_bps
            - bitrate_at_fps(&equal_share, 15)
            - bitrate_at_fps(&equal_share, 1);
        let allocation = DisplayRateAllocation {
            total_area: 4 * area,
            foreground_area: area,
            released_bps: released,
        };
        let foreground = allocation.rate(&sample, area, Some(Foreground));
        let background = allocation.rate(&sample, area, Some(Background));
        let hidden = allocation.rate(&sample, area, Some(Hidden));
        let desktop = allocation.rate(&sample, area, None);
        assert_eq!((foreground.fps, background.fps, hidden.fps), (60, 15, 1));
        assert_eq!(foreground.bitrate_bps, 5_466_667);
        assert_eq!(desktop.bitrate_bps, equal_share.bitrate_bps);
        assert_eq!(
            foreground.bitrate_bps
                + background.bitrate_bps
                + hidden.bitrate_bps
                + desktop.bitrate_bps,
            sample.bitrate_bps
        );
    }
}
