//! Deterministic moving-color-block capture for integration tests without a desktop.

use kd_capture::{
    CaptureError, CaptureOptions, Capturer, CpuFrame, DisplayInfo, Frame, FrameReceiver,
    LogicalPoint, PixelFormat, Point, Rect, Result, frame_channel, merge_dirty_rects,
};
use std::{
    sync::mpsc,
    thread::{self, JoinHandle},
    time::{Duration, Instant},
};

const DISPLAY_ID: &str = "pattern-display";
const SECOND_DISPLAY_ID: &str = "pattern-display-secondary";

/// A synthetic display with a moving color block and exact conservative dirty regions.
pub struct PatternCapturer {
    width: u32,
    height: u32,
    second_display: bool,
    worker: Option<(mpsc::Sender<()>, JoinHandle<()>)>,
}

impl Default for PatternCapturer {
    fn default() -> Self {
        Self::new(320, 180).expect("default pattern dimensions are valid")
    }
}

impl PatternCapturer {
    /// Creates a synthetic display. Dimensions are limited to 4096 pixels per side.
    pub fn new(width: u32, height: u32) -> Result<Self> {
        if width == 0 || height == 0 || width > 4096 || height > 4096 {
            return Err(CaptureError::InvalidInput(
                "pattern dimensions must be in 1..=4096".into(),
            ));
        }
        Ok(Self {
            width,
            height,
            second_display: false,
            worker: None,
        })
    }

    /// Adds a smaller display immediately to the right of the primary.
    pub fn with_second_display(mut self) -> Self {
        self.second_display = true;
        self
    }

    /// Renders a deterministic BGRA frame without starting a worker or sleeping.
    pub fn frame_at(&self, index: u64) -> Frame {
        render(self.width, self.height, index)
    }
}

fn block(width: u32, height: u32, index: u64) -> Rect {
    let size = 32.min(width).min(height);
    Rect {
        x: ((index.wrapping_mul(3)) % u64::from(width - size + 1)) as i32,
        y: ((index.wrapping_mul(2)) % u64::from(height - size + 1)) as i32,
        width: size,
        height: size,
    }
}

fn render(width: u32, height: u32, index: u64) -> Frame {
    let region = block(width, height, index);
    let mut pixels = [24, 24, 24, 255].repeat(width as usize * height as usize);
    for y in region.y as usize..region.y as usize + region.height as usize {
        for x in region.x as usize..region.x as usize + region.width as usize {
            pixels[(y * width as usize + x) * 4..(y * width as usize + x) * 4 + 4]
                .copy_from_slice(&[64, 128, 224, 255]);
        }
    }
    CpuFrame {
        width,
        height,
        stride: width as usize * 4,
        format: PixelFormat::Bgra,
        data: pixels.into(),
        timestamp: Instant::now(),
        dirty_rects: (index != 0)
            .then(|| merge_dirty_rects([block(width, height, index - 1), region], width, height)),
    }
    .into()
}

fn next_deadline(deadline: Instant, published: Instant, interval: Duration) -> Instant {
    let next = deadline + interval;
    if published >= next {
        published + interval
    } else {
        next
    }
}

impl Capturer for PatternCapturer {
    fn display_capture_factory(&self) -> Option<kd_capture::DisplayCaptureFactory> {
        let source = Self {
            width: self.width,
            height: self.height,
            second_display: self.second_display,
            worker: None,
        };
        Some(Box::new(move || Box::new(source)))
    }

    fn displays(&self) -> Result<Vec<DisplayInfo>> {
        let mut displays = vec![DisplayInfo {
            id: DISPLAY_ID.into(),
            name: "Moving color pattern".into(),
            width: self.width,
            height: self.height,
            scale_factor: 1.0,
            position_pixels: Point::default(),
            position_points: LogicalPoint::default(),
            is_primary: true,
            is_virtual: false,
        }];
        if self.second_display {
            displays.push(DisplayInfo {
                id: SECOND_DISPLAY_ID.into(),
                name: "Secondary moving color pattern".into(),
                width: self.width.div_ceil(2),
                height: self.height.div_ceil(2),
                scale_factor: 1.0,
                position_pixels: Point {
                    x: self.width as i32,
                    y: 0,
                },
                position_points: LogicalPoint {
                    x: f64::from(self.width),
                    y: 0.0,
                },
                is_primary: false,
                is_virtual: false,
            });
        }
        Ok(displays)
    }

    fn independent_display_capturer(&self) -> Option<Box<dyn Capturer>> {
        Some(Box::new(Self {
            width: self.width,
            height: self.height,
            second_display: self.second_display,
            worker: None,
        }))
    }

    fn start(&mut self, display_id: &str, options: CaptureOptions) -> Result<FrameReceiver> {
        options.validate()?;
        let (width, height) = match display_id {
            DISPLAY_ID => (self.width, self.height),
            SECOND_DISPLAY_ID if self.second_display => {
                (self.width.div_ceil(2), self.height.div_ceil(2))
            }
            _ => return Err(CaptureError::DisplayNotFound(display_id.into())),
        };
        self.stop()?;
        let (sender, receiver) = frame_channel();
        let (stop, stopped) = mpsc::channel();
        let interval = Duration::from_secs_f64(1.0 / f64::from(options.target_fps));
        let handle = thread::Builder::new()
            .name("capture.pattern".into())
            .spawn(move || {
                let mut index = 0;
                let mut deadline = Instant::now();
                loop {
                    let Ok(mut frame) =
                        render(width, height, index).converted(options.preferred_format)
                    else {
                        break;
                    };
                    match stopped.recv_timeout(deadline.saturating_duration_since(Instant::now())) {
                        Ok(()) | Err(mpsc::RecvTimeoutError::Disconnected) => break,
                        Err(mpsc::RecvTimeoutError::Timeout) => {}
                    }
                    frame.timestamp = Instant::now();
                    deadline = next_deadline(deadline, frame.timestamp, interval);
                    if !sender.send(frame) {
                        break;
                    }
                    index = index.wrapping_add(1);
                }
            })
            .map_err(|error| CaptureError::Platform(error.to_string()))?;
        self.worker = Some((stop, handle));
        Ok(receiver)
    }

    fn stop(&mut self) -> Result<()> {
        if let Some((stop, handle)) = self.worker.take() {
            let _ = stop.send(());
            handle
                .join()
                .map_err(|_| CaptureError::Platform("pattern capture worker panicked".into()))?;
        }
        Ok(())
    }
}

impl Drop for PatternCapturer {
    fn drop(&mut self) {
        let _ = self.stop();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn keeps_the_schedule_through_jitter_and_restarts_after_a_missed_slot() {
        let origin = Instant::now();
        let interval = Duration::from_millis(16);
        let jitter = Duration::from_millis(2);
        let second = next_deadline(origin, origin + jitter, interval);
        assert_eq!(second, origin + interval);
        let late = second + interval * 3 + jitter;
        assert_eq!(next_deadline(second, late, interval), late + interval);
    }

    #[test]
    fn dirty_regions_cover_every_changed_pixel_including_wraparound() {
        let source = PatternCapturer::new(65, 49).unwrap();
        for index in 1..100 {
            let previous = source.frame_at(index - 1);
            let current = source.frame_at(index);
            for (pixel, (before, after)) in previous
                .data
                .chunks_exact(4)
                .zip(current.data.chunks_exact(4))
                .enumerate()
            {
                if before != after {
                    let (x, y) = ((pixel % 65) as i32, (pixel / 65) as i32);
                    assert!(
                        current
                            .dirty_rects
                            .as_ref()
                            .unwrap()
                            .iter()
                            .any(|rect| x >= rect.x
                                && y >= rect.y
                                && x < rect.x + rect.width as i32
                                && y < rect.y + rect.height as i32)
                    );
                }
            }
        }
    }

    #[tokio::test]
    async fn starts_converts_restarts_and_closes_without_a_desktop() {
        let mut source = PatternCapturer::new(65, 49).unwrap();
        let id = source.displays().unwrap()[0].id.clone();
        for format in [PixelFormat::Bgra, PixelFormat::Nv12, PixelFormat::I420] {
            let mut frames = source
                .start(
                    &id,
                    CaptureOptions {
                        preferred_format: format,
                        ..Default::default()
                    },
                )
                .unwrap();
            let frame = tokio::time::timeout(Duration::from_secs(2), frames.recv())
                .await
                .unwrap()
                .unwrap();
            frame.validate().unwrap();
            assert_eq!((frame.width, frame.height, frame.format), (65, 49, format));
            assert!(frame.dirty_rects.is_none());
            source.stop().unwrap();
            while frames.recv().await.is_some() {}
        }
        source.stop().unwrap();
        assert!(source.start("missing", CaptureOptions::default()).is_err());
    }
}
