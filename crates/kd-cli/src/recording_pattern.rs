//! Synthetic inputs for exercising a local session.

use std::{
    rc::Rc,
    sync::{Arc, Mutex},
    time::Duration,
};

use anyhow::Result;
use kd_sdk::{
    AssistanceError, AudioBackend, AudioCapture, NativeAudio, Playback,
    unstable_internal::{
        ResourceFactory,
        internal::{
            kd_capture::{
                self, CaptureFrame as Frame, CaptureOptions, Capturer, CursorReader, CursorShape,
                CursorState, DisplayInfo, FrameReceiver, PixelFormat, Point,
            },
            kd_codec::{self, CodecKind, EncoderConfig, VideoEncoder},
            kd_input::{self as input, HidUsage, InputInjector, MouseButton, ScrollUnit},
            kd_session::{
                Error as SessionError,
                runtime::{DisplayMap, EncoderFactory, RegistryEncoderFactory, codec_kind},
            },
        },
        pattern_resources, two_display_pattern_resources,
    },
};

#[cfg(target_os = "macos")]
mod macos;
#[cfg(target_os = "macos")]
pub(crate) use macos::native;

pub(crate) fn two_displays() -> ResourceFactory {
    let position = Arc::new(Mutex::new((1, Point::default())));
    Rc::new(move || {
        let mut resources = two_display_pattern_resources()?;
        let displays = DisplayMap::new(resources.capturer.displays().map_err(SessionError::from)?)?;
        let cursor = PatternCursor {
            displays,
            position: position.clone(),
        };
        resources.cursor = CursorReader::polling(move || move || Ok(Some(cursor.snapshot())));
        resources.input = Box::new(PatternInput(position.clone()));
        let position = position.clone();
        resources.rebuild_input = Box::new(move |_| Ok(Box::new(PatternInput(position.clone()))));
        Ok(resources)
    })
}

pub(crate) fn sized(width: u32, height: u32) -> Result<ResourceFactory> {
    use kd_testkit::pattern::PatternCapturer;

    PatternCapturer::new(width, height)?;
    Ok(Rc::new(move || {
        let mut resources = pattern_resources()?;
        resources.capturer =
            Box::new(PatternCapturer::new(width, height).map_err(SessionError::from)?);
        Ok(resources)
    }))
}

struct PatternCursor {
    displays: DisplayMap,
    position: Arc<Mutex<(u64, Point)>>,
}

impl PatternCursor {
    fn snapshot(&self) -> CursorState {
        let (id, point) = *self.position.lock().unwrap();
        let display = self.displays.get(id).expect("pattern display");
        CursorState {
            shape: CursorShape::new(1, 1, Point::default(), vec![255; 4].into()),
            position_pixels: Point {
                x: point.x + display.position_pixels.x,
                y: point.y + display.position_pixels.y,
            },
            position_points: display.local_pixel_to_point(point),
            display_id: Some(display.id.clone()),
            visible: true,
        }
    }
}

struct PatternInput(Arc<Mutex<(u64, Point)>>);

impl InputInjector for PatternInput {
    fn mouse_move(&mut self, display: u64, x: f64, y: f64) -> input::Result<()> {
        *self.0.lock().unwrap() = (
            display,
            Point {
                x: x as i32,
                y: y as i32,
            },
        );
        Ok(())
    }
    fn mouse_button(&mut self, _: MouseButton, _: bool) -> input::Result<()> {
        Ok(())
    }
    fn mouse_wheel(&mut self, _: f64, _: f64, _: ScrollUnit) -> input::Result<()> {
        Ok(())
    }
    fn key(&mut self, _: HidUsage, _: bool) -> input::Result<()> {
        Ok(())
    }
    fn key_char(&mut self, _: char, _: bool) -> input::Result<()> {
        Ok(())
    }
    fn text(&mut self, _: &str) -> input::Result<()> {
        Ok(())
    }
    fn release_all(&mut self) -> input::Result<()> {
        Ok(())
    }
}

#[derive(Clone, Copy, clap::ValueEnum)]
pub(crate) enum VideoCodec {
    Vp8,
    Vp9,
    Av1,
    H264,
    H265,
}

impl VideoCodec {
    pub(crate) fn wire(self) -> kd_sdk::VideoCodec {
        match self {
            Self::Vp8 => kd_sdk::VideoCodec::Vp8,
            Self::Vp9 => kd_sdk::VideoCodec::Vp9,
            Self::Av1 => kd_sdk::VideoCodec::Av1,
            Self::H264 => kd_sdk::VideoCodec::H264,
            Self::H265 => kd_sdk::VideoCodec::H265,
        }
    }
}

struct Encoder([CodecKind; 1]);
#[async_trait::async_trait(?Send)]
impl EncoderFactory for Encoder {
    fn available(&self) -> &[CodecKind] {
        &self.0
    }

    fn create(
        &self,
        codec: CodecKind,
        config: EncoderConfig,
    ) -> kd_codec::Result<Box<dyn VideoEncoder>> {
        RegistryEncoderFactory.create(codec, config)
    }

    async fn create_async(
        &self,
        codec: CodecKind,
        config: EncoderConfig,
    ) -> kd_codec::Result<Box<dyn VideoEncoder>> {
        RegistryEncoderFactory.create_async(codec, config).await
    }
}

pub(crate) fn resources(
    base: Option<ResourceFactory>,
    codec: Option<VideoCodec>,
    resize_after: Option<u64>,
    burst: bool,
    gpu: bool,
) -> Result<ResourceFactory> {
    let codec = codec.map(|codec| codec_kind(codec.wire())).transpose()?;
    if let Some(codec) = codec {
        anyhow::ensure!(
            RegistryEncoderFactory.available().contains(&codec),
            "{codec:?} encoder is unavailable"
        );
    }
    let base = base.unwrap_or_else(|| Rc::new(pattern_resources));
    let change = if burst {
        Some(PatternChange::Burst)
    } else {
        resize_after.map(|seconds| PatternChange::ResizeAfter(Duration::from_secs(seconds)))
    };
    Ok(Rc::new(move || {
        let mut resources = base()?;
        if let Some(codec) = codec {
            resources.encoders = Box::new(Encoder([codec]));
        }
        if change.is_some() || gpu {
            resources.capturer = Box::new(PatternCapture {
                inner: resources.capturer,
                change,
                gpu,
                task: None,
            });
        }
        Ok(resources)
    }))
}

#[derive(Clone, Copy)]
enum PatternChange {
    ResizeAfter(Duration),
    Burst,
}

const BURST_WIDTH: u32 = 1280;
const BURST_HEIGHT: u32 = 720;

struct PatternCapture {
    inner: Box<dyn Capturer>,
    change: Option<PatternChange>,
    gpu: bool,
    task: Option<tokio::task::JoinHandle<()>>,
}

impl Capturer for PatternCapture {
    fn displays(&self) -> kd_capture::Result<Vec<DisplayInfo>> {
        let mut displays = self.inner.displays()?;
        if matches!(self.change, Some(PatternChange::Burst)) {
            for display in &mut displays {
                display.width = BURST_WIDTH;
                display.height = BURST_HEIGHT;
            }
        }
        Ok(displays)
    }

    fn independent_display_capturer(&self) -> Option<Box<dyn Capturer>> {
        Some(Box::new(Self {
            inner: self.inner.independent_display_capturer()?,
            change: self.change,
            gpu: self.gpu,
            task: None,
        }))
    }

    fn start(
        &mut self,
        display_id: &str,
        options: CaptureOptions,
    ) -> kd_capture::Result<FrameReceiver> {
        self.stop()?;
        let mut input = self.inner.start(
            display_id,
            CaptureOptions {
                preferred_format: PixelFormat::Bgra,
                ..options
            },
        )?;
        let (output, frames) = kd_capture::frame_channel();
        let change = self.change;
        #[cfg(windows)]
        let mut gpu = self.gpu;
        self.task = Some(tokio::spawn(async move {
            let mut started = None;
            let mut index = 0u32;
            #[cfg(windows)]
            let mut uploader: Option<kd_capture::windows::BgraTextureUploader> = None;
            while let Some(mut frame) = input.recv().await {
                let origin = *started.get_or_insert(frame.timestamp);
                let elapsed = frame.timestamp.duration_since(origin);
                match change {
                    Some(PatternChange::ResizeAfter(after)) if elapsed >= after => {
                        frame.width = frame.width / 4 * 2;
                        frame.height = frame.height / 4 * 2;
                        frame.dirty_rects = None;
                    }
                    Some(PatternChange::Burst) => {
                        index = index.wrapping_add(1);
                        render_burst(&mut frame, elapsed, index);
                    }
                    _ => {}
                }
                #[cfg(windows)]
                if gpu && output.demand().accepts_native {
                    let cpu = frame.cpu.clone();
                    let previous = uploader.take();
                    let uploaded = tokio::task::spawn_blocking(move || {
                        let uploader = previous
                            .map_or_else(kd_capture::windows::BgraTextureUploader::new, Ok)?;
                        let started = std::time::Instant::now();
                        let surface = uploader.upload(&cpu)?;
                        tracing::trace!(
                            upload_us = started.elapsed().as_micros(),
                            "synthetic D3D11 frame uploaded"
                        );
                        Ok::<_, kd_capture::CaptureError>((uploader, surface))
                    })
                    .await;
                    match uploaded {
                        Ok(Ok((next, surface))) => {
                            uploader = Some(next);
                            frame.native = Some(surface);
                            frame.data = Default::default();
                        }
                        Ok(Err(error)) => {
                            tracing::warn!(%error, "synthetic D3D11 upload failed; using CPU capture frames");
                            gpu = false;
                        }
                        Err(error) => {
                            tracing::warn!(%error, "synthetic D3D11 upload worker failed; using CPU capture frames");
                            gpu = false;
                        }
                    }
                }
                if !output.send(frame) {
                    break;
                }
            }
        }));
        Ok(frames)
    }

    fn stop(&mut self) -> kd_capture::Result<()> {
        if let Some(task) = self.task.take() {
            task.abort();
        }
        self.inner.stop()
    }
}

fn render_burst(frame: &mut Frame, elapsed: Duration, index: u32) {
    let stride = BURST_WIDTH as usize * 4;
    let mut pixels = [24, 24, 24, 255].repeat(BURST_WIDTH as usize * BURST_HEIGHT as usize);
    if (2_000..2_550).contains(&(elapsed.as_millis() % 3_000)) {
        // A fresh texture in each frame makes the full-screen transition expensive to encode.
        let mut noise = index.max(1);
        for pixel in pixels.chunks_exact_mut(4) {
            noise ^= noise << 13;
            noise ^= noise >> 17;
            noise ^= noise << 5;
            pixel[..3].fill((noise >> 24) as u8);
        }
    } else {
        let row_bytes = frame.width as usize * 4;
        let source = frame
            .data
            .chunks_exact(frame.stride)
            .take(frame.height as usize);
        for (row, source) in pixels.chunks_exact_mut(stride).zip(source) {
            row[..row_bytes].copy_from_slice(&source[..row_bytes]);
        }
    }
    frame.width = BURST_WIDTH;
    frame.height = BURST_HEIGHT;
    frame.stride = stride;
    frame.data = pixels.into();
    frame.dirty_rects = None;
}

pub(crate) struct Tone;

impl AudioBackend for Tone {
    fn capture(&self) -> Result<AudioCapture, AssistanceError> {
        let (sender, receiver) = tokio::sync::mpsc::channel(3);
        let frame: Vec<_> = (0..960)
            .flat_map(|sample| {
                let amplitude =
                    (std::f32::consts::TAU * 400.0 * sample as f32 / 48_000.0).sin() * 0.03;
                [amplitude, amplitude]
            })
            .collect();
        std::thread::spawn(move || {
            while !sender.is_closed() {
                let _ = sender.try_send(frame.clone());
                std::thread::sleep(Duration::from_millis(20));
            }
        });
        Ok(AudioCapture::from_receiver(receiver))
    }

    fn playback(&self) -> Result<Box<dyn Playback>, AssistanceError> {
        NativeAudio.playback()
    }
}
