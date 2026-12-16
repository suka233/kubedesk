//! Frames supplied by an application-owned MediaProjection foreground service.

use std::{
    sync::{Mutex, OnceLock},
    time::{Duration, Instant},
};

use crate::{
    CaptureError, CaptureOptions, Capturer, CpuFrame, CursorShape, CursorSource, CursorState,
    DisplayInfo, Frame, FrameReceiver, FrameSender, PixelFormat, Result, frame_channel,
};

#[derive(Default)]
struct Projection {
    size: Option<(u32, u32)>,
    latest: Option<Frame>,
    stream: Option<(u64, FrameSender)>,
    sequence: u64,
}
fn projection() -> &'static Mutex<Projection> {
    static STATE: OnceLock<Mutex<Projection>> = OnceLock::new();
    STATE.get_or_init(Mutex::default)
}

/// Marks a fresh system-approved projection active, or clears it on revocation.
/// Changing projection closes the old capture stream and discards retained pixels.
pub fn set_projection(size: Option<(u32, u32)>) {
    let mut state = projection().lock().expect("projection state poisoned");
    state.size = size.filter(|(w, h)| *w > 0 && *h > 0 && *w <= 16383 && *h <= 16383);
    state.latest = None;
    state.stream = None;
}

/// Whether an application-owned projection currently has system consent.
pub fn is_authorized() -> bool {
    projection()
        .lock()
        .expect("projection state poisoned")
        .size
        .is_some()
}

/// Copies one RGBA ImageReader plane before the platform releases its image.
pub fn submit_rgba(bytes: &[u8], width: u32, height: u32, stride: usize) -> Result<()> {
    let mut state = projection().lock().expect("projection state poisoned");
    if state.size != Some((width, height)) {
        return Err(CaptureError::PermissionDenied);
    }
    let row = width as usize * 4;
    let required = stride
        .checked_mul(height.saturating_sub(1) as usize)
        .and_then(|size| size.checked_add(row))
        .filter(|_| stride >= row)
        .ok_or_else(|| CaptureError::InvalidInput("invalid projection stride".into()))?;
    if bytes.len() < required {
        return Err(CaptureError::InvalidInput(
            "truncated projection image".into(),
        ));
    }
    let now = Instant::now();
    let mut pixels = vec![0; row * height as usize];
    for (source, target) in bytes.chunks(stride).zip(pixels.chunks_mut(row)) {
        for (rgba, bgra) in source[..row]
            .chunks_exact(4)
            .zip(target.chunks_exact_mut(4))
        {
            bgra.copy_from_slice(&[rgba[2], rgba[1], rgba[0], rgba[3]]);
        }
    }
    let frame = CpuFrame {
        width,
        height,
        stride: row,
        format: PixelFormat::Bgra,
        data: pixels.into(),
        timestamp: now,
        dirty_rects: None,
    };
    state.latest = Some(frame.into());
    Ok(())
}

/// Capturer for the one projection owned by the application's foreground service.
#[derive(Default)]
pub struct AndroidCapturer {
    stream: Option<u64>,
    ticker: Option<tokio::task::JoinHandle<()>>,
}

impl Capturer for AndroidCapturer {
    fn display_capture_factory(&self) -> Option<crate::DisplayCaptureFactory> {
        Some(Box::new(|| Box::<Self>::default()))
    }

    fn display_inventory_factory(&self) -> Option<crate::DisplayCaptureFactory> {
        self.display_capture_factory()
    }

    fn displays(&self) -> Result<Vec<DisplayInfo>> {
        let (width, height) = projection()
            .lock()
            .expect("projection state poisoned")
            .size
            .ok_or(CaptureError::PermissionDenied)?;
        Ok(vec![DisplayInfo {
            id: "android-screen".into(),
            name: "Phone screen".into(),
            width,
            height,
            scale_factor: 1.0,
            position_pixels: Default::default(),
            position_points: Default::default(),
            is_primary: true,
            is_virtual: false,
        }])
    }
    fn start(&mut self, id: &str, options: CaptureOptions) -> Result<FrameReceiver> {
        options.validate()?;
        if id != "android-screen" {
            return Err(CaptureError::DisplayNotFound(id.into()));
        }
        self.stop()?;
        let mut state = projection().lock().expect("projection state poisoned");
        if state.size.is_none() {
            return Err(CaptureError::PermissionDenied);
        }
        if state.stream.is_some() {
            return Err(CaptureError::Platform(
                "projection already has a viewer".into(),
            ));
        }
        let (sender, receiver) = frame_channel();
        if let Some(frame) = &state.latest {
            sender.send(frame.clone());
        }
        state.sequence = state.sequence.wrapping_add(1);
        self.stream = Some(state.sequence);
        let id = state.sequence;
        state.stream = Some((id, sender));
        let period = Duration::from_secs_f64(1.0 / options.target_fps.min(15) as f64);
        self.ticker = Some(tokio::spawn(async move {
            let mut timer = tokio::time::interval(period);
            timer.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
            loop {
                timer.tick().await;
                let state = projection().lock().expect("projection state poisoned");
                let Some((current, sender)) = &state.stream else {
                    break;
                };
                if *current != id {
                    break;
                }
                if let Some(mut frame) = state.latest.clone() {
                    // Sampling a static screen must still feed the asynchronous
                    // system encoder; capture callbacks alone may stop entirely.
                    frame.timestamp = Instant::now();
                    sender.send(frame);
                }
            }
        }));
        Ok(receiver)
    }
    fn stop(&mut self) -> Result<()> {
        if let Some(ticker) = self.ticker.take() {
            ticker.abort();
        }
        let mut state = projection().lock().expect("projection state poisoned");
        if self
            .stream
            .take()
            .is_some_and(|id| state.stream.as_ref().is_some_and(|stream| stream.0 == id))
        {
            state.stream = None;
        }
        Ok(())
    }
}
impl Drop for AndroidCapturer {
    fn drop(&mut self) {
        let _ = self.stop();
    }
}

/// Android touch input has no system pointer to capture.
pub struct HiddenCursor;
impl CursorSource for HiddenCursor {
    fn poll(&mut self) -> Result<CursorState> {
        Ok(CursorState {
            shape: CursorShape::new(1, 1, Default::default(), vec![0; 4].into()),
            position_pixels: Default::default(),
            position_points: Default::default(),
            display_id: None,
            visible: false,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[tokio::test]
    async fn projection_requires_consent_copies_padded_pixels_and_closes_on_revoke() {
        set_projection(None);
        let mut capture = AndroidCapturer::default();
        assert!(matches!(
            capture.displays(),
            Err(CaptureError::PermissionDenied)
        ));
        set_projection(Some((2, 2)));
        assert!(submit_rgba(&[0; 12], 2, 2, 12).is_err());
        let pixels = [
            1, 2, 3, 255, 4, 5, 6, 255, 99, 99, 99, 99, 7, 8, 9, 255, 10, 11, 12, 255,
        ];
        submit_rgba(&pixels, 2, 2, 12).unwrap();
        let mut frames = capture
            .start("android-screen", CaptureOptions::default())
            .unwrap();
        let frame = frames.recv().await.unwrap();
        assert_eq!(
            &frame.data[..],
            &[3, 2, 1, 255, 6, 5, 4, 255, 9, 8, 7, 255, 12, 11, 10, 255]
        );
        assert!(
            AndroidCapturer::default()
                .start("android-screen", CaptureOptions::default())
                .is_err()
        );
        let repeated = tokio::time::timeout(Duration::from_secs(1), frames.recv())
            .await
            .unwrap()
            .unwrap();
        assert_eq!(repeated.data, frame.data);
        assert!(repeated.timestamp > frame.timestamp);
        set_projection(None);
        assert!(frames.recv().await.is_none());
        assert!(submit_rgba(&pixels, 2, 2, 12).is_err());
    }
}
