use std::{
    ptr::{self, NonNull},
    slice,
    sync::mpsc,
    thread::{self, JoinHandle},
    time::{Duration, Instant},
};

use anyhow::{Result, ensure};
use kd_capture::{
    CaptureError, CaptureOptions, Capturer, CpuFrame, DisplayInfo, Frame, FrameReceiver,
    FrameSender, MacPixelBuffer, NativeFrame, PixelFormat, frame_channel,
};
use kd_sdk::unstable_internal::{ResourceFactory, pattern_resources};
use kd_testkit::pattern::PatternCapturer;
use objc2_core_foundation::{CFDictionary, CFNumber, CFRetained, CFString, CFType};
use objc2_core_video::*;

use crate::measure::Resolution;

pub(crate) fn native(size: Option<Resolution>) -> Result<ResourceFactory> {
    let Resolution { width, height } = size.unwrap_or(Resolution {
        width: 320,
        height: 180,
    });
    ensure!(
        width.is_multiple_of(2) && height.is_multiple_of(2),
        "native pattern dimensions must be even"
    );
    let display = PatternCapturer::new(width, height)?.displays()?.remove(0);
    Ok(std::rc::Rc::new(move || {
        let mut resources = pattern_resources()?;
        resources.capturer = Box::new(NativePattern::new(display.clone()));
        Ok(resources)
    }))
}

struct NativePattern {
    display: DisplayInfo,
    worker: Option<(mpsc::Sender<()>, JoinHandle<()>)>,
}

impl NativePattern {
    fn new(display: DisplayInfo) -> Self {
        Self {
            display,
            worker: None,
        }
    }
}

impl Capturer for NativePattern {
    fn display_capture_factory(&self) -> Option<kd_capture::DisplayCaptureFactory> {
        let display = self.display.clone();
        Some(Box::new(move || Box::new(Self::new(display))))
    }

    fn independent_display_capturer(&self) -> Option<Box<dyn Capturer>> {
        Some(Box::new(Self::new(self.display.clone())))
    }

    fn displays(&self) -> kd_capture::Result<Vec<DisplayInfo>> {
        Ok(vec![self.display.clone()])
    }

    fn start(
        &mut self,
        display: &str,
        options: CaptureOptions,
    ) -> kd_capture::Result<FrameReceiver> {
        options.validate()?;
        if display != self.display.id {
            return Err(CaptureError::DisplayNotFound(display.into()));
        }
        self.stop()?;
        let (width, height) = (self.display.width, self.display.height);
        let fallback = PatternCapturer::new(width, height)?;
        let (sender, receiver) = frame_channel();
        let (stop, stopped) = mpsc::channel();
        let (ready, started) = mpsc::sync_channel(1);
        let handle = thread::Builder::new()
            .name("capture.pattern".into())
            .spawn(move || {
                let pool = match Pool::new(width, height) {
                    Ok(pool) => pool,
                    Err(error) => {
                        let _ = ready.send(Err(error));
                        return;
                    }
                };
                if ready.send(Ok(())).is_ok()
                    && let Err(error) = run_pattern(pool, fallback, options, sender, stopped)
                {
                    tracing::error!(%error, "native pattern capture failed");
                }
            })
            .map_err(|error| CaptureError::Platform(error.to_string()))?;
        self.worker = Some((stop, handle));
        started
            .recv()
            .map_err(|error| CaptureError::Platform(error.to_string()))??;
        Ok(receiver)
    }

    fn stop(&mut self) -> kd_capture::Result<()> {
        if let Some((stop, worker)) = self.worker.take() {
            let _ = stop.send(());
            worker
                .join()
                .map_err(|_| CaptureError::Platform("native pattern worker panicked".into()))?;
        }
        Ok(())
    }
}

impl Drop for NativePattern {
    fn drop(&mut self) {
        let _ = self.stop();
    }
}

fn run_pattern(
    pool: Pool,
    fallback: PatternCapturer,
    options: CaptureOptions,
    sender: FrameSender,
    stopped: mpsc::Receiver<()>,
) -> kd_capture::Result<()> {
    let interval = Duration::from_secs(1) / options.target_fps.min(120);
    let mut deadline = Instant::now();
    for index in 0.. {
        let native = if sender.demand().accepts_native {
            pool.frame(index)?
        } else {
            None
        };
        let mut frame = match native {
            Some(frame) => frame,
            None => fallback
                .frame_at(index)
                .converted(options.preferred_format)?,
        };
        match stopped.recv_timeout(deadline.saturating_duration_since(Instant::now())) {
            Ok(()) | Err(mpsc::RecvTimeoutError::Disconnected) => break,
            Err(mpsc::RecvTimeoutError::Timeout) => {}
        }
        frame.timestamp = Instant::now();
        let next = deadline + interval;
        deadline = if frame.timestamp >= next {
            frame.timestamp + interval
        } else {
            next
        };
        if !sender.send(frame) {
            break;
        }
    }
    Ok(())
}

struct Pool {
    pool: CFRetained<CVPixelBufferPool>,
    allocation_limit: CFRetained<CFDictionary<CFString, CFNumber>>,
    width: u32,
    height: u32,
}

impl Pool {
    fn new(width: u32, height: u32) -> kd_capture::Result<Self> {
        let mut pool = ptr::null_mut();
        // SAFETY: The attributes have the documented types and the pointer receives a retained pool.
        let (code, allocation_limit) = unsafe {
            let format =
                CFNumber::new_i64(i64::from(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange));
            let w = CFNumber::new_i64(i64::from(width));
            let h = CFNumber::new_i64(i64::from(height));
            let surface = CFDictionary::<CFString, CFType>::empty();
            let attributes = CFDictionary::<CFString, CFType>::from_slices(
                &[
                    kCVPixelBufferWidthKey,
                    kCVPixelBufferHeightKey,
                    kCVPixelBufferPixelFormatTypeKey,
                    kCVPixelBufferIOSurfacePropertiesKey,
                ],
                &[w.as_ref(), h.as_ref(), format.as_ref(), surface.as_ref()],
            );
            let code = CVPixelBufferPool::create(
                None,
                None,
                Some(attributes.as_opaque()),
                NonNull::from(&mut pool),
            );
            let limit = CFDictionary::from_slices(
                &[kCVPixelBufferPoolAllocationThresholdKey],
                &[&*CFNumber::new_i32(6)],
            );
            (code, limit)
        };
        let pool = NonNull::new(pool)
            .filter(|_| code == kCVReturnSuccess)
            .ok_or_else(|| pixel_error("create pool", code))?;
        // SAFETY: Core Video transferred a retained pool to us.
        let pool = unsafe { CFRetained::from_raw(pool) };
        Ok(Self {
            pool,
            allocation_limit,
            width,
            height,
        })
    }

    fn frame(&self, index: u64) -> kd_capture::Result<Option<Frame>> {
        let mut buffer = ptr::null_mut();
        // SAFETY: The writable pointer receives an owned buffer and the limit dictionary uses a CFNumber.
        let code = unsafe {
            CVPixelBufferPool::create_pixel_buffer_with_aux_attributes(
                None,
                &self.pool,
                Some(self.allocation_limit.as_opaque()),
                NonNull::from(&mut buffer),
            )
        };
        if code == kCVReturnWouldExceedAllocationThreshold {
            return Ok(None);
        }
        let buffer = NonNull::new(buffer)
            .filter(|_| code == kCVReturnSuccess)
            .ok_or_else(|| pixel_error("obtain pool buffer", code))?;
        // SAFETY: The successful pool call returns a retained, exclusive buffer.
        let buffer = unsafe { CFRetained::from_raw(buffer) };
        fill_pattern(&buffer, self.width as usize, self.height as usize, index)?;
        let cpu = CpuFrame {
            width: self.width,
            height: self.height,
            stride: CVPixelBufferGetBytesPerRowOfPlane(&buffer, 0),
            format: PixelFormat::Nv12,
            data: Default::default(),
            timestamp: Instant::now(),
            dirty_rects: None,
        };
        // SAFETY: The pool cannot recycle the retained buffer and it is no longer written here.
        let native = unsafe { MacPixelBuffer::new(buffer) };
        Ok(Some(Frame {
            cpu,
            native: Some(NativeFrame::Macos(native)),
        }))
    }
}

fn pixel_error(operation: &str, code: i32) -> CaptureError {
    CaptureError::Platform(format!("Core Video {operation}: {code}"))
}

fn fill_pattern(
    image: &CVPixelBuffer,
    width: usize,
    height: usize,
    index: u64,
) -> kd_capture::Result<()> {
    let flags = CVPixelBufferLockFlags(0);
    // SAFETY: The buffer is exclusively owned until the writes and unlock finish.
    let code = unsafe { CVPixelBufferLockBaseAddress(image, flags) };
    if code != kCVReturnSuccess {
        return Err(pixel_error("lock pattern buffer", code));
    }
    let size = 32.min(width).min(height);
    let x = ((index.wrapping_mul(3) % (width - size + 1) as u64) as usize) & !1;
    let y = ((index.wrapping_mul(2) % (height - size + 1) as u64) as usize) & !1;
    let write = (|| {
        for (plane, rows) in [(0, height), (1, height / 2)] {
            let pitch = CVPixelBufferGetBytesPerRowOfPlane(image, plane);
            let data = CVPixelBufferGetBaseAddressOfPlane(image, plane).cast::<u8>();
            if data.is_null() || pitch < width {
                return Err(CaptureError::Platform("invalid pattern pixel plane".into()));
            }
            // SAFETY: The locked plane has the pool's width and height and the reported pitch.
            let data = unsafe { slice::from_raw_parts_mut(data, pitch * rows) };
            if plane == 0 {
                data.fill(37);
                for row in data.chunks_exact_mut(pitch).skip(y).take(size) {
                    row[x..x + size].fill(139);
                }
            } else {
                data.fill(128);
                for row in data.chunks_exact_mut(pitch).skip(y / 2).take(size / 2) {
                    for chroma in row[x..x + size].chunks_exact_mut(2) {
                        chroma.copy_from_slice(&[90, 173]);
                    }
                }
            }
        }
        Ok(())
    })();
    // SAFETY: Unlock pairs with the successful lock even if plane validation fails.
    let code = unsafe { CVPixelBufferUnlockBaseAddress(image, flags) };
    write?;
    if code != kCVReturnSuccess {
        return Err(pixel_error("unlock pattern buffer", code));
    }
    // SAFETY: Core Video expects CFString color attachments. Pixels use video-range BT.709.
    unsafe {
        for (key, value) in [
            (
                kCVImageBufferColorPrimariesKey,
                kCVImageBufferColorPrimaries_ITU_R_709_2,
            ),
            (
                kCVImageBufferTransferFunctionKey,
                kCVImageBufferTransferFunction_ITU_R_709_2,
            ),
            (
                kCVImageBufferYCbCrMatrixKey,
                kCVImageBufferYCbCrMatrix_ITU_R_709_2,
            ),
        ] {
            image.set_attachment(key, value.as_ref(), CVAttachmentMode::ShouldPropagate);
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    async fn next_frame(frames: &mut FrameReceiver, native_only: bool) -> Frame {
        tokio::time::timeout(Duration::from_secs(2), async {
            loop {
                let frame = frames.recv().await.expect("pattern still running");
                if frame.is_native_only() == native_only {
                    break frame;
                }
            }
        })
        .await
        .expect("frame matching demand")
    }

    #[tokio::test]
    async fn native_pattern_yields_cpu_pixels_when_a_subscriber_needs_them() {
        let display = PatternCapturer::default().displays().unwrap().remove(0);
        let mut source = NativePattern::new(display.clone());
        let mut frames = source
            .start(
                &display.id,
                CaptureOptions {
                    target_fps: 120,
                    ..Default::default()
                },
            )
            .unwrap();
        frames.set_demand(kd_capture::FrameDemand {
            target_fps: 120,
            accepts_native: true,
        });
        let native = next_frame(&mut frames, true).await;
        assert!(native.data.is_empty());
        assert_eq!(native.format, PixelFormat::Nv12);
        let Some(NativeFrame::Macos(buffer)) = native.native else {
            panic!("missing native buffer")
        };
        buffer.with_pixel_buffer(|buffer| {
            assert!(CVPixelBufferGetIOSurface(Some(buffer)).is_some());
            assert_eq!(CVPixelBufferGetWidth(buffer), display.width as usize);
            assert_eq!(CVPixelBufferGetHeight(buffer), display.height as usize);
            assert_eq!(
                CVPixelBufferGetPixelFormatType(buffer),
                kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            );
        });
        let mut cpu = frames.subscribe();
        let frame = next_frame(&mut cpu, false).await;
        frame.validate().unwrap();
        assert_eq!(frame.format, PixelFormat::Bgra);
        assert!(!next_frame(&mut frames, false).await.data.is_empty());
        drop(cpu);
        assert!(next_frame(&mut frames, true).await.is_native_only());
    }
}
