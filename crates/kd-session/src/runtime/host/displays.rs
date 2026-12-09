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
        captures.retain(|active| {
            requested.contains(&active.id)
                && (self.app_view_paused(active.id)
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
            .filter_map(|&id| self.displays.get(id))
            .map(|display| u64::from(display.width) * u64::from(display.height))
            .sum();
        for &id in requested {
            if captures.iter().any(|capture| capture.id == id) {
                continue;
            }
            let Some(display) = self.displays.get(id) else {
                self.display_failure(id, Status::DisplayNotFound).await?;
                continue;
            };
            let dimensions = (display.width, display.height);
            let app_window = self.displays.is_app_view_window(id);
            let text = app_window && !LatencyReferences::baseline_requested();
            let congestion = congestion.for_display(id, text);
            let rate = display_rate(
                &congestion.sample,
                u64::from(display.width) * u64::from(display.height),
                total_area,
            );
            let (codec, encoder) = match self.create_display_encoder(id, dimensions, &rate).await {
                Ok(encoder) => encoder,
                Err(error) => {
                    tracing::warn!(display_id = id, %error, "could not start display encoder");
                    self.display_failure(id, Status::EncodeFailed).await?;
                    continue;
                }
            };
            let (frames, source, shared, app_view) = if self.displays.is_app_view(id) {
                match self.app_view_stream(id) {
                    Ok(stream) => (stream.frames.subscribe(), None, None, Some(stream)),
                    Err(error) => {
                        tracing::warn!(display_id = id, %error, "could not start app view capture");
                        if !app_window {
                            self.display_failure(id, Status::CaptureFailed).await?;
                            continue;
                        }
                        // Keep the subscription and report failure from the video loop,
                        // after the controller has received the window inventory.
                        (kd_capture::frame_channel().1, None, None, None)
                    }
                }
            } else if let Some((frames, shared)) = self.shared_capture(display) {
                (frames, None, Some(shared), None)
            } else {
                let Some(mut source) = self.resources.capturer.independent_display_capturer()
                else {
                    self.display_failure(id, Status::Unavailable).await?;
                    continue;
                };
                match source.start(
                    &display.id,
                    CaptureOptions {
                        target_fps: 60,
                        ..Default::default()
                    },
                ) {
                    Ok(frames) => (frames, Some(source), None, None),
                    Err(error) => {
                        tracing::warn!(display_id = id, %error, "could not start display capture");
                        self.display_failure(id, Status::CaptureFailed).await?;
                        continue;
                    }
                }
            };
            self.video_output(id, outputs).await?;
            captures.push(Capture {
                id,
                codec,
                frames,
                encoder,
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
                _source: source,
                shared,
                _app_view: app_view,
                app_window_state: app_window
                    .then_some(AppWindowCaptureState::Starting { retrying: false }),
                window_video: text.then(|| WindowVideo::new(self.app_window_visible(id))),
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

    pub(super) async fn retry_app_window_capture(&self, capture: &mut Capture) -> Result<()> {
        const RETRY_DELAY: Duration = Duration::from_secs(1);
        let id = capture.id;
        let already_reported = match capture.app_window_state {
            Some(AppWindowCaptureState::RetryAt(_)) => {
                match self.app_view_stream(id) {
                    Ok(stream) => {
                        capture.frames = stream.frames.subscribe();
                        capture._app_view = Some(stream);
                        capture.app_window_state =
                            Some(AppWindowCaptureState::Starting { retrying: true });
                        capture.request_keyframe();
                        return Ok(());
                    }
                    Err(error) => {
                        tracing::debug!(display_id = id, %error, "could not restart app view window capture")
                    }
                }
                true
            }
            Some(AppWindowCaptureState::Starting { retrying, .. }) => retrying,
            None => false,
        };
        capture._app_view.take();
        capture.first = None;
        capture.last_frame = None;
        if let Some(window) = &mut capture.window_video {
            window.reset();
        }
        capture.app_window_state = Some(AppWindowCaptureState::RetryAt(
            tokio::time::Instant::now() + RETRY_DELAY,
        ));
        if !already_reported {
            tracing::warn!(
                display_id = id,
                "app view window capture unavailable; retrying"
            );
            self.display_failure(id, Status::CaptureFailed).await?;
        }
        Ok(())
    }
}

pub(super) fn apply_display_rates(captures: &mut [Capture]) {
    let total_area = captures.iter().map(Capture::area).sum();
    for capture in captures {
        capture.set_rate(&capture.rate(total_area));
    }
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
            .next_video(&outputs[&active.id].sender, timing, capture_frames)
            .await;
    }
    if captures.is_empty() {
        return std::future::pending().await;
    }
    let index = next % captures.len();
    let (before, after) = captures.split_at_mut(index);
    let futures = after.iter_mut().chain(before).map(|capture| {
        let output = &outputs[&capture.id].sender;
        Box::pin(capture.next_video(output, timing, capture_frames))
    });
    futures::future::select_all(futures).await.0
}
