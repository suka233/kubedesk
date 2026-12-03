use super::*;

const STARTUP_SAMPLE_COUNT: usize = 3;

type SampleStatusAndSize = (Option<isize>, Option<(usize, usize)>);

#[derive(Default)]
struct StartupSamples {
    status_and_sizes: Vec<SampleStatusAndSize>,
    copied_frame_sizes: Vec<(u32, u32)>,
}

pub(super) struct Diagnostics {
    display_id: u32,
    pending: Mutex<Option<StartupSamples>>,
}

impl Diagnostics {
    pub(super) fn new(
        display_id: u32,
        display: &SCDisplay,
        info: &DisplayInfo,
        excluded_windows: usize,
    ) -> Self {
        let cg_bounds = CGDisplayBounds(display_id);
        let cg_mode_available = CGDisplayCopyDisplayMode(display_id).is_some();
        // SAFETY: The display is retained from the current ScreenCaptureKit snapshot.
        let sc_bounds = unsafe { display.frame() };
        tracing::info!(
            display_id,
            display_uuid = %info.id,
            ?cg_bounds,
            cg_mode_available,
            ?sc_bounds,
            width = info.width,
            height = info.height,
            excluded_windows,
            "starting matched display capture"
        );
        Self {
            display_id,
            pending: Mutex::new(Some(StartupSamples::default())),
        }
    }

    pub(super) fn record(&self, sample: &CMSampleBuffer, frame: Option<&Frame>) {
        let batch = {
            let mut pending = self
                .pending
                .lock()
                .unwrap_or_else(std::sync::PoisonError::into_inner);
            let Some(samples) = pending.as_mut() else {
                return;
            };
            if samples.status_and_sizes.len() < STARTUP_SAMPLE_COUNT {
                let status = attachments(sample).as_deref().and_then(frame_status);
                // SAFETY: The image buffer is valid for the duration of the sample callback.
                let size = unsafe { sample.image_buffer() }.map(|buffer| {
                    (
                        CVPixelBufferGetWidth(&buffer),
                        CVPixelBufferGetHeight(&buffer),
                    )
                });
                samples.status_and_sizes.push((status, size));
            }
            if let Some(frame) = frame {
                samples.copied_frame_sizes.push((frame.width, frame.height));
            }
            if samples.copied_frame_sizes.len() < STARTUP_SAMPLE_COUNT {
                return;
            }
            pending.take()
        };
        self.log(batch);
    }

    pub(super) fn finish(&self) {
        let batch = self
            .pending
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .take();
        self.log(batch);
    }

    fn log(&self, batch: Option<StartupSamples>) {
        if let Some(samples) = batch {
            tracing::info!(
                display_id = self.display_id,
                sample_status_and_sizes = ?samples.status_and_sizes,
                first_copied_frame_sizes = ?samples.copied_frame_sizes,
                "matched display first screen samples"
            );
        }
    }
}
