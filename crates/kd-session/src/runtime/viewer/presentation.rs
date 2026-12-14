use std::{
    collections::HashMap,
    sync::{
        Arc, Mutex, OnceLock,
        atomic::{AtomicI64, Ordering},
    },
    time::{Duration, Instant},
};

use kd_codec::{DecodeTarget, DecoderOutput, NativeDecodedFrame};
use tokio::sync::watch;

use super::{PresentedFrame, app_view::AppViewStageLayout};

/// Decoded frame and metadata for renderers that can use native video surfaces.
pub struct PresentationFrame {
    pub display_id: u64,
    pub path_generation: u64,
    pub width: u32,
    pub height: u32,
    pub pts_us: i64,
    pub decode_time: Duration,
    pub decoded_at: Instant,
    pub encoded_bytes: usize,
    /// Application stage layout of the decoded frame, or zero for other video.
    pub layout_generation: u64,
    pub(super) stage_layout: OnceLock<Arc<AppViewStageLayout>>,
    latest_pts: Arc<AtomicI64>,
    target: Arc<Mutex<DecodeTarget>>,
    surface: Option<NativeDecodedFrame>,
    cpu: OnceLock<Option<Arc<PresentedFrame>>>,
}

impl PresentationFrame {
    pub(super) fn new(
        display_id: u64,
        path_generation: u64,
        output: super::video::Output,
        latest_pts: Arc<AtomicI64>,
        target: Arc<Mutex<DecodeTarget>>,
    ) -> Self {
        let (width, height, pts_us) = output.pixels.geometry();
        let mut frame = Self {
            display_id,
            path_generation,
            width,
            height,
            pts_us,
            decode_time: output.decode_time,
            decoded_at: output.decoded_at,
            encoded_bytes: output.bytes,
            layout_generation: output.layout_generation,
            stage_layout: OnceLock::new(),
            latest_pts,
            target,
            surface: None,
            cpu: OnceLock::new(),
        };
        match output.pixels {
            DecoderOutput::Cpu(pixels) => {
                frame.cpu = OnceLock::from(Some(frame.with_pixels(pixels)))
            }
            DecoderOutput::Native(surface) => frame.surface = Some(surface),
        }
        frame
    }

    fn with_pixels(&self, pixels: kd_codec::DecodedFrame) -> Arc<PresentedFrame> {
        Arc::new(PresentedFrame {
            display_id: self.display_id,
            path_generation: self.path_generation,
            pixels,
            decode_time: self.decode_time,
            decoded_at: self.decoded_at,
            encoded_bytes: self.encoded_bytes,
            layout_generation: self.layout_generation,
        })
    }

    /// The crop inventory verified for these stage pixels.
    pub fn stage_layout(&self) -> Option<&AppViewStageLayout> {
        self.stage_layout.get().map(Arc::as_ref)
    }

    /// True while no newer output from this decoder stream has been produced.
    pub fn is_latest(&self) -> bool {
        self.latest_pts.load(Ordering::Acquire) == self.pts_us
    }

    /// Borrow the decoder surface if native output was negotiated locally.
    pub fn native(&self) -> Option<&NativeDecodedFrame> {
        self.surface.as_ref()
    }

    /// Request system-memory decode after a native surface can no longer be read.
    pub fn request_cpu_output(&self) {
        *self.target.lock().expect("decoder target poisoned") = DecodeTarget::Cpu;
    }

    /// Obtain tightly packed BGRA for a CPU texture submission.
    pub fn bgra(&self) -> kd_codec::Result<Vec<u8>> {
        if let Some(surface) = &self.surface {
            return surface.read_bgra();
        }
        kd_codec::i420_to_bgra(
            &self
                .cpu
                .get()
                .and_then(Option::as_deref)
                .expect("decoded CPU pixels")
                .pixels
                .as_raw(),
        )
    }

    pub(super) fn cpu(&self) -> Option<Arc<PresentedFrame>> {
        self.cpu
            .get_or_init(|| {
                let surface = self.surface.as_ref().expect("native decoded surface");
                match surface.read_i420() {
                    Ok(pixels) => Some(self.with_pixels(pixels)),
                    Err(error) => {
                        tracing::info!(target: "kd_codec", display_id = self.display_id, %error,
                        "could not read the native video frame; requesting CPU output");
                        self.request_cpu_output();
                        None
                    }
                }
            })
            .clone()
    }

    pub(super) async fn cpu_async(self: Arc<Self>) -> Option<Arc<PresentedFrame>> {
        if let Some(frame) = self.cpu.get() {
            return frame.clone();
        }
        tokio::task::spawn_blocking(move || self.cpu())
            .await
            .ok()
            .flatten()
    }
}

pub(super) type DisplayFrames = HashMap<u64, Arc<PresentationFrame>>;

/// Latest decoded frames and a local decoder target, for the desktop renderer.
#[derive(Clone)]
pub struct VideoPresentation {
    pub(super) primary: watch::Receiver<Option<Arc<PresentationFrame>>>,
    pub(super) displays: watch::Receiver<DisplayFrames>,
    pub(super) target: Arc<Mutex<DecodeTarget>>,
}

impl std::fmt::Debug for VideoPresentation {
    fn fmt(&self, format: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        format
            .debug_struct("VideoPresentation")
            .finish_non_exhaustive()
    }
}

impl VideoPresentation {
    /// Select native output compatible with the active texture registry.
    pub fn set_decode_target(&self, target: DecodeTarget) {
        *self.target.lock().expect("decoder target poisoned") = target;
    }

    /// Receive the newest decoded frame, using native video storage where available.
    pub async fn recv(&mut self) -> Option<Arc<PresentationFrame>> {
        next_frame(&mut self.primary).await
    }

    /// Observe one display independently from other video streams.
    pub fn for_display(&self, display_id: u64) -> DisplayPresentationReceiver {
        DisplayPresentationReceiver::new(display_id, self.displays.clone())
    }
}

pub(super) async fn next_frame(
    frames: &mut watch::Receiver<Option<Arc<PresentationFrame>>>,
) -> Option<Arc<PresentationFrame>> {
    loop {
        frames.changed().await.ok()?;
        if let Some(frame) = frames.borrow_and_update().clone() {
            return Some(frame);
        }
    }
}

/// Latest-frame delivery for a single display with native and CPU storage support.
pub struct DisplayPresentationReceiver {
    display_id: u64,
    frames: watch::Receiver<DisplayFrames>,
    last: std::sync::Weak<PresentationFrame>,
}

impl DisplayPresentationReceiver {
    pub(super) fn new(display_id: u64, frames: watch::Receiver<DisplayFrames>) -> Self {
        Self {
            display_id,
            frames,
            last: std::sync::Weak::new(),
        }
    }

    /// Get the newest retained frame for this display.
    pub fn latest(&self) -> Option<Arc<PresentationFrame>> {
        self.frames.borrow().get(&self.display_id).cloned()
    }

    /// Wait for the latest frame of this display or the end of the session.
    pub async fn recv(&mut self) -> Option<Arc<PresentationFrame>> {
        loop {
            let next = self
                .frames
                .borrow_and_update()
                .get(&self.display_id)
                .cloned();
            if let Some(frame) = next {
                let previous = std::mem::replace(&mut self.last, Arc::downgrade(&frame));
                if self.last.as_ptr() != previous.as_ptr() {
                    return Some(frame);
                }
            } else {
                self.last = std::sync::Weak::new();
            }
            self.frames.changed().await.ok()?;
        }
    }
}
