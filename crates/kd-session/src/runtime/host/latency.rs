use std::{fs::File, io::Write, path::PathBuf};

use kd_capture::{Frame, PixelFormat};

/// Opt-in local references for the window-stream benchmark.
pub(super) struct LatencyReferences {
    directory: PathBuf,
    previous_pts: Option<i64>,
    saved: u8,
}

impl LatencyReferences {
    pub(super) fn baseline_requested() -> bool {
        std::env::var_os("KD_APP_VIEW_LATENCY_RAW").is_some()
            && std::env::var_os("KD_APP_VIEW_LATENCY_BASELINE").is_some_and(|value| value == "1")
    }

    pub(super) fn from_environment() -> Option<Self> {
        Some(Self {
            directory: std::env::var_os("KD_APP_VIEW_LATENCY_RAW")?.into(),
            previous_pts: None,
            saved: 0,
        })
    }

    pub(super) fn capture(&mut self, stream: u64, frame: &Frame, pts: i64, keyframe: bool) {
        let spacing_us = if keyframe { 200_000 } else { 1_000_000 };
        if self.saved == 32
            || self
                .previous_pts
                .is_some_and(|previous| pts - previous < spacing_us)
        {
            return;
        }
        let path = self.directory.join(format!("{stream}-{pts}.bgra"));
        // Reserve the name before encoding so the local controller can identify this PTS.
        let mut file = match File::create_new(&path) {
            Ok(file) => file,
            Err(error) => {
                tracing::warn!(%error, "could not create raw window reference");
                return;
            }
        };
        self.saved += 1;
        self.previous_pts = Some(pts);
        let frame = frame.clone();
        tokio::task::spawn_blocking(move || {
            let result = (|| -> Result<(), Box<dyn std::error::Error>> {
                let frame = frame.converted(PixelFormat::Bgra)?;
                writeln!(file, "{} {} {}", frame.width, frame.height, frame.stride)?;
                file.write_all(&frame.data)?;
                Ok(())
            })();
            if let Err(error) = result {
                tracing::warn!(%error, "could not save raw window reference");
            }
        });
    }
}
