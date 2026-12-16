//! KMS scanout capture for the root desktop helper.

mod egl;
mod kms;
mod pixels;

use std::{
    fmt::Display,
    sync::{
        Arc, Mutex, OnceLock, Weak,
        atomic::{AtomicBool, Ordering},
        mpsc,
    },
    thread::{self, JoinHandle},
    time::{Duration, Instant},
};

use bytes::Bytes;

use crate::{
    CaptureError, CaptureOptions, Capturer, CpuFrame, CursorReader, CursorShape, CursorState,
    DisplayInfo, FrameReceiver, FrameSender, PixelFormat, Point, Result,
    cursor::{blend_cursor, unpremultiply},
    worker::Worker,
};

use self::{
    kms::{Buffer, Card, Output},
    pixels::{Area, Layout},
};

const LAYOUT_INTERVAL: Duration = Duration::from_millis(500);
const IDLE_REFRESH: Duration = Duration::from_secs(1);
const START_TIMEOUT: Duration = Duration::from_secs(4);

fn platform(error: impl Display) -> CaptureError {
    CaptureError::Platform(format!("DRM capture: {error}"))
}

fn restart() -> CaptureError {
    platform("output layout changed; restart capture")
}

fn check_layout(outputs: &[Output]) -> Result<()> {
    let current = kms::outputs(outputs).map_err(|_| restart())?;
    if current.len() != outputs.len()
        || current
            .iter()
            .zip(outputs)
            .any(|(now, old)| now.crtc != old.crtc || now.info != old.info)
    {
        return Err(restart());
    }
    Ok(())
}

#[derive(Default)]
struct Reader {
    egl: Option<(Arc<Card>, egl::Readback)>,
}

impl Reader {
    fn pixels(&mut self, card: &Arc<Card>, buffer: &Buffer, area: Area) -> Result<Vec<u8>> {
        pixels::check_format(buffer.format)?;
        match buffer.layout {
            Layout::Linear => buffer.linear_pixels(area),
            Layout::Tiled(modifier) => {
                if !self
                    .egl
                    .as_ref()
                    .is_some_and(|(opened, _)| Arc::ptr_eq(opened, card))
                {
                    self.egl = Some((
                        card.clone(),
                        egl::Readback::new(card).map_err(|error| {
                            platform(format_args!(
                                "modifier {modifier:#018x} needs EGL readback: {error}"
                            ))
                        })?,
                    ));
                }
                self.egl
                    .as_mut()
                    .expect("initialized EGL readback")
                    .1
                    .read(buffer, area, modifier)
            }
        }
    }

    fn frame(&mut self, output: &Output) -> Result<Vec<u8>> {
        // A page flip can retire the framebuffer between reading the CRTC and
        // GetFB2. Start from the current plane again if its ID vanished.
        for _ in 0..3 {
            let (fb, area) = output.framebuffer()?;
            match Buffer::export(&output.card, fb) {
                Ok(buffer) => return self.pixels(&output.card, &buffer, area),
                Err(error) if error.raw_os_error() == Some(libc::ENOENT) => continue,
                Err(error) => {
                    return Err(platform(format_args!(
                        "export primary framebuffer: {error}"
                    )));
                }
            }
        }
        Err(platform(
            "primary framebuffer changed repeatedly during capture; restart capture",
        ))
    }

    fn cursor(&mut self, output: &Output) -> Result<Option<CursorState>> {
        for plane in &output.card.cursor_planes {
            let state = plane.state(&output.card)?;
            if !state.on_crtc(output.crtc) {
                continue;
            }
            let Some(fb) = state.framebuffer() else {
                continue;
            };
            let area = state.source()?;
            if state.get("CRTC_W") != Some(u64::from(area.width))
                || state.get("CRTC_H") != Some(u64::from(area.height))
            {
                return Err(platform("scaled hardware cursor plane is unsupported"));
            }
            let Some(x) = state.get("CRTC_X").map(|value| value as i32) else {
                continue;
            };
            let Some(y) = state.get("CRTC_Y").map(|value| value as i32) else {
                continue;
            };
            let buffer = match Buffer::export(&output.card, fb) {
                Ok(buffer) => buffer,
                Err(error) if error.raw_os_error() == Some(libc::ENOENT) => continue,
                Err(error) => {
                    return Err(platform(format_args!("export cursor framebuffer: {error}")));
                }
            };
            let mut rgba = self.pixels(&output.card, &buffer, area)?;
            let premultiplied = state.get("pixel blend mode").is_none_or(|mode| mode == 0);
            for pixel in rgba.chunks_exact_mut(4) {
                pixel.swap(0, 2);
                if premultiplied {
                    let alpha = pixel[3];
                    for color in &mut pixel[..3] {
                        *color = unpremultiply(*color, alpha);
                    }
                }
            }
            if !rgba.chunks_exact(4).any(|pixel| pixel[3] != 0) {
                continue;
            }
            let hotspot = |property, source, size| {
                let value = state.get(property).unwrap_or(0);
                value
                    .saturating_sub(u64::from(source))
                    .min(u64::from(size) - 1) as i32
            };
            let hotspot = Point {
                x: hotspot("HOTSPOT_X", area.x, area.width),
                y: hotspot("HOTSPOT_Y", area.y, area.height),
            };
            let local = Point {
                x: x.saturating_add(hotspot.x),
                y: y.saturating_add(hotspot.y),
            };
            let position_pixels = Point {
                x: output.info.position_pixels.x.saturating_add(local.x),
                y: output.info.position_pixels.y.saturating_add(local.y),
            };
            return Ok(Some(CursorState {
                shape: CursorShape::new(area.width, area.height, hotspot, rgba.into()),
                position_pixels,
                position_points: output.info.local_pixel_to_point(local),
                display_id: Some(output.info.id.clone()),
                visible: true,
            }));
        }
        Ok(None)
    }
}

impl Reader {
    fn desktop_cursor(&mut self, outputs: &[Output]) -> Result<Option<CursorState>> {
        let mut edge = None;
        for output in outputs {
            if let Some(cursor) = self.cursor(output)? {
                if output.info.contains_pixel(cursor.position_pixels) {
                    return Ok(Some(cursor));
                }
                edge = Some(cursor);
            }
        }
        Ok(Some(edge.unwrap_or_else(CursorState::hidden)))
    }
}

struct SharedCursor {
    outputs: Arc<Mutex<Vec<Weak<[Output]>>>>,
    reader: CursorReader,
}

/// Linux DRM capture for an explicitly selected seat0 root helper.
pub struct DrmCapturer {
    outputs: Arc<[Output]>,
    worker: Option<Worker>,
    stopping: Option<JoinHandle<()>>,
}

impl DrmCapturer {
    /// Opens primary DRM devices and snapshots active, connected outputs.
    pub fn new() -> Result<Self> {
        // SAFETY: geteuid has no pointer arguments or side effects.
        if unsafe { libc::geteuid() } != 0 {
            return Err(CaptureError::PermissionDenied);
        }
        Ok(Self {
            outputs: kms::outputs(&[])?.into(),
            worker: None,
            stopping: None,
        })
    }

    /// Reads hardware cursor planes independently of the main framebuffer.
    pub fn cursor_source(&self) -> CursorReader {
        static CURSOR: OnceLock<SharedCursor> = OnceLock::new();
        let cursor = CURSOR.get_or_init(|| {
            let outputs = Arc::new(Mutex::new(Vec::<Weak<[Output]>>::new()));
            let available = outputs.clone();
            let reader = CursorReader::polling(move || {
                let mut reader = Reader::default();
                move || {
                    let outputs = available
                        .lock()
                        .unwrap()
                        .iter()
                        .rev()
                        .find_map(Weak::upgrade);
                    match outputs {
                        Some(outputs) => reader.desktop_cursor(&outputs),
                        None => Ok(None),
                    }
                }
            });
            SharedCursor { outputs, reader }
        });
        let mut outputs = cursor.outputs.lock().unwrap();
        outputs.retain(|outputs| outputs.strong_count() != 0);
        outputs.push(Arc::downgrade(&self.outputs));
        cursor.reader.clone()
    }
}

impl Capturer for DrmCapturer {
    fn displays(&self) -> Result<Vec<DisplayInfo>> {
        check_layout(&self.outputs)?;
        Ok(self
            .outputs
            .iter()
            .map(|output| output.info.clone())
            .collect())
    }

    fn independent_display_capturer(&self) -> Option<Box<dyn Capturer>> {
        Some(Box::new(Self {
            outputs: self.outputs.clone(),
            worker: None,
            stopping: None,
        }))
    }

    fn start(&mut self, display_id: &str, options: CaptureOptions) -> Result<FrameReceiver> {
        if options.target_fps == 0 || options.target_fps > i32::MAX as u32 {
            return Err(CaptureError::InvalidInput(
                "invalid capture frame rate".into(),
            ));
        }
        self.stop()?;
        if self
            .stopping
            .as_ref()
            .is_some_and(|thread| !thread.is_finished())
        {
            return Err(platform("the previous capture worker is still stopping"));
        }
        if let Some(stopped) = self.stopping.take() {
            let _ = stopped.join();
        }
        let outputs = self.outputs.clone();
        let output = outputs
            .iter()
            .find(|output| output.info.id == display_id)
            .cloned()
            .ok_or_else(|| CaptureError::DisplayNotFound(display_id.to_owned()))?;
        let (worker, frames, started) = Worker::spawn(move |stop, sink, ready| {
            capture(output, &outputs, options, &stop, sink, ready);
        })?;
        self.worker = Some(worker);
        let result = started
            .recv_timeout(START_TIMEOUT)
            .unwrap_or_else(|error| match error {
                mpsc::RecvTimeoutError::Timeout => Err(CaptureError::Timeout("first DRM frame")),
                mpsc::RecvTimeoutError::Disconnected => {
                    Err(platform("frame worker exited during startup"))
                }
            });
        if let Err(error) = result {
            let _ = self.stop();
            return Err(error);
        }
        Ok(frames)
    }

    fn stop(&mut self) -> Result<()> {
        if let Some(worker) = self.worker.take() {
            self.stopping = worker.stop()?;
        }
        Ok(())
    }
}

impl Drop for DrmCapturer {
    fn drop(&mut self) {
        let _ = self.stop();
    }
}

fn capture(
    output: Output,
    outputs: &[Output],
    options: CaptureOptions,
    stop: &AtomicBool,
    sink: FrameSender,
    ready: mpsc::SyncSender<Result<()>>,
) {
    let period = Duration::from_secs_f64(1.0 / f64::from(options.target_fps.min(240)));
    let (width, height) = (output.info.width, output.info.height);
    let mut reader = Reader::default();
    let mut ready = Some(ready);
    let mut last = None::<(Bytes, Instant)>;
    let mut next_layout = Instant::now();
    while !stop.load(Ordering::Acquire) && !sink.is_closed() {
        let now = Instant::now();
        let result = (|| {
            if now >= next_layout {
                check_layout(outputs)?;
                next_layout = now + LAYOUT_INTERVAL;
            }
            let mut pixels = reader.frame(&output)?;
            if options.show_cursor
                && let Some(cursor) = reader.cursor(&output)?
            {
                let x = cursor.position_pixels.x
                    - output.info.position_pixels.x
                    - cursor.shape.hotspot.x;
                let y = cursor.position_pixels.y
                    - output.info.position_pixels.y
                    - cursor.shape.hotspot.y;
                blend_cursor(&mut pixels, width, height, &cursor.shape, x, y);
            }
            Ok(pixels)
        })();
        let pixels = match result {
            Ok(pixels) => pixels,
            Err(error) => {
                if let Some(ready) = ready.take() {
                    let _ = ready.send(Err(error));
                } else {
                    tracing::warn!(display = %output.info.id, %error, "DRM capture stopped");
                    sink.fail(error);
                }
                return;
            }
        };
        let dirty = last
            .as_ref()
            .and_then(|(previous, _)| pixels::dirty_tiles(previous, &pixels, width, height));
        // Periodic refresh lets downstream request a keyframe on an idle screen.
        if dirty.is_some()
            || last
                .as_ref()
                .is_none_or(|(_, at)| now.duration_since(*at) >= IDLE_REFRESH)
        {
            let data = Bytes::from(pixels);
            if !sink.send(CpuFrame {
                width,
                height,
                stride: width as usize * 4,
                format: PixelFormat::Bgra,
                data: data.clone(),
                timestamp: now,
                dirty_rects: dirty.map(|rect| vec![rect]),
            }) {
                return;
            }
            last = Some((data, now));
        }
        if let Some(ready) = ready.take() {
            let _ = ready.send(Ok(()));
        }
        let next = now + period;
        while !stop.load(Ordering::Acquire)
            && let Some(wait) = next.checked_duration_since(Instant::now())
        {
            thread::park_timeout(wait);
        }
    }
}
