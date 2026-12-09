use super::*;

pub(super) async fn changed(changes: &mut Option<watch::Receiver<()>>) {
    if let Some(changes) = changes
        && changes.changed().await.is_ok()
    {
        return;
    }
    std::future::pending().await
}

impl HostSession {
    pub(super) fn read_macos_screen_lock(&self) -> Option<bool> {
        self.features
            .as_ref()
            .and_then(super::super::features::Features::macos_screen_locked)
    }

    pub(super) fn macos_locked(&self) -> bool {
        self.macos_screen_locked == Some(true)
    }

    pub(super) fn poll_screen_lock(
        &mut self,
        capture: &mut Option<Capture>,
        concurrent: &mut [Capture],
    ) -> bool {
        let Some(locked) = self.read_macos_screen_lock() else {
            return false;
        };
        let previous = self.macos_screen_locked.replace(locked);
        if previous == Some(locked) {
            return false;
        }
        tracing::info!(locked, "macOS screen lock state changed");
        if locked {
            if let Err(error) = self.release_input() {
                tracing::debug!(%error, "could not release held input on macOS screen lock");
            }
        } else if previous == Some(true) {
            for active in capture.iter_mut().chain(concurrent) {
                // An SCK stream can stop sending frames while its receiver stays open.
                // Reopen virtual streams after unlock even if no stop callback arrived.
                if self
                    .displays
                    .get(active.id)
                    .is_some_and(|display| display.is_virtual)
                {
                    active.interrupt_for_lock();
                }
            }
        }
        true
    }

    pub(super) async fn resume_lock_captures(
        &mut self,
        video: &mut MatchWindowVideo<'_>,
    ) -> Result<()> {
        if let Some(active) = video
            .capture
            .as_mut()
            .filter(|active| active.awaiting_lock_recovery())
        {
            if self.displays.get(active.id).is_none() {
                video.capture.take();
                self.resources.capturer.stop()?;
            } else {
                match self
                    .select_display(active.id, video.outputs, video.congestion)
                    .await
                {
                    Ok(mut replacement) => {
                        replacement.recovering_from_lock = true;
                        *active = replacement;
                    }
                    Err(Error::Capture(error)) => {
                        tracing::debug!(%error, display_id = active.id, "waiting for capture after macOS screen unlock");
                    }
                    Err(error) => return Err(error),
                }
            }
        }
        video.concurrent.retain(|active| {
            !active.awaiting_lock_recovery() || self.displays.get(active.id).is_some()
        });
        let requested: Vec<_> = video
            .concurrent
            .iter()
            .filter(|active| active.awaiting_lock_recovery())
            .map(|active| active.id)
            .collect();
        if !requested.is_empty() {
            let mut replacements = Vec::new();
            self.subscribe_displays(
                &requested,
                &mut replacements,
                video.outputs,
                &video.congestion.sample(),
            )
            .await?;
            for mut replacement in replacements {
                replacement.recovering_from_lock = true;
                let active = video
                    .concurrent
                    .iter_mut()
                    .find(|active| active.id == replacement.id)
                    .expect("recovering display");
                *active = replacement;
            }
        }
        Ok(())
    }
}

impl Capture {
    fn awaiting_lock_recovery(&self) -> bool {
        self.recovering_from_lock && self.ended
    }

    pub(super) fn interrupt_for_lock(&mut self) {
        self.ended = true;
        self.recovering_from_lock = true;
        self.first = None;
        self.last_frame = None;
        if let Some(window) = &mut self.window_video {
            window.reset();
        }
        if let Some(stream) = self._app_view.take() {
            stream.stop();
        }
        if let Some(stream) = self.shared.take() {
            stream.retire();
        }
        self._source.take();
    }
}
